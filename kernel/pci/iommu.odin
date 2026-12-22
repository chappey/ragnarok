package pci

import "base:intrinsics"
import "kernel:acpi"
import "kernel:arch"
import "kernel:klib"
import "kernel:memory"
import "kernel:thread"

// The IOMMU, after AMD's specification. With one, a device reaches only the pages that its driver
// allows, at their physical addresses. Without one, dma_allow does nothing. Drivers 12

@(private)
g_iommu: struct {
	registers: u64, // 0 without an IOMMU
	devices:   [^]Device_Entry,
	commands:  [^][2]u64,
	at:        u64, // of the next command
	waits:     u64, // how many COMPLETION_WAITs were sent
	done:      u64, // and the last that it finished, which it writes itself
	events:    [^][2]u64,
	happened:  thread.Event,
}

@(private)
device_number :: proc "contextless" (dev: ^Device) -> u16 {
	return u16(dev.bus) << 8 | u16(dev.slot) << 3 | u16(dev.func)
}

// Memory that the device may use and that the kernel keeps forever, in whole pages of zeroes.
dma_push :: proc "contextless" (dev: ^Device, pages: int) -> u64 {
	start := memory.boot_push_pages(pages)
	dma_allow(dev, start, u64(pages) * memory.PAGE_SIZE)
	return start
}

// Lets the device read and write whole pages. Only during boot, as the tables come from the boot arena.
dma_allow :: proc "contextless" (dev: ^Device, start, bytes: u64) {
	m := &g_iommu
	if m.registers == 0 {
		return
	}
	number := u64(device_number(dev))
	entry := &m.devices[number]
	if entry.pages & IO_ADDRESS == 0 {
		// Its own number is its domain. The first word goes last, and in one piece. 2.2.2.2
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
	command_send(INVALIDATE_ENTRY | number)
	command_send(INVALIDATE_PAGES | number << 32, EVERY_PAGE)
	commands_finish()
}

// Whether the device may use all of a buffer.
dma_reaches :: proc "contextless" (dev: ^Device, start, bytes: u64) -> bool {
	if g_iommu.registers == 0 {
		return true
	}
	for page := start / memory.PAGE_SIZE; page <= (start + bytes - 1) / memory.PAGE_SIZE; page += 1 {
		at := g_iommu.devices[device_number(dev)].pages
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
command_send :: proc "contextless" (first: u64, second: u64 = 0) {
	m := &g_iommu
	m.commands[m.at] = {first, second}
	m.at = (m.at + 1) % 256
	arch.mfence()
	arch.mmio_write64(m.registers + COMMAND_TAIL, m.at * 16)
}

// Returns once the IOMMU has carried out what was sent. AMD IOMMU 3.11, 2.4.1
@(private)
commands_finish :: proc "contextless" () {
	m := &g_iommu
	m.waits += 1
	command_send(COMPLETION_WAIT | u64(uintptr(&m.done)), m.waits)
	end := arch.tsc_us() + 1_000_000
	for intrinsics.volatile_load(&m.done) != m.waits {
		if arch.tsc_us() > end {
			klib.log_line("WARN", "Timeout: IOMMU command")
			return
		}
		arch.pause()
	}
}

// Finds the IOMMU and takes memory away from every device. AMD IOMMU 3.11, 2.3.1 and 5.2
@(private)
iommu_init :: proc "contextless" () {
	m := &g_iommu
	table := acpi.g_ivrs
	number: u16
	flags: u8
	registers: u64
	for !table.failed && registers == 0 {
		type := klib.reader_read(&table, u8)
		flags = klib.reader_read(&table, u8)
		length := int(klib.reader_read(&table, u16))
		number = klib.reader_read(&table, u16)
		klib.reader_skip(&table, 2)
		address := klib.reader_read(&table, u64)
		klib.reader_skip(&table, length - 16)
		if type == BLOCK_HARDWARE && !table.failed {
			registers = address
		}
	}
	if registers == 0 || !memory.device_map(registers, IOMMU_BYTES, .Uncached) {
		klib.log_line("WARN", "No IOMMU: devices can reach all memory")
		return
	}
	arch.mmio_write64(registers + CONTROL, 0) // the firmware may have used it

	m.devices = ([^]Device_Entry)(uintptr(memory.boot_push_pages(DEVICE_ENTRIES * size_of(Device_Entry) / memory.PAGE_SIZE)))
	for &entry in m.devices[:DEVICE_ENTRIES] {
		entry.pages = ENTRY_VALID // no levels and no access: nothing
	}
	m.commands = ([^][2]u64)(uintptr(memory.boot_push_pages(1)))
	m.events = ([^][2]u64)(uintptr(memory.boot_push_pages(1)))
	arch.mmio_write64(registers + DEVICE_TABLE, u64(uintptr(m.devices)) | DEVICE_ENTRIES * size_of(Device_Entry) / memory.PAGE_SIZE - 1)
	arch.mmio_write64(registers + COMMAND_BASE, u64(uintptr(m.commands)) | LENGTH_256)
	arch.mmio_write64(registers + EVENT_BASE, u64(uintptr(m.events)) | LENGTH_256)
	for &dev in g_devs {
		if device_number(&dev) == number {
			message_enable(&dev, thread.vector_claim("IOMMU", &m.happened))
		}
	}
	// How the firmware wants the four bits for the bus. 5.2.2.1, table 92
	f := u64(flags)
	bus := (f & 1) << 1 | (f >> 1 & 3) << 8 | (f >> 3 & 1) << 11 | (f >> 5 & 1) << 10
	arch.mmio_write64(registers + CONTROL, bus | CONTROL_ON)
	m.registers = registers
	if arch.mmio_read64(registers + FEATURES) & FEATURE_ALL != 0 {
		command_send(INVALIDATE_ALL)
	}
	commands_finish()
	thread.start("iommu", events_run)
	klib.log_line("INFO", "IOMMU on: devices reach only what is theirs")
}

// Says which device was refused what. At most once a second, so that none can flood the log.
@(private)
events_run :: proc "contextless" () -> ! {
	m := &g_iommu
	for {
		thread.wait(&m.happened)
		arch.mmio_write64(m.registers + IOMMU_STATUS, STATUS_EVENTS)
		head := arch.mmio_read64(m.registers + EVENT_HEAD)
		tail := arch.mmio_read64(m.registers + EVENT_TAIL)
		if head != tail {
			event := m.events[head / 16 % 256]
			klib.log_prefix("WARN")
			klib.log_puts("IOMMU: ")
			if event[0] >> 60 == EVENT_PAGE_FAULT {
				klib.log_puts("a device may not touch ")
				klib.log_put_hex(event[1])
			} else {
				klib.log_puts("event ")
				klib.log_put_u64(event[0] >> 60)
			}
			klib.log_puts(", device ")
			klib.log_put_hex(event[0] & 0xFFFF)
			klib.log_putc('\n')
			arch.mmio_write64(m.registers + EVENT_HEAD, tail)
		}
		thread.sleep_ms(1000)
	}
}
