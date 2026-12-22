/*
The NVMe driver: a queue pair with its own interrupt for each core. Follows NVMe Base 2.4 and
NVM Command Set 1.3. Others call init; the disks then appear in block.
*/
package nvme

import "kernel:arch"
import "kernel:klib"
import "kernel:interrupt"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"
import "kernel:block"

@(private)
MAX_CTRLS :: 4
@(private)
DEPTH_MOST :: u16(32) // our choice: as many as the kernel has threads; a page holds 64 commands
@(private)
PAIRS_MOST :: 64 // our choice: more cores than that share
@(private)
VECTORS_KEPT :: 32 // our choice: left for the drivers that start later
@(private)
TRANSFER_MOST :: u64(1) << 20 // our choice: bytes in one command; its PRP list fits one page
#assert(TRANSFER_MOST / PAGE <= PAGE / 8)

@(private)
COMMAND_MS :: u64(30_000) // our choice: the specification sets no limit

@(private)
Ctrl :: struct {
	device:      ^pci.Device,
	bar0:        u64,
	ready_ms:    u64, // what it may take to start or stop
	admin:       Queue,
	pairs:       []Pair,
	block_size:  u32,
	ns_blocks:   u64,
	blocks_most: u64, // in one command
}

@(private)
g_ctrls: [MAX_CTRLS]Ctrl
@(private)
g_count: int

// Runs one admin command. Its completions interrupt through message 0, as pair 0 does.
@(private)
admin_run :: proc "contextless" (c: ^Ctrl, cmd: SQE) -> (dw0: u32, ok: bool) {
	cmd := cmd
	queue_push(&c.admin, &cmd)
	end := arch.tsc_us() + COMMAND_MS * 1000
	for {
		if cqe, done := queue_pop(&c.admin); done {
			return cqe.dw0, cqe.status >> 1 == 0
		}
		if arch.tsc_us() >= end {
			klib.log_line("WARN", "Timeout: NVMe admin command")
			return
		}
		thread.wait(&c.pairs[0].irq, end)
	}
}

// Sends one of the device's messages to an event on a core.
@(private)
irq_route :: proc "contextless" (table: pci.Msix, entry: int, s: ^thread.Event, core: u32) -> bool {
	vector := thread.vector_claim("NVMe", s)
	if vector == 0 {
		return false
	}
	pci.msix_route(table, entry, vector, core)
	return true
}

// NVMe Base 2.4, 5.3.1 and 5.3.2
@(private)
pair_create :: proc "contextless" (c: ^Ctrl, i: int, bar0, stride: u64, depth: u16) -> bool {
	p := &c.pairs[i]
	qid := u32(i + 1)
	p.lock.rank = .Queue
	p.queue = queue_open(c.device, bar0, stride, u64(qid), depth)
	p.slots = memory.boot_push(Slot, int(depth) - 1)
	p.lists = pci.dma_push(c.device, len(p.slots))
	p.bounce = pci.dma_push(c.device, 1)

	size := u32(depth - 1) << 16 | qid
	// Interrupts through message i, and the queue is physically contiguous.
	admin_run(c, {opcode = ADMIN_CREATE_CQ, prp1 = u64(uintptr(p.queue.cq)), cdw10 = size, cdw11 = u32(i) << 16 | 1 << 1 | 1}) or_return
	// Its completions go to the queue just made.
	admin_run(c, {opcode = ADMIN_CREATE_SQ, prp1 = u64(uintptr(p.queue.sq)), cdw10 = size, cdw11 = qid << 16 | 1}) or_return
	return true
}

// NVMe Base 2.4, 3.5.1 (the order of steps) and 3.1.4 (the registers)
@(private)
init_ctrl :: proc "contextless" (dev: ^pci.Device) {
	if g_count >= MAX_CTRLS {
		return
	}
	pci.enable_mmio_dma(dev)
	bar0 := pci.bar_map(dev, 0)
	if bar0 == 0 {
		return
	}

	cap := arch.mmio_read64(bar0 + 0x00)
	stride := u64(4) << ((cap >> 32) & 0x0F)
	// NVMe Base 2.4, 3.1.4 (CAP.TO): the controller states its worst-case time, in 500 ms units.
	ready_ms := max((cap >> 24) & 0xFF, 1) * 500

	// NVMe Base 2.4, 3.1.4 (CAP.MPSMIN, CAP.MQES): the smallest page and the longest I/O queue.
	if ((cap >> 48) & 0xF) != 0 {
		klib.log_line("WARN", "NVMe: no support for 4 KiB pages")
		return
	}
	depth := u16(min((cap & 0xFFFF) + 1, u64(DEPTH_MOST)))
	if depth < 2 {
		klib.log_line("WARN", "NVMe: its queues are too short")
		return
	}

	// 1. Disable the controller. An earlier reset may still be running, so wait even if it is off.
	cc := arch.mmio_read32(bar0 + 0x14)
	if (cc & 1) != 0 {
		arch.mmio_write32(bar0 + 0x14, cc & ~u32(1))
	}
	if !klib.mmio_wait32("NVMe disable", bar0 + 0x1C, 1, 0, ready_ms) {
		return
	}

	// The cores a message can reach: those that run, with an APIC ID of 8 bits.
	targets: [PAIRS_MOST]u32
	reachable := 0
	for i in 0 ..< thread.g_running {
		if interrupt.g_cores[i] <= 0xFF && reachable < len(targets) {
			targets[reachable] = i
			reachable += 1
		}
	}
	table, msix := pci.msix_open(dev)
	want := min(reachable, table.entries, max(interrupt.vectors_free() - VECTORS_KEPT, 1))
	if !msix || want == 0 {
		klib.log_line("WARN", "NVMe: no MSI-X, or no core it can interrupt")
		return
	}

	c := &g_ctrls[g_count]
	c^ = {device = dev, bar0 = bar0, ready_ms = ready_ms, pairs = memory.boot_push(Pair, want)}
	if !irq_route(table, 0, &c.pairs[0].irq, targets[0]) {
		klib.log_line("WARN", "NVMe: no interrupt vector left")
		return
	}

	// 2. Configure the admin queues
	c.admin = queue_open(dev, bar0, stride, 0, DEPTH_MOST)
	aqa := u32(DEPTH_MOST - 1) << 16 | u32(DEPTH_MOST - 1)
	arch.mmio_write32(bar0 + 0x24, aqa)
	arch.mmio_write64(bar0 + 0x28, u64(uintptr(c.admin.sq)))
	arch.mmio_write64(bar0 + 0x30, u64(uintptr(c.admin.cq)))

	// 3. Enable controller: IOCQES=4 (16B), IOSQES=6 (64B), EN=1
	arch.mmio_write32(bar0 + 0x14, (u32(4) << 20) | (u32(6) << 16) | 1)
	if !klib.mmio_wait32("NVMe enable", bar0 + 0x1C, 1, 1, ready_ms) {
		return
	}

	// 4. NVMe Base 2.4, 5.2.14.2.1 (MDTS): the largest transfer, as a power of two of the
	// smallest page; 0 is no limit.
	dma := pci.dma_push(dev, 1)
	data := ([^]u8)(uintptr(dma))
	if _, ok := admin_run(c, {opcode = ADMIN_IDENTIFY, prp1 = dma, cdw10 = IDENTIFY_CONTROLLER}); !ok {
		return
	}
	mdts := data[77]
	transfer := TRANSFER_MOST
	if mdts != 0 && mdts < 32 {
		transfer = min(transfer, PAGE << mdts)
	}

	// 5. NVMe NVM Command Set 1.3, 4.1.5.1: namespace 1
	if _, ok := admin_run(c, {opcode = ADMIN_IDENTIFY, nsid = 1, prp1 = dma, cdw10 = IDENTIFY_NAMESPACE}); !ok {
		return
	}
	nsze := (^u64)(uintptr(dma))^
	// The upper index bits count only with more than 16 formats.
	format := data[26] & 0x0F
	if data[25] >= 16 {
		format |= ((data[26] >> 5) & 3) << 4
	}
	lbaf := (^u32)(uintptr(dma + 128 + u64(format) * 4))^
	metadata := lbaf & 0xFFFF
	lbads := (lbaf >> 16) & 0xFF
	if nsze == 0 || metadata != 0 || lbads < 9 || lbads > 12 || nsze > max(u64) >> lbads {
		klib.log_line("WARN", "NVMe: namespace 1 is missing or has an unsupported format")
		return
	}
	c.block_size = u32(1) << lbads
	c.ns_blocks = nsze
	c.blocks_most = transfer >> lbads

	// 6. NVMe Base 2.4, 5.2.30.1.5: ask for queues. Both numbers are 0-based.
	asked := u32(want - 1)
	granted, ok := admin_run(c, {opcode = ADMIN_SET_FEATURES, cdw10 = FEATURE_QUEUES, cdw11 = asked << 16 | asked})
	if !ok {
		klib.log_line("WARN", "NVMe: it grants no queues")
		return
	}
	want = min(want, int(min(granted & 0xFFFF, granted >> 16)) + 1)

	// 7. Make the I/O queue pairs, each with its message to its core.
	made := 0
	for made < want {
		if made > 0 && !irq_route(table, made, &c.pairs[made].irq, targets[made]) {
			break
		}
		if !pair_create(c, made, bar0, stride, depth) {
			klib.log_line("WARN", "NVMe: cannot make a queue pair")
			break
		}
		made += 1
	}
	if made == 0 {
		return
	}
	c.pairs = c.pairs[:made]

	klib.log_prefix("INFO")
	klib.log_puts("NVMe: queue pairs=")
	klib.log_put_u64(u64(made))
	klib.log_puts(" entries=")
	klib.log_put_u64(u64(depth))
	klib.log_puts(" bytes a command=")
	klib.log_put_u64(transfer)
	klib.log_putc('\n')

	g_count += 1
	if _, added := block.register({"nvme", c, c.block_size, nsze, block_read, block_write, block_buffer_allow}); !added {
		klib.log_line("WARN", "NVMe: no room for another disk")
	}
}

init :: proc "contextless" () {
	g_count = 0
	for i := 0; i < pci.g_count; i += 1 {
		d := &pci.g_devs[i]
		if d.class == 0x01 && d.subclass == 0x08 && d.progif == 0x02 {
			init_ctrl(d)
		}
	}
}
