/*
The NVMe driver: a queue pair with its own interrupt for each core. Follows NVMe Base 2.4 and
NVM Command Set 1.3. Others call init; the disks then appear in block.
*/
package nvme

import "base:intrinsics"
import "kernel:arch"
import "kernel:block"
import "kernel:interrupt"
import "kernel:log"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"

@(private)
MAX_CTRLS :: 4
@(private)
DEPTH_MOST :: u16(32) // our choice: more wait for a free slot; a page holds 64 commands
@(private)
PAIRS_MOST :: 64 // our choice: more cores than that share
@(private)
VECTORS_RESERVED :: 32 // our choice: left for the drivers that start later
@(private)
TRANSFER_MOST :: u64(1) << 20 // our choice: bytes in one command; its PRP list fits one page
#assert(TRANSFER_MOST / PAGE <= PAGE / 8)

@(private)
COMMAND_MS :: u64(30_000) // our choice: the specification sets no limit
@(private)
SCAN_MS :: u64(2_000) // our choice: how long the start waits for the partitions of one disk

@(private)
Ctrl :: struct {
	device:      ^pci.Device,
	bar0:        u64,
	stride:      u64, // from one doorbell to the next
	ready_ms:    u64, // what it may take to start or stop
	admin:       Queue,
	pairs:       []Pair,
	block_size:  u32,
	ns_blocks:   u64,
	blocks_most: u64, // in one command
	recovery:    thread.Mutex, // held while it is being reset. Covers the next one and lost
	restarting:  bool,
	stopping:    bool, // the machine is about to lose its power
	stop_ms:     u64, // what a normal shutdown may take
	lost:        bool, // it is out of use for good
	resets:      int, // since a command last succeeded
	errors:      u64, // commands that it said have failed
	scan:        ^block.Scan, // for its partitions
	scanned:      thread.Event, // they are known
	// Covered by recovery too. Drivers 8.9
	health:       Health,
	health_page:  u64, // where the controller writes it
	health_us:    u64, // when it was asked last
	health_asked: bool, // and has not answered yet
}

@(private)
g_ctrls: [MAX_CTRLS]Ctrl
@(private)
g_count: int
@(private)
g_scans: int // the controllers whose disk is given to block, or was

// Runs one admin command. Its completions interrupt through message 0, as pair 0 does. During a reset the
// threads of pair 0 still need that event, so then it only looks from time to time.
// One that fails runs again if that may help, as the whole disk would be missing for one passing error. All that we send
// allows it: a queue that was refused is not there, and only the first success sets the number of queues. One without an
// answer never does: it may still be under way. Drivers 8.5; NVMe Base 2.4, 4.2.3 and 5.2.30.1.5
@(private)
admin_run :: proc "contextless" (c: ^Ctrl, cmd: SQE) -> (dw0: u32, ok: bool) {
	began := arch.tsc_us()
	for tries := 1; ; tries += 1 {
		cqe := admin_once(c, cmd) or_return
		status := cqe.status >> 1
		if status == 0 {
			return cqe.dw0, true
		}
		again := is_retryable(cmd.opcode, status, tries, began)
		log.line("WARN", "NVMe: admin command ", log.Hex_Byte(cmd.opcode), " failed: status ", u64(status >> 8 & 7), " ", log.Hex_Byte(status & 0xFF), ", retrying" if again else "")
		if !again {
			return
		}
		thread.sleep_ms(100) // our choice
	}
}

@(private)
admin_once :: proc "contextless" (c: ^Ctrl, cmd: SQE) -> (CQE, bool) {
	cmd := cmd
	queue_push(&c.admin, &cmd)
	end := arch.tsc_us() + COMMAND_MS * 1000
	for {
		is_late := arch.tsc_us() >= end // before the look at the queue, as in log.mmio_wait32
		if cqe, done := queue_pop(&c.admin); done {
			return cqe, true
		}
		if is_late {
			log.line("WARN", "Timeout: NVMe admin command")
			return {}, false
		}
		if c.restarting {
			thread.sleep_ms(1)
		} else {
			thread.wait(&c.pairs[0].irq, end)
		}
	}
}

// Sends one of the device's messages to an event on a core.
@(private)
irq_route :: proc "contextless" (table: pci.Msix, entry: int, s: ^thread.Event, core: u32) -> bool {
	vector := thread.vector_alloc("NVMe", s)
	if vector == 0 {
		return false
	}
	pci.msix_route(table, entry, vector, core)
	return true
}

@(private)
pair_create :: proc "contextless" (c: ^Ctrl, i: int, depth: u16) -> bool {
	p := &c.pairs[i]
	p.lock.rank = .Queue
	p.queue = queue_open(c, u64(i + 1), depth)
	p.slots = memory.boot_push(Slot, int(depth) - 1)
	p.lists = pci.dma_alloc(c.device, len(p.slots))
	p.bounce = pci.dma_alloc(c.device, 1)
	return pair_connect(c, i)
}

// Tells the controller about the queues of a pair, which are empty. NVMe Base 2.4, 5.3.1 and 5.3.2
@(private)
pair_connect :: proc "contextless" (c: ^Ctrl, i: int) -> bool {
	p := &c.pairs[i]
	qid := u32(i + 1)
	size := u32(p.queue.depth - 1) << 16 | qid
	// Interrupts through message i, and the queue is physically contiguous.
	admin_run(c, {opcode = ADMIN_CREATE_CQ, prp1 = u64(uintptr(p.queue.cq)), cdw10 = size, cdw11 = u32(i) << 16 | 1 << 1 | 1}) or_return
	// Its completions go to the queue just made.
	_, ok := admin_run(c, {opcode = ADMIN_CREATE_SQ, prp1 = u64(uintptr(p.queue.sq)), cdw10 = size, cdw11 = qid << 16 | 1})
	return ok
}

// Turns the controller off, and waits until it is. NVMe Base 2.4, 3.1.4 (CC.EN and CSTS.RDY)
@(private)
ctrl_disable :: proc "contextless" (c: ^Ctrl) -> bool {
	cc := arch.mmio_read32(c.bar0 + CC)
	if cc & 1 != 0 {
		arch.mmio_write32(c.bar0 + CC, cc &~ 1)
	}
	// An earlier reset may still be running, so wait even if it was off.
	return ready_wait(c, 0)
}

// NVMe Base 2.4, 3.1.4 (CSTS) and 9.5 (a fatal status)
@(private)
ready_wait :: proc "contextless" (c: ^Ctrl, want: u32) -> bool {
	end := arch.tsc_us() + c.ready_ms * 1000
	for {
		is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
		status := arch.mmio_read32(c.bar0 + CSTS)
		if status == max(u32) || (want == 1 && status & CSTS_FATAL != 0) {
			log.line("WARN", "NVMe: the controller has failed or is gone")
			return false
		}
		if status & 1 == want {
			return true
		}
		if is_late {
			log.line("WARN", "Timeout: NVMe ", "start" if want == 1 else "stop", " after ", c.ready_ms, " ms")
			return false
		}
		thread.sleep_ms(1)
	}
}

// Starts a controller that is off, with its admin queues, which are empty.
@(private)
ctrl_enable :: proc "contextless" (c: ^Ctrl) -> bool {
	arch.mmio_write32(c.bar0 + AQA, u32(DEPTH_MOST - 1) << 16 | u32(DEPTH_MOST - 1))
	arch.mmio_write64(c.bar0 + ASQ, u64(uintptr(c.admin.sq)))
	arch.mmio_write64(c.bar0 + ACQ, u64(uintptr(c.admin.cq)))
	arch.mmio_write32(c.bar0 + CC, 4 << 20 | 6 << 16 | 1) // 16 and 64 bytes an entry, and on
	return ready_wait(c, 1)
}

// Learns how much a command may move, and what namespace 1 is.
@(private)
ctrl_identify :: proc "contextless" (c: ^Ctrl) -> bool {
	page := pci.dma_alloc(c.device, 1)
	data := ([^]u8)(uintptr(page))
	// The largest transfer, as a power of two of the smallest page; 0 is no limit.
	// NVMe Base 2.4, 5.2.14.2.1 (MDTS)
	admin_run(c, {opcode = ADMIN_IDENTIFY, prp1 = page, cdw10 = IDENTIFY_CONTROLLER}) or_return
	transfer := TRANSFER_MOST
	if mdts := data[77]; mdts != 0 && mdts < 32 {
		transfer = min(transfer, PAGE << mdts)
	}
	c.stop_ms = clamp(u64((^u32)(uintptr(page + 88))^) / 1000, STOP_MS_LEAST, STOP_MS_MOST) // RTD3E, in us

	// NVMe NVM Command Set 1.3, 4.1.5.1
	admin_run(c, {opcode = ADMIN_IDENTIFY, nsid = 1, prp1 = page, cdw10 = IDENTIFY_NAMESPACE}) or_return
	c.ns_blocks = (^u64)(uintptr(page))^
	// The upper index bits count only with more than 16 formats.
	format := data[26] & 0x0F
	if data[25] >= 16 {
		format |= ((data[26] >> 5) & 3) << 4
	}
	lbaf := (^u32)(uintptr(page + 128 + u64(format) * 4))^
	metadata := lbaf & 0xFFFF
	lbads := (lbaf >> 16) & 0xFF
	if c.ns_blocks == 0 || metadata != 0 || lbads < 9 || lbads > 12 || c.ns_blocks > max(u64) >> lbads {
		log.line("WARN", "NVMe: namespace 1 is missing or has an unsupported format")
		return false
	}
	c.block_size = u32(1) << lbads
	c.blocks_most = transfer >> lbads
	return true
}

// Asks for a pair of queues for each of ours. Returns how many we may make.
@(private)
pairs_request :: proc "contextless" (c: ^Ctrl) -> int {
	// Both numbers are 0-based. NVMe Base 2.4, 5.2.30.1.5
	want := u32(len(c.pairs) - 1)
	granted, ok := admin_run(c, {opcode = ADMIN_SET_FEATURES, cdw10 = FEATURE_QUEUES, cdw11 = want << 16 | want})
	if !ok {
		log.line("WARN", "NVMe: the controller grants no I/O queues")
		return 0
	}
	return min(len(c.pairs), int(min(granted & 0xFFFF, granted >> 16)) + 1)
}

// Makes the I/O queue pairs, each with its message to its core, and keeps those that worked.
@(private)
pairs_create :: proc "contextless" (c: ^Ctrl, table: pci.Msix, cores: []u32, depth: u16) -> bool {
	made, most := 0, pairs_request(c)
	for made < most {
		if made > 0 && !irq_route(table, made, &c.pairs[made].irq, cores[made]) {
			break
		}
		if !pair_create(c, made, depth) {
			log.line("WARN", "NVMe: cannot make a queue pair")
			break
		}
		made += 1
	}
	c.pairs = c.pairs[:made]
	return made > 0
}

// The cores that a message can reach: those that run, with an APIC ID of 8 bits.
@(private)
cores_reachable :: proc "contextless" (into: []u32) -> (count: int) {
	for i in 0 ..< thread.g_running {
		if interrupt.g_cores[i] <= 0xFF && count < len(into) {
			into[count] = i
			count += 1
		}
	}
	return
}

@(private)
ctrl_add :: proc "contextless" (dev: ^pci.Device) {
	if g_count >= MAX_CTRLS {
		return
	}
	c := &g_ctrls[g_count]
	c^ = {}
	if !ctrl_start(c, dev) {
		if c.bar0 != 0 { // no wait, as it may be one that does not answer
			arch.mmio_write32(c.bar0 + CC, arch.mmio_read32(c.bar0 + CC) &~ 1)
		}
		pci.dma_disable(dev)
		return
	}
	c.scan = &memory.boot_push(block.Scan, 1)[0]
	g_count += 1
	thread.start("disk", ctrl_scan)
	if !thread.wait(&c.scanned, arch.tsc_us() + SCAN_MS * 1000) {
		log.line("WARN", "NVMe: disk ", u64(g_count - 1), " does not respond yet, boot continues without it")
	}
}

// Gives the disk of one controller to block. In a thread of its own, as this reads from it. Drivers 5.8
@(private)
ctrl_scan :: proc "contextless" () -> ! {
	c := &g_ctrls[intrinsics.atomic_add(&g_scans, 1)]
	if _, added := block.register({"nvme", c, c.block_size, c.ns_blocks, block_read, block_write, block_buffer_map}, c.scan); !added {
		log.line("WARN", "NVMe: no room for another disk")
	}
	thread.raise(&c.scanned)
	@(static) never: thread.Event
	for { // a thread of the kernel does not end
		thread.wait(&never)
	}
}

// NVMe Base 2.4, 3.5.1 (the order of steps) and 3.1.4 (the registers)
@(private)
ctrl_start :: proc "contextless" (c: ^Ctrl, dev: ^pci.Device) -> bool {
	pci.device_enable(dev, "nvme")
	bar0 := pci.bar_map(dev, 0)
	if bar0 == 0 {
		return false
	}
	cap := arch.mmio_read64(bar0 + CAP)
	c^ = {
		device   = dev,
		bar0     = bar0,
		stride   = 4 << ((cap >> 32) & 0x0F),
		ready_ms = max((cap >> 24) & 0xFF, 1) * 500, // CAP.TO, its worst case, is in units of 500 ms
	}
	if (cap >> 48) & 0xF != 0 { // CAP.MPSMIN, the smallest page
		log.line("WARN", "NVMe: no support for 4 KiB pages")
		return false
	}
	depth := u16(min((cap & 0xFFFF) + 1, u64(DEPTH_MOST))) // CAP.MQES, the longest I/O queue
	if depth < 2 {
		log.line("WARN", "NVMe: the queues are too short")
		return false
	}
	if !ctrl_disable(c) {
		return false
	}

	cores: [PAIRS_MOST]u32
	reachable := cores_reachable(cores[:])
	table, msix := pci.msix_open(dev)
	want := min(reachable, table.entries, max(interrupt.vectors_free() - VECTORS_RESERVED, 1))
	if !msix || want == 0 {
		log.line("WARN", "NVMe: no MSI-X, or no core that it can interrupt")
		return false
	}
	// The controller chooses how far apart the doorbells are. Two for each queue pair, and for the admin queues
	for want > 0 && !memory.is_mapped(bar0 + DOORBELLS, 2 * u64(want + 1) * c.stride) {
		want -= 1
	}
	if want == 0 {
		log.line("WARN", "NVMe: the doorbells are outside BAR 0")
		return false
	}
	c.pairs = memory.boot_push(Pair, want)
	if !irq_route(table, 0, &c.pairs[0].irq, cores[0]) { // the admin queue's as well
		log.line("WARN", "NVMe: no free interrupt vector")
		return false
	}
	c.admin = queue_open(c, 0, DEPTH_MOST)
	if !ctrl_enable(c) || !ctrl_identify(c) || !pairs_create(c, table, cores[:want], depth) {
		return false
	}
	c.health_page, c.health_us = pci.dma_alloc(dev, 1), arch.tsc_us()
	_, healthy := admin_run(c, health_command(c))
	health_parse(c, healthy)
	log.line("INFO", "NVMe: queue pairs=", u64(len(c.pairs)), " entries=", u64(depth), " transfer bytes=", c.blocks_most * u64(c.block_size))
	return true
}

init :: proc "contextless" () {
	for &d in pci.g_devs {
		if d.class == 0x01 && d.subclass == 0x08 && d.progif == 0x02 {
			ctrl_add(&d)
		}
	}
}
