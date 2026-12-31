package pci

import "base:intrinsics"
import "kernel:acpi"
import "kernel:arch"
import "kernel:dsa"
import "kernel:log"
import "kernel:memory"
import "kernel:thread"

// The AMD IOMMU. With one, a device can access only the pages that its driver maps, at their physical addresses.
// Without one, dma_map does nothing. [doc:drivers#12]

@(private)
g_iommu: struct {
	registers: u64, // 0 without an IOMMU
	devices:   [^]Device_Entry,
	commands:  [^][2]u64,
	at:        u64, // the index of the next command
	waits:     u64, // COMPLETION_WAITs sent
	done:      u64, // the last one completed, written by the IOMMU
	events:    [^][2]u64,
	happened:  thread.Event,
}

@(private)
requester_id :: proc "contextless" (dev: ^Device) -> u16 {
	return u16(dev.bus) << 8 | u16(dev.slot) << 3 | u16(dev.func)
}

// Allocates zeroed pages and maps them for the device. They are never freed.
dma_alloc :: proc "contextless" (dev: ^Device, pages: int) -> u64 {
	start := memory.boot_push_pages(pages)
	dma_map(dev, start, u64(pages) * memory.PAGE_SIZE)
	return start
}

// Lets the device read and write these pages. Only during boot, as the tables come from the boot arena.
dma_map :: proc "contextless" (dev: ^Device, start, bytes: u64) {
	m := &g_iommu
	if m.registers == 0 {
		return
	}
	number := u64(requester_id(dev))
	entry := &m.devices[number]
	if entry.pages & IO_ADDRESS == 0 {
		// The requester ID serves as the domain ID. The first word is written last and atomically. [spec:amd-iommu-3.11#2.2.2.2]
		entry.domain = number
		intrinsics.atomic_store(&entry.pages, memory.boot_push_pages(1) | IO_ACCESS | IO_LEVELS << 9 | ENTRY_VALID)
	}
	for address := start; address < start + bytes; address += memory.PAGE_SIZE {
		at := &entry.pages
		for level := u64(IO_LEVELS); level > 0; level -= 1 {
			at = &([^]u64)(uintptr(at^ & IO_ADDRESS))[address >> (3 + 9 * level) & 511]
			if level > 1 && at^ == 0 {
				intrinsics.atomic_store(at, memory.boot_push_pages(1) | IO_ACCESS | (level - 1) << 9 | IO_PRESENT)
			}
		}
		intrinsics.atomic_store(at, address | IO_ACCESS | IO_PRESENT)
	}
	command_submit(INVALIDATE_ENTRY | number)
	command_submit(INVALIDATE_PAGES | number << 32, EVERY_PAGE)
	commands_wait()
}

// Whether the whole buffer is mapped for the device.
dma_is_mapped :: proc "contextless" (dev: ^Device, start, bytes: u64) -> bool {
	if g_iommu.registers == 0 {
		return true
	}
	for page := start / memory.PAGE_SIZE; page <= (start + bytes - 1) / memory.PAGE_SIZE; page += 1 {
		at := g_iommu.devices[requester_id(dev)].pages
		for level := u64(IO_LEVELS); level > 0; level -= 1 {
			if at & IO_ADDRESS == 0 {
				return false
			}
			at = ([^]u64)(uintptr(at & IO_ADDRESS))[page >> (9 * (level - 1)) & 511]
		}
		if at == 0 {
			return false
		}
	}
	return true
}

@(private)
command_submit :: proc "contextless" (first: u64, second: u64 = 0) {
	m := &g_iommu
	m.commands[m.at] = {first, second}
	m.at = (m.at + 1) % 256
	arch.mfence()
	arch.mmio_write64(m.registers + COMMAND_TAIL, m.at * 16)
}

// Waits until the IOMMU has completed all submitted commands. [spec:amd-iommu-3.11#2.4.1]
@(private)
commands_wait :: proc "contextless" () {
	m := &g_iommu
	m.waits += 1
	command_submit(COMPLETION_WAIT | u64(uintptr(&m.done)), m.waits)
	end := arch.tsc_us() + 1_000_000
	for {
		is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
		if intrinsics.volatile_load(&m.done) == m.waits {
			return
		}
		if is_late {
			log.line("WARN", "Timeout: IOMMU command")
			return
		}
		arch.pause()
	}
}

// Finds the IOMMU and blocks DMA from every device. [spec:amd-iommu-3.11#2.3.1] and [spec:amd-iommu-3.11#5.2]
@(private)
iommu_init :: proc "contextless" () {
	m := &g_iommu
	table := acpi.g_ivrs
	number: u16
	flags: u8
	registers: u64
	for !table.failed && registers == 0 {
		type := dsa.reader_read(&table, u8)
		flags = dsa.reader_read(&table, u8)
		length := int(dsa.reader_read(&table, u16))
		number = dsa.reader_read(&table, u16)
		dsa.reader_skip(&table, 2)
		address := dsa.reader_read(&table, u64)
		dsa.reader_skip(&table, length - 16)
		if type == BLOCK_HARDWARE && !table.failed {
			registers = address
		}
	}
	if registers == 0 || !memory.device_map(registers, IOMMU_BYTES, .Uncached) {
		log.line("WARN", "IOMMU: none, devices can access all memory")
		return
	}
	arch.mmio_write64(registers + CONTROL, 0) // the firmware may have used it

	m.devices = ([^]Device_Entry)(uintptr(memory.boot_push_pages(DEVICE_ENTRIES * size_of(Device_Entry) / memory.PAGE_SIZE)))
	for &entry in m.devices[:DEVICE_ENTRIES] {
		entry.pages = ENTRY_VALID // no levels and no access: blocks all DMA
	}
	m.commands = ([^][2]u64)(uintptr(memory.boot_push_pages(1)))
	m.events = ([^][2]u64)(uintptr(memory.boot_push_pages(1)))
	arch.mmio_write64(registers + DEVICE_TABLE, u64(uintptr(m.devices)) | DEVICE_ENTRIES * size_of(Device_Entry) / memory.PAGE_SIZE - 1)
	arch.mmio_write64(registers + COMMAND_BASE, u64(uintptr(m.commands)) | LENGTH_256)
	arch.mmio_write64(registers + EVENT_BASE, u64(uintptr(m.events)) | LENGTH_256)
	for &dev in g_devs {
		if requester_id(&dev) == number {
			message_enable(&dev, thread.vector_alloc("IOMMU", &m.happened))
		}
	}
	// The IVHD flags give the values of four bus control bits. [spec:amd-iommu-3.11#5.2.2.1], table 92
	f := u64(flags)
	bus := (f & 1) << 1 | (f >> 1 & 3) << 8 | (f >> 3 & 1) << 11 | (f >> 5 & 1) << 10
	arch.mmio_write64(registers + CONTROL, bus | CONTROL_ON)
	m.registers = registers
	if arch.mmio_read64(registers + FEATURES) & FEATURE_ALL != 0 {
		command_submit(INVALIDATE_ALL)
	}
	commands_wait()
	thread.start("iommu", events_run)
	log.line("INFO", "IOMMU: on")
}

// Logs blocked accesses. At most one a second, so that no device can flood the log.
@(private)
events_run :: proc "contextless" () -> ! {
	m := &g_iommu
	for {
		thread.wait(&m.happened)
		status := arch.mmio_read64(m.registers + IOMMU_STATUS)
		arch.mmio_write64(m.registers + IOMMU_STATUS, STATUS_EVENTS)
		head := arch.mmio_read64(m.registers + EVENT_HEAD)
		tail := arch.mmio_read64(m.registers + EVENT_TAIL)
		if head != tail {
			event := m.events[head / 16 % 256]
			device := log.Hex(event[0] & 0xFFFF)
			if event[0] >> 60 == EVENT_PAGE_FAULT {
				log.line("WARN", "IOMMU: page fault at ", log.Hex(event[1]), ", device ", device)
			} else {
				log.line("WARN", "IOMMU: event ", event[0] >> 60, ", device ", device)
			}
			arch.mmio_write64(m.registers + EVENT_HEAD, tail)
		}
		if status & STATUS_FULL != 0 { // logging stops until it is restarted. [spec:amd-iommu-3.11#2.5.1]
			log.mmio_wait32("IOMMU event log", m.registers + IOMMU_STATUS, STATUS_LOGGING, 0, 100) // our choice
			control := arch.mmio_read64(m.registers + CONTROL)
			arch.mmio_write64(m.registers + CONTROL, control &~ CONTROL_LOG)
			arch.mmio_write64(m.registers + IOMMU_STATUS, STATUS_FULL)
			arch.mmio_write64(m.registers + CONTROL, control)
		}
		thread.sleep_ms(1000)
	}
}
