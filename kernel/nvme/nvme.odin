/*
The NVMe driver: one queue per controller. Follows NVMe Base 2.4 and
NVM Command Set 1.3. Others call init; the disks then appear in block.
*/
package nvme

import "../arch"
import "../base"
import "../memory"
import "../pci"
import "../thread"
import "../block"

@(private)
MAX_CTRLS :: 4
@(private)
Q_DEPTH   :: u16(64) // one 4 KiB page of 64-byte commands

@(private)
COMMAND_MS :: u64(30_000) // our choice: the specification sets no limit

@(private)
Queue :: struct {
	sq_phys: u64,
	cq_phys: u64,
	sq_tail: u16,
	cq_head: u16,
	phase:   u16,
	qid:     u16,
	depth:   u16,
}

@(private)
Ctrl :: struct {
	bar0:       u64,
	stride:     u64,
	admin_q:    Queue,
	io_q:       Queue,
	dma_phys:   u64, // 4 KiB DMA bounce buffer
	next_cid:   u16,
	block_size: u32,
	ns_blocks:  u64,
	signal:     thread.Signal, // some command is done
	mutex:      thread.Mutex, // one command at a time, with its buffer
}

@(private)
g_ctrls: [MAX_CTRLS]Ctrl
@(private)
g_count: int

// NVMe PCIe Transport 1.4, 3.1.2 (doorbells); NVMe Base 2.4, 4.2.4 (phase tag)
@(private)
submit_and_wait :: proc "contextless" (c: ^Ctrl, q: ^Queue, cmd: ^SQE) -> bool {
	c.next_cid += 1
	cmd.cid = c.next_cid

	sq := ([^]SQE)(uintptr(q.sq_phys))
	sq[q.sq_tail] = cmd^
	q.sq_tail = (q.sq_tail + 1) % q.depth

	arch.mfence()
	sq_db := c.bar0 + 0x1000 + u64(2 * q.qid) * c.stride
	arch.mmio_write32(sq_db, u32(q.sq_tail))

	cq := ([^]CQE)(uintptr(q.cq_phys))
	end := arch.tsc_us() + COMMAND_MS * 1000
	for {
		arch.mfence()
		cqe := cq[q.cq_head]
		if (cqe.status & 1) == q.phase {
			ok := ((cqe.status >> 1) == 0)
			q.cq_head += 1
			if q.cq_head == q.depth {
				q.cq_head = 0
				q.phase ~= 1
			}
			cq_db := c.bar0 + 0x1000 + u64(2 * q.qid + 1) * c.stride
			arch.mmio_write32(cq_db, u32(q.cq_head))
			return ok
		}
		if arch.tsc_us() >= end {
			base.log_line("WARN", "Timeout: NVMe command")
			return false
		}
		thread.wait(&c.signal, end)
	}
}

// NVMe NVM Command Set 1.3, 3.3.4
@(private)
block_read :: proc "contextless" (dev: ^block.Device, lba: u64, count: u32, buf: rawptr) -> bool {
	c := (^Ctrl)(dev.driver_data)
	thread.mutex_lock(&c.mutex)
	defer thread.mutex_unlock(&c.mutex)
	bs := c.block_size
	if bs == 0 || bs > 4096 {
		return false
	}
	max_per_page := 4096 / bs
	raw := ([^]u8)(buf)
	rem := count
	cur_lba := lba
	off := u32(0)

	for rem > 0 {
		chunk := rem if rem <= max_per_page else max_per_page
		bytes := chunk * bs
		dma := ([^]u8)(uintptr(c.dma_phys))

		cmd := SQE{
			opcode = IO_READ,
			nsid   = 1,
			prp1   = c.dma_phys,
			cdw10  = u32(cur_lba & 0xFFFF_FFFF),
			cdw11  = u32(cur_lba >> 32),
			cdw12  = chunk - 1, // 0-based NLB
		}
		if !submit_and_wait(c, &c.io_q, &cmd) {
			return false
		}

		for i := u32(0); i < bytes; i += 1 {
			raw[off + i] = dma[i]
		}

		off += bytes
		cur_lba += u64(chunk)
		rem -= chunk
	}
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
	dstrd := (cap >> 32) & 0x0F
	stride := u64(4) << dstrd
	// NVMe Base 2.4, 3.1.4 (CAP.TO): the controller states its worst-case time, in 500 ms units.
	ready_ms := max((cap >> 24) & 0xFF, 1) * 500

	// NVMe Base 2.4, 3.1.4 (CAP.MPSMIN, CAP.MQES): the smallest page and the longest I/O queue.
	if ((cap >> 48) & 0xF) != 0 {
		base.log_line("WARN", "NVMe: no support for 4 KiB pages")
		return
	}
	io_depth := u16(min((cap & 0xFFFF) + 1, u64(Q_DEPTH)))

	// 1. Disable the controller. An earlier reset may still be running, so wait even if it is off.
	cc := arch.mmio_read32(bar0 + 0x14)
	if (cc & 1) != 0 {
		arch.mmio_write32(bar0 + 0x14, cc & ~u32(1))
	}
	if !base.mmio_wait32("NVMe disable", bar0 + 0x1C, 1, 0, ready_ms) {
		return
	}

	if !pci.msix_enable(dev, thread.vector_claim("NVMe", &g_ctrls[g_count].signal)) {
		base.log_line("WARN", "NVMe: no MSI-X")
		return
	}

	asq := memory.boot_push_pages(1)
	acq := memory.boot_push_pages(1)
	isq := memory.boot_push_pages(1)
	icq := memory.boot_push_pages(1)
	dma := memory.boot_push_pages(1)

	// 2. Configure Admin Queues (64 entries each)
	aqa := (u32(Q_DEPTH - 1) << 16) | u32(Q_DEPTH - 1)
	arch.mmio_write32(bar0 + 0x24, aqa)
	arch.mmio_write64(bar0 + 0x28, asq)
	arch.mmio_write64(bar0 + 0x30, acq)

	// 3. Enable controller: IOCQES=4 (16B), IOSQES=6 (64B), EN=1
	arch.mmio_write32(bar0 + 0x14, (u32(4) << 20) | (u32(6) << 16) | 1)
	if !base.mmio_wait32("NVMe enable", bar0 + 0x1C, 1, 1, ready_ms) {
		return
	}

	idx := g_count
	g_ctrls[idx] = Ctrl{
		bar0     = bar0,
		stride   = stride,
		admin_q  = Queue{sq_phys = asq, cq_phys = acq, phase = 1, qid = 0, depth = Q_DEPTH},
		io_q     = Queue{sq_phys = isq, cq_phys = icq, phase = 1, qid = 1, depth = io_depth},
		dma_phys = dma,
	}
	c := &g_ctrls[idx]

	// 4. Identify Namespace 1 (CNS = 0)
	// NVMe Base 2.4, 5.2.14; NVMe NVM Command Set 1.3, 4.1.5.1
	id_cmd := SQE{
		opcode = ADMIN_IDENTIFY,
		nsid   = 1,
		prp1   = dma,
		cdw10  = 0,
	}
	if !submit_and_wait(c, &c.admin_q, &id_cmd) {
		return
	}
	ns_ptr := ([^]u8)(uintptr(dma))
	nsze := (^u64)(uintptr(dma))^
	// NVMe NVM Command Set 1.3, 4.1.5.1: the upper index bits count only with more than 16 formats.
	format := ns_ptr[26] & 0x0F
	if ns_ptr[25] >= 16 {
		format |= ((ns_ptr[26] >> 5) & 3) << 4
	}
	lbaf := (^u32)(uintptr(dma + 128 + u64(format) * 4))^
	metadata := lbaf & 0xFFFF
	lbads := (lbaf >> 16) & 0xFF
	if nsze == 0 || metadata != 0 || lbads < 9 || lbads > 12 {
		base.log_line("WARN", "NVMe: namespace 1 is missing or has an unsupported format")
		return
	}
	block_size := u32(1) << lbads
	c.block_size = block_size
	c.ns_blocks  = nsze

	// 5. Create I/O Completion Queue (QID = 1, PC = 1)
	// NVMe Base 2.4, 5.3.1
	cq_cmd := SQE{
		opcode = ADMIN_CREATE_CQ,
		prp1   = icq,
		cdw10  = (u32(io_depth - 1) << 16) | 1,
		cdw11  = 1 << 1 | 1, // interrupts through message 0; physically contiguous
	}
	if !submit_and_wait(c, &c.admin_q, &cq_cmd) {
		return
	}

	// 6. Create I/O Submission Queue (QID = 1, CQID = 1, PC = 1)
	// NVMe Base 2.4, 5.3.2
	sq_cmd := SQE{
		opcode = ADMIN_CREATE_SQ,
		prp1   = isq,
		cdw10  = (u32(io_depth - 1) << 16) | 1,
		cdw11  = (1 << 16) | 1,
	}
	if !submit_and_wait(c, &c.admin_q, &sq_cmd) {
		return
	}

	g_count += 1
	block.register("nvme", rawptr(c), block_size, nsze, block_read)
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
