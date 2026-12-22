/*
The xHCI driver: the first controller and the first boot keyboard on it.
Follows xHCI 1.2, USB 2.0 and HID 1.11. Others call init, then poll_char.
*/
package xhci

import "../arch"
import "../base"
import "../interrupt"
import "../memory"
import "../pci"

@(private)
RING_SIZE :: u32(64)

@(private)
HALT_MS    :: u64(16)    // xHCI 1.2, 5.4.1.1
@(private)
HANDOFF_MS :: u64(1_000) // xHCI 1.2, 4.22.1
@(private)
REPLY_MS   :: u64(5_000) // xHCI 1.2, 4.6.1 for commands; USB 2.0, 9.2.6.1 for requests
@(private)
USB_DEBOUNCE_MS :: u64(100)   // USB 2.0, 7.1.7.3 (TATTDB): a new connection settles
@(private)
USB_RECOVERY_MS :: u64(10)    // USB 2.0, 7.1.7.5 (TRSTRCY): a device may ignore us after a reset
@(private)
RESET_MS   :: u64(1_000) // our choice: the specification sets no limit

@(private)
Ring :: struct {
	phys:    u64,
	enq:     u32,
	cycle:   u32,
}

@(private)
Ctrl :: struct {
	present:        bool,
	kbd_ready:      bool,
	bar0:           u64,
	op_base:        u64,
	rt_base:        u64,
	db_base:        u64,
	ctx_size:       u64, // 32 or 64 bytes (HCCPARAMS1.CSZ)
	max_slots:      u32,
	max_ports:      u32,
	dcbaa_phys:     u64,
	cmd_ring:       Ring,
	evt_ring_phys:  u64,
	evt_deq:        u32,
	evt_cycle:      u32,
	// Active HID Boot Keyboard state
	kbd_slot:       u32,
	kbd_dci:        u32,
	kbd_mps:        u32,
	kbd_ep0_ring:   Ring,
	kbd_int_ring:   Ring,
	kbd_buf_phys:   u64,
	prev_keys:      [6]u8,
	key_q:          [32]u8,
	key_head:       u32,
	key_tail:       u32,
}

g_ctrl: Ctrl

// xHCI 1.2, 4.9.2 and 6.4.4.1
@(private)
ring_init :: proc "contextless" (r: ^Ring, phys: u64) {
	r.phys  = phys
	r.enq   = 0
	r.cycle = 1
	// Place Link TRB at last slot (RING_SIZE - 1) pointing back to slot 0 with TC=1
	trbs := ([^]TRB)(uintptr(phys))
	trbs[RING_SIZE - 1] = TRB{
		param   = phys,
		status  = 0,
		control = (TRB_LINK << 10) | (1 << 1), // Toggle Cycle (TC)
	}
}

@(private)
ring_push :: proc "contextless" (r: ^Ring, param: u64, status: u32, ctrl_no_cycle: u32) {
	trbs := ([^]TRB)(uintptr(r.phys))
	trbs[r.enq] = TRB{
		param   = param,
		status  = status,
		control = ctrl_no_cycle | (r.cycle & 1),
	}
	r.enq += 1
	if r.enq == RING_SIZE - 1 {
		// Update Link TRB cycle bit to match current cycle, then wrap and flip cycle
		trbs[RING_SIZE - 1].control = (TRB_LINK << 10) | (1 << 1) | (r.cycle & 1)
		r.enq = 0
		r.cycle ~= 1
	}
}

// xHCI 1.2, 5.6
@(private)
ring_doorbell :: proc "contextless" (slot: u32, target: u32) {
	arch.mfence()
	arch.mmio_write32(g_ctrl.db_base + u64(slot) * 4, target)
}

// xHCI 1.2, 4.9.4 and 5.5.2.3.3 (ERDP)
@(private)
evt_pop :: proc "contextless" () -> (TRB, bool) {
	arch.mfence()
	trbs := ([^]TRB)(uintptr(g_ctrl.evt_ring_phys))
	ev := trbs[g_ctrl.evt_deq]
	if (ev.control & 1) != g_ctrl.evt_cycle {
		return TRB{}, false
	}
	g_ctrl.evt_deq += 1
	if g_ctrl.evt_deq == RING_SIZE {
		g_ctrl.evt_deq = 0
		g_ctrl.evt_cycle ~= 1
	}
	// Update Interrupter 0 ERDP (clear EHB bit 3 by writing 1 to it)
	erdp := g_ctrl.evt_ring_phys + u64(g_ctrl.evt_deq) * 16
	arch.mmio_write64(g_ctrl.rt_base + 0x20 + 0x18, erdp | (1 << 3))
	return ev, true
}

@(private)
wait_event :: proc "contextless" (want_type: u32) -> (TRB, bool) {
	arch.cli()
	defer arch.sti()
	end := arch.tsc_us() + REPLY_MS * 1000
	for {
		for {
			ev := evt_pop() or_break
			if (ev.control >> 10) & 0x3F == want_type {
				return ev, true
			}
		}
		if arch.tsc_us() >= end {
			base.log_line("WARN", "Timeout: USB reply")
			return TRB{}, false
		}
		interrupt.wait(end)
	}
}

// xHCI 1.2, 4.6.1; completion codes are in 6.4.5
@(private)
cmd :: proc "contextless" (param: u64, ctrl: u32) -> (TRB, bool) {
	ring_push(&g_ctrl.cmd_ring, param, 0, ctrl)
	ring_doorbell(0, 0)
	ev, ok := wait_event(TRB_CMD_COMPLETION)
	if !ok {
		return ev, false
	}
	cc := (ev.status >> 24) & 0xFF
	return ev, (cc == 1) // 1 = Success
}

// xHCI 1.2, 4.11.2.2 and 6.4.1.2; the setup packet is USB 2.0, 9.3
@(private)
ctrl_transfer :: proc "contextless" (
	slot_id: u32,
	ep0: ^Ring,
	bm_req_type: u8,
	b_req: u8,
	w_val: u16,
	w_idx: u16,
	w_len: u16,
	data_phys: u64,
) -> bool {
	setup_pkt := u64(bm_req_type) |
		(u64(b_req) << 8) |
		(u64(w_val) << 16) |
		(u64(w_idx) << 32) |
		(u64(w_len) << 48)

	trt := u32(0) // No Data Stage
	if w_len > 0 {
		trt = u32(3) if (bm_req_type & 0x80) != 0 else u32(2) // 3=IN, 2=OUT
	}
	// Setup Stage TRB (IDT = bit 6)
	ring_push(ep0, setup_pkt, 8, (TRB_SETUP_STAGE << 10) | (trt << 16) | (1 << 6))

	if w_len > 0 {
		dir := u32(1 << 16) if (bm_req_type & 0x80) != 0 else u32(0)
		ring_push(ep0, data_phys, u32(w_len), (TRB_DATA_STAGE << 10) | dir)
	}

	// Status Stage TRB (DIR opposite of data; IN if no data; IOC = bit 5)
	stat_dir := u32(0)
	if w_len == 0 || (bm_req_type & 0x80) == 0 {
		stat_dir = u32(1 << 16)
	}
	ring_push(ep0, 0, 0, (TRB_STATUS_STAGE << 10) | stat_dir | (1 << 5))

	ring_doorbell(slot_id, 1) // DCI 1 = EP0
	ev, ok := wait_event(TRB_TRANSFER_EVENT)
	if !ok {
		return false
	}
	cc := (ev.status >> 24) & 0xFF
	return (cc == 1 || cc == 13) // 1 = Success, 13 = Short Packet
}

// xHCI 1.2, 6.2.5: an Input Context is a control context, then the slot, then each endpoint.
@(private)
ctx_dw :: proc "contextless" (base_phys: u64, ctx_idx: u64, dw_idx: u64) -> ^u32 {
	return (^u32)(uintptr(base_phys + ctx_idx * g_ctrl.ctx_size + dw_idx * 4))
}

// xHCI 1.2, 4.22.1 and 7.1
@(private)
bios_handoff :: proc "contextless" (bar0: u64, hcc1: u32) {
	xecp := u64((hcc1 >> 16) & 0xFFFF) << 2
	if xecp == 0 {
		return
	}
	off := xecp
	for guard := 0; guard < 32 && off != 0; guard += 1 {
		v := arch.mmio_read32(bar0 + off)
		cap_id := v & 0xFF
		if cap_id == 1 { // USBLEGSUP
			arch.mmio_write32(bar0 + off, v | (1 << 24)) // Set OS Owned
			// Firmware that never answers must not cost us the keyboard, so carry on regardless.
			_ = base.mmio_wait32("USB handoff from firmware", bar0 + off, 1 << 16, 0, HANDOFF_MS)
			// Disable legacy SMIs in USBLEGCTLSTS
			arch.mmio_write32(bar0 + off + 4, 0)
			return
		}
		next := u64((v >> 8) & 0xFF) << 2
		if next == 0 {
			break
		}
		off += next
	}
}

// xHCI 1.2, 6.4.1.1
@(private)
queue_kbd_transfer :: proc "contextless" () {
	// Normal TRB for 8-byte HID boot keyboard report, IOC=1 (bit 5), ISP=1 (bit 2)
	ring_push(&g_ctrl.kbd_int_ring, g_ctrl.kbd_buf_phys, 8, (TRB_NORMAL << 10) | (1 << 5) | (1 << 2))
	ring_doorbell(g_ctrl.kbd_slot, g_ctrl.kbd_dci)
}

@(private)
zero_page :: proc "contextless" (phys: u64) {
	q := ([^]u64)(uintptr(phys))
	for i := 0; i < 512; i += 1 {
		q[i] = 0
	}
}

// xHCI 1.2, 6.2.3.6: the interval is 2^n * 125 us. Low and full speed devices count in
// milliseconds and are rounded down; faster ones already give the exponent, plus one.
@(private)
interval :: proc "contextless" (speed: u32, b_interval: u8) -> u32 {
	if speed > 2 {
		return u32(clamp(b_interval, 1, 16)) - 1
	}
	n := u32(3) // 1 ms
	for n < 10 && (u32(1) << (n - 2)) <= u32(b_interval) {
		n += 1
	}
	return n
}

// xHCI 1.2, 4.3 (the order of steps), 6.2.2 (slot context) and 6.2.3 (endpoint context)
@(private)
attach_device :: proc "contextless" (
	root_port: u32,
	route_string: u32,
	speed: u32,
	tt_slot: u32,
	tt_port: u32,
) -> bool {
	// xHCI 1.2, table 7-13: 1 is full speed, 2 low, 3 high, 4 and up SuperSpeed.
	mps0 := u32(8)
	if speed == 3 {
		mps0 = 64
	} else if speed >= 4 {
		mps0 = 512
	}

	// 1. Enable Slot
	ev, ok := cmd(0, TRB_ENABLE_SLOT << 10)
	if !ok {
		return false
	}
	slot_id := (ev.control >> 24) & 0xFF
	if slot_id == 0 || slot_id > g_ctrl.max_slots {
		return false
	}

	dev_ctx := memory.boot_push_pages(1)
	in_ctx  := memory.boot_push_pages(1)
	ep0_pg  := memory.boot_push_pages(1)
	dma_pg  := memory.boot_push_pages(1)

	dcbaa := ([^]u64)(uintptr(g_ctrl.dcbaa_phys))
	dcbaa[slot_id] = dev_ctx

	ep0: Ring
	ring_init(&ep0, ep0_pg)

	// 2. Build Input Context for Address Device (Add Slot + EP0)
	route := route_string & 0x000F_FFFF
	tt_dw2 := u32(0)
	if tt_slot != 0 && (speed == 1 || speed == 2) {
		tt_dw2 = (tt_slot & 0xFF) | ((tt_port & 0xFF) << 8)
	}

	ctx_dw(in_ctx, 0, 1)^ = (1 << 0) | (1 << 1)
	ctx_dw(in_ctx, 1, 0)^ = (u32(1) << 27) | (speed << 20) | route
	ctx_dw(in_ctx, 1, 1)^ = root_port << 16
	ctx_dw(in_ctx, 1, 2)^ = tt_dw2
	ctx_dw(in_ctx, 2, 1)^ = (u32(3) << 1) | (u32(4) << 3) | (mps0 << 16)
	ctx_dw(in_ctx, 2, 2)^ = u32((ep0_pg & 0xFFFF_FFFF) | 1)
	ctx_dw(in_ctx, 2, 3)^ = u32(ep0_pg >> 32)
	ctx_dw(in_ctx, 2, 4)^ = 8

	_, ok = cmd(in_ctx, (TRB_ADDRESS_DEVICE << 10) | (slot_id << 24))
	if !ok {
		return false
	}

	// 3. GET_DESCRIPTOR (Device, first 8 bytes to inspect bDeviceClass + bMaxPacketSize0)
	if !ctrl_transfer(slot_id, &ep0, 0x80, 6, 0x0100, 0, 8, dma_pg) {
		return false
	}
	dev_desc := ([^]u8)(uintptr(dma_pg))
	dev_class := dev_desc[4]
	real_mps0 := u32(dev_desc[7])
	if speed == 4 && real_mps0 == 9 {
		real_mps0 = 512
	}
	if real_mps0 > mps0 && real_mps0 <= 512 {
		mps0 = real_mps0
		zero_page(in_ctx)
		ctx_dw(in_ctx, 0, 1)^ = (1 << 1) // Evaluate EP0 only
		ctx_dw(in_ctx, 2, 1)^ = (u32(3) << 1) | (u32(4) << 3) | (mps0 << 16)
		_, _ = cmd(in_ctx, (TRB_EVALUATE_CTX << 10) | (slot_id << 24))
	}

	// 4. GET_DESCRIPTOR (Configuration, first 9 bytes, then full length)
	if !ctrl_transfer(slot_id, &ep0, 0x80, 6, 0x0200, 0, 9, dma_pg) {
		return false
	}
	cfg := ([^]u8)(uintptr(dma_pg))
	total_len := u16(cfg[2]) | (u16(cfg[3]) << 8)
	if total_len < 9 || total_len > 1024 {
		return false
	}
	if !ctrl_transfer(slot_id, &ep0, 0x80, 6, 0x0200, 0, total_len, dma_pg) {
		return false
	}
	cfg_val := cfg[5]

	// 5. If this is a 1st-level USB Hub (bDeviceClass == 9), enumerate downstream ports
	if dev_class == 0x09 && route_string == 0 {
		if !ctrl_transfer(slot_id, &ep0, 0x00, 9, u16(cfg_val), 0, 0, 0) {
			return false
		}
		// USB 2.0, 11.24.2 (hub requests); USB 3.2, 10.15.2.1 for the 0x2A descriptor
		hub_wval := u16(0x2A00) if speed >= 4 else u16(0x2900)
		if !ctrl_transfer(slot_id, &ep0, 0xA0, 6, hub_wval, 0, 9, dma_pg) {
			if !ctrl_transfer(slot_id, &ep0, 0xA0, 6, 0x2900, 0, 9, dma_pg) {
				return false
			}
		}
		nbr_ports := u32(cfg[2])
		if nbr_ports == 0 {
			return false
		}
		if nbr_ports > 8 {
			nbr_ports = 8
		}
		power_good_ms := u64(cfg[5]) * 2 // USB 2.0, 11.23.2.1 (bPwrOn2PwrGood)

		// Notify xHCI that this slot is a Hub with `nbr_ports` downstream ports
		zero_page(in_ctx)
		ctx_dw(in_ctx, 0, 1)^ = (1 << 0) // Slot Context only
		ctx_dw(in_ctx, 1, 0)^ = (u32(1) << 27) | (1 << 26) | (speed << 20)
		ctx_dw(in_ctx, 1, 1)^ = (root_port << 16) | (nbr_ports << 24)
		_, _ = cmd(in_ctx, (TRB_CONFIGURE_EP << 10) | (slot_id << 24))

		for hp := u32(1); hp <= nbr_ports; hp += 1 {
			_ = ctrl_transfer(slot_id, &ep0, 0x23, 3, 8, u16(hp), 0, 0) // SET_FEATURE PORT_POWER
		}
		interrupt.sleep_ms(power_good_ms + USB_DEBOUNCE_MS)

		for hp := u32(1); hp <= nbr_ports; hp += 1 {
			if !ctrl_transfer(slot_id, &ep0, 0xA3, 0, 0, u16(hp), 4, dma_pg) {
				continue
			}
			pstat := u32(cfg[0]) | (u32(cfg[1]) << 8)
			if (pstat & 1) == 0 { // PORT_CONNECTION == 0
				continue
			}
			// Reset hub downstream port & clear change bits
			_ = ctrl_transfer(slot_id, &ep0, 0x23, 3, 4, u16(hp), 0, 0) // PORT_RESET
			interrupt.sleep_ms(25)
			_ = ctrl_transfer(slot_id, &ep0, 0x23, 1, 20, u16(hp), 0, 0) // C_PORT_RESET
			_ = ctrl_transfer(slot_id, &ep0, 0x23, 1, 16, u16(hp), 0, 0) // C_PORT_CONNECTION
			interrupt.sleep_ms(USB_RECOVERY_MS)

			if !ctrl_transfer(slot_id, &ep0, 0xA3, 0, 0, u16(hp), 4, dma_pg) {
				continue
			}
			pstat = u32(cfg[0]) | (u32(cfg[1]) << 8)
			if (pstat & 2) == 0 { // PORT_ENABLE == 0
				continue
			}

			child_speed := u32(1) // Full-speed default
			if speed >= 4 {
				child_speed = 4
			} else if (pstat & (1 << 9)) != 0 {
				child_speed = 2 // Low-speed
			} else if (pstat & (1 << 10)) != 0 {
				child_speed = 3 // High-speed
			}

			child_tt_slot := slot_id if (speed == 3 && (child_speed == 1 || child_speed == 2)) else u32(0)
			child_tt_port := hp      if child_tt_slot != 0 else u32(0)

			if attach_device(root_port, hp & 0xF, child_speed, child_tt_slot, child_tt_port) {
				return true
			}
		}
		return false
	}

	// 6. Parse Configuration Descriptor for HID Boot Keyboard (class=3, sub=1, proto=1)
	// HID 1.11, 4.2 and 4.3; the descriptors are USB 2.0, 9.6.3 to 9.6.6
	in_kbd_iface := false
	kbd_iface := u8(0)
	kbd_ep_addr := u8(0)
	kbd_mps := u16(8)
	kbd_interval := u8(10)

	pos := u16(0)
	for pos + 2 <= total_len {
		dlen  := u16(cfg[pos])
		dtype := cfg[pos + 1]
		if dlen < 2 || pos + dlen > total_len {
			break
		}
		if dtype == 4 && dlen >= 9 { // Interface Descriptor
			if cfg[pos + 5] == 3 && cfg[pos + 6] == 1 && cfg[pos + 7] == 1 {
				in_kbd_iface = true
				kbd_iface = cfg[pos + 2]
			} else {
				in_kbd_iface = false
			}
		} else if dtype == 5 && dlen >= 7 && in_kbd_iface { // Endpoint Descriptor
			ep_addr := cfg[pos + 2]
			ep_attr := cfg[pos + 3]
			if (ep_addr & 0x80) != 0 && (ep_attr & 0x03) == 3 { // Interrupt IN
				kbd_ep_addr  = ep_addr
				kbd_mps      = u16(cfg[pos + 4]) | (u16(cfg[pos + 5]) << 8)
				kbd_interval = cfg[pos + 6]
				break
			}
		}
		pos += dlen
	}

	if kbd_ep_addr == 0 {
		return false
	}

	// 7. SET_CONFIGURATION, SET_PROTOCOL(0=Boot), SET_IDLE(0)
	// USB 2.0, 9.4.7; HID 1.11, 7.2.6 and 7.2.4
	_ = ctrl_transfer(slot_id, &ep0, 0x00, 9, u16(cfg_val), 0, 0, 0)
	_ = ctrl_transfer(slot_id, &ep0, 0x21, 11, 0, u16(kbd_iface), 0, 0)
	_ = ctrl_transfer(slot_id, &ep0, 0x21, 10, 0, u16(kbd_iface), 0, 0)

	// 8. Configure Interrupt IN Endpoint
	ep_num := u32(kbd_ep_addr & 0x0F)
	dci    := ep_num * 2 + 1
	int_pg := memory.boot_push_pages(1)

	zero_page(in_ctx)

	ctx_dw(in_ctx, 0, 1)^ = (1 << 0) | (u32(1) << dci)
	ctx_dw(in_ctx, 1, 0)^ = (dci << 27) | (speed << 20) | route
	ctx_dw(in_ctx, 1, 1)^ = root_port << 16
	ctx_dw(in_ctx, 1, 2)^ = tt_dw2

	ep_ctx_idx := u64(1 + dci)
	ctx_dw(in_ctx, ep_ctx_idx, 0)^ = interval(speed, kbd_interval) << 16
	ctx_dw(in_ctx, ep_ctx_idx, 1)^ = (u32(3) << 1) | (u32(7) << 3) | (u32(kbd_mps) << 16)
	ctx_dw(in_ctx, ep_ctx_idx, 2)^ = u32((int_pg & 0xFFFF_FFFF) | 1)
	ctx_dw(in_ctx, ep_ctx_idx, 3)^ = u32(int_pg >> 32)
	ctx_dw(in_ctx, ep_ctx_idx, 4)^ = (u32(kbd_mps) << 16) | 8

	_, ok = cmd(in_ctx, (TRB_CONFIGURE_EP << 10) | (slot_id << 24))
	if !ok {
		return false
	}

	g_ctrl.kbd_ready    = true
	g_ctrl.kbd_slot     = slot_id
	g_ctrl.kbd_dci      = dci
	g_ctrl.kbd_mps      = u32(kbd_mps)
	g_ctrl.kbd_ep0_ring = ep0
	ring_init(&g_ctrl.kbd_int_ring, int_pg)
	g_ctrl.kbd_buf_phys = dma_pg

	queue_kbd_transfer()
	return true
}

// xHCI 1.2, 4.3.1 and 5.4.8 (PORTSC)
@(private)
try_port :: proc "contextless" (port: u32) -> bool {
	portsc_addr := g_ctrl.op_base + 0x400 + u64(port - 1) * 0x10
	sc := arch.mmio_read32(portsc_addr)
	if (sc & 1) == 0 {
		return false
	}

	if (sc & 2) == 0 {
		arch.mmio_write32(portsc_addr, (sc & 0x0E00_C3E0) | (1 << 4))
		if !base.mmio_wait32("USB port reset", portsc_addr, (1 << 4) | 2, 2, RESET_MS) {
			return false
		}
		interrupt.sleep_ms(USB_RECOVERY_MS)
	}
	sc = arch.mmio_read32(portsc_addr)
	if (sc & 2) == 0 {
		return false
	}
	arch.mmio_write32(portsc_addr, (sc & 0x0E00_C3E0) | 0x00FE_0000)

	speed := (sc >> 10) & 0x0F
	return attach_device(port, 0, speed, 0, 0)
}

// xHCI 1.2, 4.2 (the order of steps), 5.3 to 5.5 (the registers)
init :: proc "contextless" () {
	g_ctrl.present   = false
	g_ctrl.kbd_ready = false

	dev := pci.find_class(0x0C, 0x03, 0x30)
	if dev == nil {
		return
	}
	pci.enable_mmio_dma(dev)
	bar0 := pci.bar_map(dev, 0)
	if bar0 == 0 {
		return
	}

	caplen := u64(arch.mmio_read8(bar0 + 0x00))
	hcs1   := arch.mmio_read32(bar0 + 0x04)
	hcs2   := arch.mmio_read32(bar0 + 0x08)
	hcc1   := arch.mmio_read32(bar0 + 0x10)
	dboff  := u64(arch.mmio_read32(bar0 + 0x14) & ~u32(3))
	rtsoff := u64(arch.mmio_read32(bar0 + 0x18) & ~u32(0x1F))

	// xHCI 1.2, 5.3.6 (AC64): our buffers may lie above 4 GiB.
	if (hcc1 & 1) == 0 {
		base.log_line("WARN", "USB: the controller cannot reach all memory")
		return
	}

	// Claim ownership from the firmware
	bios_handoff(bar0, hcc1)

	op_base := bar0 + caplen
	rt_base := bar0 + rtsoff
	db_base := bar0 + dboff

	// xHCI 1.2, 4.2: write no operational register while Controller Not Ready (CNR) is set.
	if !base.mmio_wait32("USB controller ready", op_base + 0x04, 1 << 11, 0, RESET_MS) {
		return
	}

	// Stop controller & wait for HCH
	cmd := arch.mmio_read32(op_base + 0x00)
	arch.mmio_write32(op_base + 0x00, cmd & ~u32(1))
	if !base.mmio_wait32("USB controller halt", op_base + 0x04, 1, 1, HALT_MS) {
		return
	}

	// Reset controller (HCRST) & wait for HCRST==0 and CNR==0
	arch.mmio_write32(op_base + 0x00, 1 << 1)
	if !base.mmio_wait32("USB controller reset", op_base + 0x00, 1 << 1, 0, RESET_MS) ||
	   !base.mmio_wait32("USB controller ready", op_base + 0x04, 1 << 11, 0, RESET_MS) {
		return
	}

	max_slots := hcs1 & 0xFF
	if max_slots > 32 { max_slots = 32 }
	max_ports := (hcs1 >> 24) & 0xFF

	if !pci.msix_enable(dev, interrupt.vector_claim("USB")) {
		base.log_line("WARN", "USB: no MSI-X")
		return
	}

	dcbaa_pg := memory.boot_push_pages(1)
	cmd_pg   := memory.boot_push_pages(1)
	evt_pg   := memory.boot_push_pages(1)
	erst_pg  := memory.boot_push_pages(1)

	// xHCI 1.2, 5.4.3: scratchpad buffers are pages of the controller's own size.
	if (arch.mmio_read32(op_base + 0x08) & 1) == 0 {
		base.log_line("WARN", "USB: no support for 4 KiB pages")
		return
	}

	// xHCI 1.2, 4.20: the controller may use every buffer it asked for.
	sp_hi := (hcs2 >> 21) & 0x1F
	sp_lo := (hcs2 >> 27) & 0x1F
	num_sp := (sp_hi << 5) | sp_lo // at most 1023
	if num_sp > 0 {
		sp_arr_pg := memory.boot_push_pages((int(num_sp) * 8 + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE)
		sp_arr := ([^]u64)(uintptr(sp_arr_pg))
		for i := u32(0); i < num_sp; i += 1 {
			sp_arr[i] = memory.boot_push_pages(1)
		}
		dcbaa := ([^]u64)(uintptr(dcbaa_pg))
		dcbaa[0] = sp_arr_pg
	}

	g_ctrl.present       = true
	g_ctrl.bar0          = bar0
	g_ctrl.op_base       = op_base
	g_ctrl.rt_base       = rt_base
	g_ctrl.db_base       = db_base
	g_ctrl.ctx_size      = 64 if (hcc1 & (1 << 2)) != 0 else 32
	g_ctrl.max_slots     = max_slots
	g_ctrl.max_ports     = max_ports
	g_ctrl.dcbaa_phys    = dcbaa_pg
	g_ctrl.evt_ring_phys = evt_pg
	g_ctrl.evt_deq       = 0
	g_ctrl.evt_cycle     = 1

	ring_init(&g_ctrl.cmd_ring, cmd_pg)

	// Program CONFIG, DCBAAP, CRCR
	arch.mmio_write32(op_base + 0x38, max_slots)
	arch.mmio_write64(op_base + 0x30, dcbaa_pg)
	arch.mmio_write64(op_base + 0x18, cmd_pg | 1) // RCS = 1

	// Program Interrupter 0 Event Ring (polling mode)
	erst := (^ERST_Entry)(uintptr(erst_pg))
	erst.ring_base = evt_pg
	erst.ring_size = RING_SIZE
	erst.reserved  = 0

	ir0 := rt_base + 0x20
	arch.mmio_write32(ir0 + 0x08, 1)       // ERSTSZ = 1
	arch.mmio_write64(ir0 + 0x18, evt_pg)  // ERDP
	arch.mmio_write64(ir0 + 0x10, erst_pg) // ERSTBA
	arch.mmio_write32(ir0 + 0x04, 0)       // IMOD: no delay
	arch.mmio_write32(ir0 + 0x00, 3)       // IMAN: on, and clear what is pending

	// Start controller (RS = 1). Interrupts: xHCI 1.2, 4.17 and 5.5.2.1
	arch.mfence()
	arch.mmio_write32(op_base + 0x00, 1 << 2 | 1) // with interrupts
	if !base.mmio_wait32("USB controller start", op_base + 0x04, 1, 0, RESET_MS) {
		return
	}

	// The reset dropped every connection; give them time to come back.
	interrupt.sleep_ms(USB_DEBOUNCE_MS)

	// Scan root hub ports for the first HID Boot Keyboard
	for p := u32(1); p <= max_ports; p += 1 {
		if try_port(p) {
			break
		}
	}
}

@(private)
key_push :: proc "contextless" (ch: u8) {
	next := (g_ctrl.key_head + 1) & 31
	if next != g_ctrl.key_tail {
		g_ctrl.key_q[g_ctrl.key_head] = ch
		g_ctrl.key_head = next
	}
}

// HID 1.11, B.1 (the report); a key held down stays in the list
@(private)
process_kbd_report :: proc "contextless" () {
	rep := ([^]u8)(uintptr(g_ctrl.kbd_buf_phys))
	mods  := rep[0]
	shift := (mods & 0x22) != 0 // Left or Right Shift
	ctrl  := (mods & 0x11) != 0 // Left or Right Ctrl

	for i := 0; i < 6; i += 1 {
		k := rep[2 + i]
		if k == 0 {
			continue
		}
		// Only emit on newly pressed keys (edge-triggered)
		was_down := false
		for j := 0; j < 6; j += 1 {
			if g_ctrl.prev_keys[j] == k {
				was_down = true
				break
			}
		}
		if !was_down {
			if k < 64 {
				ch := g_hid_shift[k] if shift else g_hid_normal[k]
				if ctrl && ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
					key_push(ch & 0x1F)
				} else if ch != 0 {
					key_push(ch)
				}
			} else if k == 0x58 { // keypad Enter
				key_push('\n')
			}
		}
	}

	for i := 0; i < 6; i += 1 {
		g_ctrl.prev_keys[i] = rep[2 + i]
	}
}

poll_char :: proc "contextless" () -> (u8, bool) {
	if g_ctrl.kbd_ready {
		// Drain pending events from Event Ring
		for guard := 0; guard < 16; guard += 1 {
			ev, ok := evt_pop()
			if !ok {
				break
			}
			t := (ev.control >> 10) & 0x3F
			slot := (ev.control >> 24) & 0xFF
			if t == TRB_TRANSFER_EVENT && slot == g_ctrl.kbd_slot {
				process_kbd_report()
				queue_kbd_transfer()
			}
		}
	}

	if g_ctrl.key_head != g_ctrl.key_tail {
		ch := g_ctrl.key_q[g_ctrl.key_tail]
		g_ctrl.key_tail = (g_ctrl.key_tail + 1) & 31
		return ch, true
	}
	return 0, false
}
