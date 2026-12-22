/*
The xHCI driver: finds every controller, starts it and attaches what is plugged
in. Follows xHCI 1.2. Others call init once.
*/
package xhci

import "../arch"
import "../base"
import "../thread"
import "../memory"
import "../pci"
import "../usb"

@(private)
Controller :: struct {
	using host:   usb.Host, // first, so that a Host is a Controller
	operational:  u64,
	runtime:      u64,
	doorbells:    u64,
	ports:        u64,
	context_size: u64, // 32 or 64
	contexts:     [^]u64, // the output context of each slot, for the controller
	commands:     Ring,
	events:       [^]TRB,
	event_at:     u32,
	event_cycle:  u32,
	command:      Reply,
	mutex:        thread.Mutex, // one command at a time
	slots:        []Slot, // by slot number; 0 is not used
}

@(private)
Slot :: struct {
	place:   usb.Place,
	input:   u64, // the context that commands read
	output:  u64, // the context that the controller keeps
	last:    u32, // the highest endpoint in use
	control: Ring,
	reply:   Reply, // to the one control or bulk transfer that is running
	pipes:   [32]^usb.Pipe,
	rings:   [32]Ring, // by endpoint index, as pipes
}

// What came back for something we wait for.
@(private)
Reply :: struct {
	signal: thread.Signal,
	code:   u8,
	slot:   u8,
	left:   u32, // bytes that were not moved
	lost:   bool, // an answer did not come in time
}

@(private)
g_controllers: []Controller
@(private)
g_count:       int
@(private)
g_signal:      thread.Signal // some controller has reported something

@(private)
is_xhci :: proc "contextless" (dev: pci.Device) -> bool {
	return dev.class == 0x0C && dev.subclass == 0x03 && dev.progif == 0x30
}

init :: proc "contextless" () {
	found := 0
	for dev in pci.g_devs {
		found += int(is_xhci(dev))
	}
	if found == 0 {
		return
	}
	g_controllers = memory.boot_push(Controller, found)
	for &dev in pci.g_devs {
		if !is_xhci(dev) {
			continue
		}
		c := &g_controllers[g_count]
		c^ = {}
		if start(c, &dev) {
			g_count += 1
		}
	}
	if g_count == 0 {
		return
	}
	thread.start("usb", run, .Urgent)
	for &c in g_controllers[:g_count] {
		attach_ports(&c)
	}
}

// Handles what the controllers report, and never waits for a transfer itself. One thread for all of them, so
// that input has a single producer.
@(private)
run :: proc "contextless" () -> ! {
	for {
		for &c in g_controllers[:g_count] {
			for {
				event := event_pop(&c) or_break
				event_handle(&c, event)
			}
		}
		thread.wait(&g_signal)
	}
}

// xHCI 1.2, 4.22.1 and 7.1
@(private)
firmware_leave :: proc "contextless" (registers: u64, capabilities: u32) {
	offset := u64(capabilities >> 16) << 2
	for _ in 0 ..< 32 { // our choice, to get out of a list that loops
		if offset == 0 || !memory.is_mapped(registers + offset, 8) {
			return
		}
		value := arch.mmio_read32(registers + offset)
		if value & 0xFF == 1 {
			arch.mmio_write32(registers + offset, value | 1 << 24)
			// Firmware that never answers must not cost us the keyboard, so carry on regardless.
			base.mmio_wait32("USB handoff from firmware", registers + offset, 1 << 16, 0, HANDOFF_MS)
			arch.mmio_write32(registers + offset + 4, 0) // no more SMIs
			return
		}
		next := u64((value >> 8) & 0xFF) << 2
		if next == 0 {
			return
		}
		offset += next
	}
}

// xHCI 1.2, 4.2 (the order of steps) and 5.3 to 5.5 (the registers)
@(private)
start :: proc "contextless" (c: ^Controller, dev: ^pci.Device) -> bool {
	registers := pci.bar_map(dev, 0)
	if registers == 0 {
		return false
	}
	pci.enable_mmio_dma(dev)
	limits := arch.mmio_read32(registers + 0x04)
	buffers := arch.mmio_read32(registers + 0x08)
	capabilities := arch.mmio_read32(registers + 0x10)
	c.operational = registers + u64(arch.mmio_read8(registers))
	c.doorbells = registers + u64(arch.mmio_read32(registers + 0x14) &~ 3)
	c.runtime = registers + u64(arch.mmio_read32(registers + 0x18) &~ 0x1F)
	c.context_size = 64 if capabilities & (1 << 2) != 0 else 32
	slots := limits & 0xFF
	c.ports = u64(limits >> 24)
	if slots == 0 || c.ports == 0 ||
	   !memory.is_mapped(c.operational, PORTSC + c.ports * 0x10) ||
	   !memory.is_mapped(c.doorbells, u64(slots + 1) * 4) ||
	   !memory.is_mapped(c.runtime, 0x40) {
		base.log_line("WARN", "USB: the controller's registers make no sense")
		return false
	}
	if capabilities & 1 == 0 { // xHCI 1.2, 5.3.6 (AC64): our buffers may lie above 4 GiB
		base.log_line("WARN", "USB: the controller cannot reach all memory")
		return false
	}
	firmware_leave(registers, capabilities)

	// Write no operational register while the controller is not ready. xHCI 1.2, 4.2
	if !base.mmio_wait32("USB controller ready", c.operational + USBSTS, 1 << 11, 0, RESET_MS) {
		return false
	}
	arch.mmio_write32(c.operational + USBCMD, arch.mmio_read32(c.operational + USBCMD) &~ 1)
	if !base.mmio_wait32("USB controller halt", c.operational + USBSTS, 1, 1, HALT_MS) {
		return false
	}
	arch.mmio_write32(c.operational + USBCMD, 1 << 1)
	if !base.mmio_wait32("USB controller reset", c.operational + USBCMD, 1 << 1, 0, RESET_MS) ||
	   !base.mmio_wait32("USB controller ready", c.operational + USBSTS, 1 << 11, 0, RESET_MS) {
		return false
	}
	// Scratchpad buffers are pages of the controller's own size. xHCI 1.2, 5.4.3
	if arch.mmio_read32(c.operational + PAGES) & 1 == 0 {
		base.log_line("WARN", "USB: no support for 4 KiB pages")
		return false
	}
	if !pci.message_enable(dev, thread.vector_claim("USB", &g_signal)) {
		base.log_line("WARN", "USB: no MSI-X")
		return false
	}

	c.slots = memory.boot_push(Slot, int(slots) + 1)
	c.contexts = ([^]u64)(uintptr(memory.boot_push_pages(1)))
	// The controller may use every scratchpad buffer it asks for. xHCI 1.2, 4.20
	if count := int((buffers >> 21) & 0x1F << 5 | buffers >> 27); count > 0 {
		pages := (count * 8 + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE
		list := ([^]u64)(uintptr(memory.boot_push_pages(pages)))
		for i in 0 ..< count {
			list[i] = memory.boot_push_pages(1)
		}
		c.contexts[0] = u64(uintptr(list))
	}
	ring_init(&c.commands)
	c.events = ([^]TRB)(uintptr(memory.boot_push_pages(1)))
	c.event_cycle = 1
	segments := (^ERST_Entry)(uintptr(memory.boot_push_pages(1)))
	segments^ = {ring_base = u64(uintptr(c.events)), ring_size = RING_TRBS}

	arch.mmio_write32(c.operational + CONFIG, slots)
	arch.mmio_write64(c.operational + DCBAAP, u64(uintptr(c.contexts)))
	arch.mmio_write64(c.operational + CRCR, u64(uintptr(c.commands.trbs)) | 1)
	arch.mmio_write32(c.runtime + ERSTSZ, 1)
	arch.mmio_write64(c.runtime + ERDP, segments.ring_base)
	arch.mmio_write64(c.runtime + ERSTBA, u64(uintptr(segments)))
	arch.mmio_write32(c.runtime + IMOD, 0) // no delay
	arch.mmio_write32(c.runtime + IMAN, 3) // on, and clear what is pending. xHCI 1.2, 5.5.2.1
	arch.mfence()
	arch.mmio_write32(c.operational + USBCMD, 1 << 2 | 1) // run, with interrupts
	if !base.mmio_wait32("USB controller start", c.operational + USBSTS, 1, 0, RESET_MS) {
		return false
	}

	c.host = {
		address     = device_address,
		packet_size = device_packet_size,
		hub         = device_hub,
		control     = device_control,
		pipe_open   = pipe_open,
		pipe_ask    = pipe_ask,
		bulk_open   = bulk_open,
		bulk        = bulk,
		bulk_reset  = bulk_reset,
	}
	return true
}

// xHCI 1.2, 4.3.1 and 4.19.4
@(private)
attach_ports :: proc "contextless" (c: ^Controller) {
	for port in 0 ..< c.ports {
		address := c.operational + PORTSC + port * 0x10
		status := arch.mmio_read32(address)
		if status & PORT_POWER == 0 {
			arch.mmio_write32(address, status & PORT_KEEP | PORT_POWER)
		}
	}
	// The reset dropped every connection; give them time to come back.
	thread.sleep_ms(usb.DEBOUNCE_MS)
	for port in 0 ..< c.ports {
		address := c.operational + PORTSC + port * 0x10
		status := arch.mmio_read32(address)
		if status & PORT_CONNECTED == 0 {
			continue
		}
		if status & PORT_ENABLED == 0 { // a USB 2 port; the others enable themselves
			arch.mmio_write32(address, status & PORT_KEEP | PORT_RESET)
			if !base.mmio_wait32("USB port reset", address, PORT_RESET | PORT_ENABLED, PORT_ENABLED, RESET_MS) {
				continue
			}
			thread.sleep_ms(usb.RECOVERY_MS)
			status = arch.mmio_read32(address)
		}
		arch.mmio_write32(address, status & PORT_KEEP | PORT_CHANGES)
		speed := (status >> 10) & 0xF
		if speed == 0 || speed > u32(max(usb.Speed)) {
			continue
		}
		usb.attach(c, {port = u8(port + 1), speed = usb.Speed(speed)})
	}
}
