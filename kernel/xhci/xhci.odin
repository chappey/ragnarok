/*
The xHCI driver: finds every controller, starts it and gives it to usb. Follows
xHCI 1.2. Others call init once.
*/
package xhci

import "base:intrinsics"
import "kernel:arch"
import "kernel:dsa"
import "kernel:log"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"
import "kernel:usb"

@(private)
Controller :: struct {
	using host:   usb.Host, // first, so that a Host is a Controller
	device:       ^pci.Device,
	operational:  u64,
	runtime:      u64,
	doorbells:    u64,
	context_size: u64, // 32 or 64
	contexts:     [^]u64, // the output context of each slot, for the controller
	commands:     Ring,
	events:       [^]TRB,
	event_at:     u32,
	event_cycle:  u32,
	command:      Reply,
	lost:         bool, // its command ring does not even stop any more
	detaching:      bool, // some slot is
	mutex:        thread.Mutex, // one command at a time
	slots:        []Slot, // by slot number; 0 is not used
}

@(private)
Slot :: struct {
	route:   usb.Route,
	storage: ^dsa.Arena, // of the device
	gone:    bool, // no transfer starts any more
	detaching: bool, // its pipes are to be let go, and then:
	detached: thread.Event,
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
	event:  thread.Event,
	trb:    u64, // the command that it is to, or 0. Not for transfers
	code:   u8,
	slot:   u8,
	remaining: u32, // bytes that were not moved
}

@(private)
g_controllers: []Controller
@(private)
g_count:       int
@(private)
g_arrived:      thread.Event // some controller has reported something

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
			usb.host_add(c)
		} else {
			pci.dma_disable(&dev)
		}
	}
	if g_count > 0 {
		thread.start("usb", run, .Urgent)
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
			if intrinsics.atomic_exchange(&c.detaching, false) {
				slots_detach(&c)
			}
		}
		thread.wait(&g_arrived)
	}
}

@(private)
slots_detach :: proc "contextless" (c: ^Controller) {
	for &slot in c.slots {
		if intrinsics.atomic_exchange(&slot.detaching, false) {
			for &pipe in slot.pipes {
				if pipe != nil {
					usb.pipe_closed(pipe)
					pipe = nil
				}
			}
			reply_complete(&slot.reply, GONE, 0, 0)
			thread.raise(&slot.detached)
		}
	}
}

// Wakes whoever waits for a device behind a port that lost it. The rest is up to usb.
@(private)
port_event :: proc "contextless" (c: ^Controller, port: u8) {
	if port == 0 || port > c.ports {
		return
	}
	if arch.mmio_read32(port_address(c, port)) & PORT_CONNECTED == 0 {
		for &slot in c.slots {
			if slot.route.port == port {
				intrinsics.atomic_store(&slot.gone, true)
				reply_complete(&slot.reply, GONE, 0, 0)
			}
		}
	}
	usb.ports_changed()
}

// xHCI 1.2, 4.22.1 and 7.1
@(private)
firmware_handoff :: proc "contextless" (registers: u64, capabilities: u32) {
	offset := u64(capabilities >> 16) << 2
	for _ in 0 ..< 32 { // our choice, to get out of a list that loops
		if offset == 0 || !memory.is_mapped(registers + offset, 8) {
			return
		}
		value := arch.mmio_read32(registers + offset)
		if value & 0xFF == 1 {
			arch.mmio_write32(registers + offset, value | 1 << 24)
			// Firmware that never answers must not cost us the keyboard, so carry on regardless.
			log.mmio_wait32("USB handoff from firmware", registers + offset, 1 << 16, 0, HANDOFF_MS)
			arch.mmio_write32(registers + offset + 4, 0xE000_0000) // no more SMIs, nor any that waits. 7.1.2
			return
		}
		next := u64((value >> 8) & 0xFF) << 2
		if next == 0 {
			return
		}
		offset += next
	}
}

// xHCI 1.2, 4.2 (the order of steps)
@(private)
start :: proc "contextless" (c: ^Controller, dev: ^pci.Device) -> bool {
	registers := pci.bar_map(dev, 0)
	if registers == 0 {
		return false
	}
	pci.device_enable(dev, "xhci")
	c.device = dev
	capabilities := arch.mmio_read32(registers + HCCPARAMS)
	registers_init(c, registers, capabilities) or_return
	firmware_handoff(registers, capabilities)
	reset(c) or_return
	if !pci.message_enable(dev, thread.vector_alloc("USB", &g_arrived)) {
		log.line("WARN", "USB: no MSI-X")
		return false
	}
	memory_init(c, arch.mmio_read32(registers + HCSPARAMS2))
	arch.mmio_write32(c.operational + USBCMD, 1 << 2 | 1) // run, with interrupts
	log.mmio_wait32("USB controller start", c.operational + USBSTS, 1, 0, RESET_MS) or_return

	for port in 1 ..= c.ports {
		address := port_address(c, port)
		status := arch.mmio_read32(address)
		if status & PORT_POWER == 0 { // xHCI 1.2, 4.19.4
			arch.mmio_write32(address, status & PORT_KEEP | PORT_POWER)
		}
	}
	return true
}

// Finds the parts of the controller's registers, and how many slots and ports it has. xHCI 1.2, 5.3
@(private)
registers_init :: proc "contextless" (c: ^Controller, registers: u64, capabilities: u32) -> bool {
	limits := arch.mmio_read32(registers + HCSPARAMS1)
	slots, ports := limits & 0xFF, u8(limits >> 24)
	c.operational = registers + u64(arch.mmio_read8(registers))
	c.doorbells = registers + u64(arch.mmio_read32(registers + DBOFF) &~ 3)
	c.runtime = registers + u64(arch.mmio_read32(registers + RTSOFF) &~ 0x1F)
	c.context_size = 64 if capabilities & (1 << 2) != 0 else 32
	if slots == 0 || ports == 0 ||
	   !memory.is_mapped(c.operational, PORTSC + u64(ports) * 0x10) ||
	   !memory.is_mapped(c.doorbells, u64(slots + 1) * 4) ||
	   !memory.is_mapped(c.runtime, 0x40) {
		log.line("WARN", "USB: invalid controller registers")
		return false
	}
	if capabilities & 1 == 0 { // xHCI 1.2, 5.3.6 (AC64): our buffers may lie above 4 GiB
		log.line("WARN", "USB: the controller has no 64-bit addresses")
		return false
	}
	c.slots = memory.boot_push(Slot, int(slots) + 1)
	c.host = {
		dma_map     = host_dma_map,
		ports       = ports,
		port_status = port_status,
		port_enable = port_enable,
		address     = device_address,
		detach      = device_detach,
		release     = device_release,
		packet_size = device_packet_size,
		hub         = device_hub,
		control     = device_control,
		pipe_open   = pipe_open,
		pipe_refill = pipe_refill,
		bulk_open   = bulk_open,
		bulk        = bulk,
		bulk_reset  = bulk_reset,
	}
	return true
}

// Stops and resets the controller. xHCI 1.2, 4.2 and 5.4
@(private)
reset :: proc "contextless" (c: ^Controller) -> bool {
	// Write no operational register while the controller is not ready.
	log.mmio_wait32("USB controller ready", c.operational + USBSTS, 1 << 11, 0, RESET_MS) or_return
	arch.mmio_write32(c.operational + USBCMD, arch.mmio_read32(c.operational + USBCMD) &~ 1)
	log.mmio_wait32("USB controller halt", c.operational + USBSTS, 1, 1, HALT_MS) or_return
	arch.mmio_write32(c.operational + USBCMD, 1 << 1)
	// Those of Intel can stop the whole machine if a register is read sooner.
	// https://github.com/torvalds/linux/blob/v6.12/drivers/usb/host/xhci.c#L217-L225
	thread.sleep_ms(1)
	log.mmio_wait32("USB controller reset", c.operational + USBCMD, 1 << 1, 0, RESET_MS) or_return
	log.mmio_wait32("USB controller ready", c.operational + USBSTS, 1 << 11, 0, RESET_MS) or_return
	// Scratchpad buffers are pages of the controller's own size. xHCI 1.2, 5.4.3
	if arch.mmio_read32(c.operational + PAGES) & 1 == 0 {
		log.line("WARN", "USB: no support for 4 KiB pages")
		return false
	}
	return true
}

// Gives the controller all memory that it works with: contexts, scratchpads, and the two rings.
@(private)
memory_init :: proc "contextless" (c: ^Controller, buffers: u32) {
	c.contexts = ([^]u64)(uintptr(pci.dma_alloc(c.device, 1)))
	// It may use every scratchpad buffer that it asks for. xHCI 1.2, 4.20
	if count := int((buffers >> 21) & 0x1F << 5 | buffers >> 27); count > 0 {
		list := ([^]u64)(uintptr(pci.dma_alloc(c.device, int(memory.pages_of(u64(count) * 8)))))
		for i in 0 ..< count {
			list[i] = pci.dma_alloc(c.device, 1)
		}
		c.contexts[0] = u64(uintptr(list))
	}
	ring_init(&c.commands, pci.dma_alloc(c.device, 1))
	c.events = ([^]TRB)(uintptr(pci.dma_alloc(c.device, 1)))
	c.event_cycle = 1
	segments := (^ERST_Entry)(uintptr(pci.dma_alloc(c.device, 1)))
	segments^ = {ring_base = u64(uintptr(c.events)), ring_size = RING_TRBS}

	// xHCI 1.2, 5.4 and 5.5
	arch.mmio_write32(c.operational + CONFIG, u32(len(c.slots) - 1))
	arch.mmio_write64(c.operational + DCBAAP, u64(uintptr(c.contexts)))
	arch.mmio_write64(c.operational + CRCR, u64(uintptr(c.commands.trbs)) | 1)
	arch.mmio_write32(c.runtime + ERSTSZ, 1)
	arch.mmio_write64(c.runtime + ERDP, segments.ring_base)
	arch.mmio_write64(c.runtime + ERSTBA, u64(uintptr(segments)))
	arch.mmio_write32(c.runtime + IMOD, 0) // no delay
	arch.mmio_write32(c.runtime + IMAN, 3) // on, and clear what is pending. xHCI 1.2, 5.5.2.1
	arch.mfence()
}

@(private)
host_dma_map :: proc "contextless" (host: ^usb.Host, start, bytes: u64) {
	pci.dma_map((^Controller)(host).device, start, bytes)
}

@(private)
port_address :: proc "contextless" (c: ^Controller, port: u8) -> u64 {
	return c.operational + PORTSC + u64(port - 1) * 0x10
}

// True if the link of a USB 3 port is stuck where only a warm reset gets it out. A port of USB 2 never says
// so. xHCI 1.2, 4.19.8 and 5.4.8
@(private)
port_is_stuck :: proc "contextless" (status: u32) -> bool {
	link := (status >> 5) & 0xF
	return status & PORT_COLD != 0 || (status & PORT_POWER != 0 && (link == LINK_INACTIVE || link == LINK_COMPLIANCE))
}

// Clears every change it sees, as the next one is reported only then. xHCI 1.2, 4.19.2
@(private)
port_status :: proc "contextless" (host: ^usb.Host, port: u8) -> (connected, changed: bool) {
	address := port_address((^Controller)(host), port)
	status := arch.mmio_read32(address)
	if status & PORT_CHANGES != 0 {
		arch.mmio_write32(address, status & (PORT_KEEP | PORT_CHANGES))
	}
	// The port reports once the reset is done. If that did not help it is left alone, or this would go on forever.
	if port_is_stuck(status) && status & (PORT_RESET | PORT_RESET_DONE) == 0 {
		arch.mmio_write32(address, status & PORT_KEEP | PORT_WARM)
		return false, false
	}
	return status & PORT_CONNECTED != 0, status & PORT_NEW != 0
}

// xHCI 1.2, 4.3.1
@(private)
port_enable :: proc "contextless" (host: ^usb.Host, port: u8, reset: bool) -> usb.Speed {
	address := port_address((^Controller)(host), port)
	status := arch.mmio_read32(address)
	if reset || status & PORT_ENABLED == 0 { // a USB 2 port; the others enable themselves
		arch.mmio_write32(address, status & PORT_KEEP | PORT_RESET)
		end := arch.tsc_us() + RESET_MS * 1000
		for {
			thread.sleep_ms(usb.RECOVERY_MS) // also what the device needs once it is enabled
			is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
			status = arch.mmio_read32(address)
			if status & (PORT_RESET | PORT_ENABLED) == PORT_ENABLED {
				break
			}
			if status & PORT_CONNECTED == 0 || is_late {
				return .None
			}
		}
	}
	speed := (status >> 10) & 0xF
	return usb.Speed(speed) if speed <= u32(max(usb.Speed)) else .None
}
