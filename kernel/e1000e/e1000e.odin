/*
Intel gigabit Ethernet: the 82574L, the 82540EM of many virtual machines, and the controller in chipsets with an I219
PHY. Follows the 82574 and I217 datasheets, see spec.odin. One queue per direction, no offloads, and wake-on-LAN stays as
the firmware left it. Drivers 11
*/
// [doc:drivers#11]
package e1000e

import "base:intrinsics"
import "kernel:arch"
import "kernel:card"
import "kernel:log"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"

@(private)
ENTRIES :: 128 // our choice: more than the slots, so a ring is never full. Must be a multiple of 8. 82574, 7.1.8
@(private)
WAIT_MS :: 100 // our choice: for all other waits
@(private)
FLAG_MS :: 1_000 // our choice: the firmware may hold the PHY this long
@(private)
POLL_US :: 2_000 // our choice: slower than 64 slots can fill (0.8 ms), but the only card that needs it is emulated
@(private)
INTERVAL :: 200 // our choice: at least 51 us between interrupts. 82574, 10.2.4.2

@(private)
Kind :: enum u8 {
	Old, // PCI, without MSI
	Own, // PCI Express card
	Chipset, // shares its PHY with the management engine
}

@(private)
Ring :: struct {
	descriptors: [^]Descriptor, // written by the card
	slots:       ^card.Slots,
	slot_of:     [ENTRIES]u8,
	in_use:        [card.SLOTS]bool,
	first, next: u32, // the oldest entry that the card owns, and the next to submit
	tail:        u64, // the register
}

@(private)
g_registers: u64
@(private)
g_rings: [card.Direction]Ring
@(private)
g_link: bool
@(private)
g_dev: ^pci.Device
@(private)
g_kind: Kind
@(private)
g_mac: [2]u32 // the values of RAL0 and RAH0
@(private)
g_vector: u8 // 0: the card is polled

@(private)
kind_of :: proc "contextless" (dev: pci.Device) -> (kind: Kind, ok: bool) {
	if dev.vendor_id != 0x8086 {
		return
	}
	switch dev.device_id {
	case 0x100E:                         return .Old, true // 82540EM
	case 0x10D3:                         return .Own, true // 82574L
	case 0x15B7, 0x15B8, 0x15D7, 0x15D8: return .Chipset, true // I219-LM and I219-V, two of each
	case 0x15BB, 0x15BC, 0x15BD, 0x15BE: return .Chipset, true // the same for later chipsets
	}
	return
}

// Starts the first supported card. Its interrupts raise `arrived`.
open :: proc "contextless" (receive, send: ^card.Slots, arrived: ^thread.Event) -> (c: card.Card, ok: bool) {
	for &dev in pci.g_devs {
		kind := kind_of(dev) or_continue
		if c, ok = card_start(&dev, kind, {.Receive = receive, .Send = send}, arrived); ok {
			return
		}
		log.line("WARN", "e1000e: cannot start the card")
		pci.dma_disable(&dev)
	}
	return {}, false
}

@(private)
register_read :: proc "contextless" (at: u64) -> u32 {
	return arch.mmio_read32(g_registers + at)
}

@(private)
register_write :: proc "contextless" (at: u64, value: u32) {
	arch.mmio_write32(g_registers + at, value)
}

// 82574, 4.6 (the order of steps)
@(private)
card_start :: proc "contextless" (dev: ^pci.Device, kind: Kind, slots: [card.Direction]^card.Slots, arrived: ^thread.Event) -> (c: card.Card, ok: bool) {
	g_registers = pci.bar_map(dev, 0)
	if g_registers == 0 || !memory.is_mapped(g_registers, REGISTERS_BYTES) {
		return
	}
	pci.device_enable(dev, "e1000e")

	// The card or the firmware has loaded the MAC address into these registers. Save it, as the reset may clear it.
	low, high := register_read(RAL0), register_read(RAH0)
	reset(kind) or_return
	if register_read(RAH0) & RAH_VALID != 0 {
		low, high = register_read(RAL0), register_read(RAH0)
	}
	c.mac = {u8(low), u8(low >> 8), u8(low >> 16), u8(low >> 24), u8(high), u8(high >> 8)}
	if (low == 0 && high & 0xFFFF == 0) || low & 1 != 0 { // zero, or a multicast address
		log.line("WARN", "e1000e: the card has no valid MAC address")
		return
	}
	g_dev, g_kind, g_mac = dev, kind, {low, high & 0xFFFF | RAH_VALID}
	for &ring, direction in g_rings {
		pci.dma_map(dev, u64(uintptr(slots[direction])), size_of(card.Slots))
		base := pci.dma_alloc(dev, 1)
		#assert(ENTRIES * size_of(Descriptor) <= memory.PAGE_SIZE)
		registers := u64(RDBAL) if direction == .Receive else TDBAL
		ring = {descriptors = ([^]Descriptor)(uintptr(base)), slots = slots[direction], tail = registers + (RDT - RDBAL)}
	}

	c.link = &g_link
	c.submit, c.notify, c.reap, c.interrupt_ack, c.close, c.reopen = submit, notify, reap, interrupt_ack, close, reopen
	// MSI, not MSI-X, as that would need a mapping of causes to vectors. 82574, 7.4.1
	if kind != .Old {
		g_vector = thread.vector_alloc("e1000e", arrived)
		if g_vector != 0 && !pci.msi_enable(dev, g_vector) {
			g_vector = 0
		}
	}
	if g_vector == 0 {
		c.poll_us = POLL_US
	}
	registers_set()
	return c, true
}

// Sets the registers after a reset. The rings must be empty.
@(private)
registers_set :: proc "contextless" () {
	register_write(RAL0, g_mac[0])
	register_write(RAH0, g_mac[1])
	for i in u64(0) ..< 128 {
		register_write(MTA + i * 4, 0)
	}

	if g_kind == .Own {
		register_write(GCR, register_read(GCR) | GCR_BIT_22)
	}
	register_write(CTRL, register_read(CTRL) &~ CTRL_FORCE | CTRL_LINK_UP) // use the speed that the PHY negotiates. 82574, 4.6.3.2
	phy_power_up(g_kind)

	for ring in g_rings {
		registers, base := ring.tail - (RDT - RDBAL), u64(uintptr(ring.descriptors))
		register_write(registers, u32(base))
		register_write(registers + (RDBAH - RDBAL), u32(base >> 32))
		register_write(registers + (RDLEN - RDBAL), ENTRIES * size_of(Descriptor))
		register_write(registers + (RDH - RDBAL), 0)
		register_write(ring.tail, 0)
	}

	// Inter-packet gaps. 82574, 4.6.6; I217, 11.1.2.4.2
	register_write(TIPG, 10 | 10 << 10 | 10 << 20 if g_kind == .Old else 8 | 8 << 10 | 7 << 20)
	register_write(TCTL, TCTL_ON | TCTL_PAD | TCTL_COLLISIONS)
	register_write(RCTL, RCTL_ON | RCTL_MULTICAST | RCTL_BROADCAST | RCTL_STRIP_CRC)
	register_write(ITR, INTERVAL)
	register_write(IMS, CAUSE_SENT | CAUSE_LINK | CAUSE_FEW | CAUSE_OVERRUN | CAUSE_RECEIVED)
}

// Masks and clears all interrupts and stops DMA, as another card uses the vector and the slots from here on.
// 82574, 4.6.1 and 10.2.4.1
@(private)
close :: proc "contextless" () {
	register_write(IMC, max(u32))
	register_write(RCTL, 0)
	register_write(TCTL, TCTL_PAD)
	register_read(ICR) // also flushes the posted writes above
	pci.dma_disable(g_dev)
	g_link = false
}

// DMA is only enabled after the reset, which drops the old slots. The interrupt stays masked until registers_set.
@(private)
reopen :: proc "contextless" () -> bool {
	reset(g_kind) or_return
	pci.device_enable(g_dev, "e1000e")
	for &ring in g_rings {
		ring.in_use, ring.first, ring.next = {}, 0, 0
		intrinsics.mem_zero_volatile(ring.descriptors, ENTRIES * size_of(Descriptor))
	}
	if g_vector != 0 {
		pci.msi_enable(g_dev, g_vector)
	}
	registers_set()
	return true
}

// Stops DMA and resets the card, but not the PHY. 82574, 4.6.1 and 4.6.2; I217, 11.1.2.2.1
@(private)
reset :: proc "contextless" (kind: Kind) -> bool {
	register_write(IMC, max(u32))
	register_write(RCTL, 0)
	register_write(TCTL, TCTL_PAD)
	if kind != .Old {
		register_write(CTRL, register_read(CTRL) | CTRL_MASTER_DISABLE)
		log.mmio_wait32("Network card stop", g_registers + STATUS, STATUS_MASTER, 0, WAIT_MS) // reset even if it does not stop
	}
	// The reset releases the flag.
	if kind == .Chipset {
		swflag_acquire()
	}
	register_write(CTRL, register_read(CTRL) | CTRL_RESET)
	thread.sleep_ms(20) // our choice: 1 us is required before the next access, and the card also reloads its NVM
	log.mmio_wait32("Network card reset", g_registers + CTRL, CTRL_RESET, 0, WAIT_MS) or_return
	register_write(IMC, max(u32))
	register_read(ICR)
	return true
}

// Acquires the registers that are shared with the hardware and the firmware. I217, 11.1.2.2.17
@(private)
swflag_acquire :: proc "contextless" () -> bool {
	end := arch.tsc_us() + FLAG_MS * 1000
	for {
		is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
		register_write(EXTCNF_CTRL, register_read(EXTCNF_CTRL) | SOFTWARE_FLAG)
		if register_read(EXTCNF_CTRL) & SOFTWARE_FLAG != 0 {
			return true
		}
		if is_late {
			swflag_release() // a grant that comes later would lock out the firmware
			log.line("WARN", "e1000e: the firmware does not release the PHY")
			return false
		}
		thread.sleep_ms(1)
	}
}

@(private)
swflag_release :: proc "contextless" () {
	register_write(EXTCNF_CTRL, register_read(EXTCNF_CTRL) &~ SOFTWARE_FLAG)
}

// Powers up the PHY if necessary. It negotiates the link on its own.
@(private)
phy_power_up :: proc "contextless" (kind: Kind) {
	if kind == .Chipset && !swflag_acquire() {
		return
	}
	if value, ok := mdic_access(MDIC_READ | PHY_CONTROL << 16); ok && value & (PHY_OFF | PHY_ISOLATED) != 0 {
		mdic_access(MDIC_WRITE | PHY_CONTROL << 16 | value &~ (PHY_OFF | PHY_ISOLATED) | PHY_NEGOTIATE | PHY_RENEGOTIATE)
	}
	if kind == .Chipset {
		swflag_release()
	}
}

@(private)
mdic_access :: proc "contextless" (command: u32) -> (value: u32, ok: bool) {
	register_write(MDIC, command | MDIC_PHY)
	if !log.mmio_wait32("Network card PHY", g_registers + MDIC, MDIC_READY, MDIC_READY, WAIT_MS) {
		return
	}
	value = register_read(MDIC)
	return value & 0xFFFF, value & MDIC_ERROR == 0
}

@(private)
submit :: proc "contextless" (direction: card.Direction, slot: u32, bytes: u32 = 0) {
	ring := &g_rings[direction]
	if slot >= card.SLOTS || ring.in_use[slot] {
		return
	}
	ring.in_use[slot] = true
	at := ring.next % ENTRIES
	ring.slot_of[at] = u8(slot)
	ring.next += 1
	ring.descriptors[at] = {
		address = u64(uintptr(&ring.slots[slot])) + card.HEADER_BYTES,
		length  = u16(bytes),
		more    = COMMAND if direction == .Send else 0,
	}
}

// The tail is the first entry that the card does not own. 82574, 7.1.8 and 7.2.4
@(private)
notify :: proc "contextless" (direction: card.Direction) {
	ring := &g_rings[direction]
	arch.mfence()
	register_write(ring.tail, ring.next % ENTRIES)
}

@(private)
reap :: proc "contextless" (direction: card.Direction) -> (slot: u32, bytes: u32, ok: bool) {
	ring := &g_rings[direction]
	if ring.first == ring.next {
		return
	}
	at := ring.first % ENTRIES
	d := &ring.descriptors[at]
	status := intrinsics.atomic_load_explicit(&d.status, .Acquire)
	if status & STATUS_DONE == 0 {
		return
	}
	slot = u32(ring.slot_of[at])
	ring.first += 1
	ring.in_use[slot] = false
	if direction == .Receive {
		length := u32(intrinsics.volatile_load(&d.length))
		if status & STATUS_LAST != 0 && intrinsics.volatile_load(&d.errors) == 0 &&
		   length >= card.FRAME_BYTES_LEAST && length <= card.FRAME_BYTES_MOST {
			bytes = length
		}
	}
	return slot, bytes, true
}

// Reading ICR clears the causes, which allows the next interrupt. 82574, 10.2.4.1
@(private)
interrupt_ack :: proc "contextless" () {
	register_read(ICR)
	up := register_read(STATUS) & STATUS_LINK != 0
	if up != g_link {
		g_link = up
		log.line("INFO", "Network: the cable is connected" if up else "Network: the cable is not connected")
	}
}