/*
The queues and the commands that go through them. A pair belongs to the threads that hold its lock, and
the admin queue to the boot thread, and later to whoever resets the controller. recovery.odin does that.
*/
package nvme

import "base:intrinsics"
import "kernel:arch"
import "kernel:block"
import "kernel:log"
import "kernel:pci"
import "kernel:thread"

// A submission queue and its completion queue.
@(private)
Queue :: struct {
	sq:          [^]SQE,
	cq:          [^]CQE,
	sq_doorbell: u64,
	cq_doorbell: u64,
	sq_tail:     u16,
	cq_head:     u16,
	depth:       u16,
	phase:       u16,
}

@(private)
Slot_State :: enum u8 {
	Free,
	Pending, // the controller has the command
	Done,
}

// One command in flight. Its index is the command identifier.
@(private)
Slot :: struct {
	done:  thread.Event,
	state: Slot_State,
	status: u16, // what the controller says of it; 0: all went well
	ended: bool, // by a reset, and not by the controller
}

// An I/O queue pair with its interrupt. The lock covers queue, slots, leader, dead and closed.
@(private)
Pair :: struct #align (64) {
	lock:         arch.Lock,
	queue:        Queue,
	slots:        []Slot, // one less than the queue is deep, so it never fills. NVMe Base 2.4, 3.3.1.5
	leader:       int, // the slot plus 1 whose thread waits for the interrupt, or 0
	dead:         bool, // the controller is being reset, or is lost: the queue is not touched
	closed:       bool, // no command begins any more, and those that did still end
	irq:          thread.Event,
	queued:       int, // threads that found no slot free, and have not got one yet
	gate:         thread.Mutex, // lets the first of them wait for freed
	freed:        thread.Event,
	lists:        u64, // a page of PRP list for each slot
	bounce:       u64, // one page, for buffers the controller cannot reach
	bounce_mutex: thread.Mutex,
}

// NVMe PCIe Transport 1.4, 3.1.2 (the doorbells)
@(private)
queue_open :: proc "contextless" (c: ^Ctrl, qid: u64, depth: u16) -> Queue {
	return { // a new page is all zeroes
		sq          = ([^]SQE)(uintptr(pci.dma_alloc(c.device, 1))),
		cq          = ([^]CQE)(uintptr(pci.dma_alloc(c.device, 1))),
		sq_doorbell = c.bar0 + DOORBELLS + 2 * qid * c.stride,
		cq_doorbell = c.bar0 + DOORBELLS + (2 * qid + 1) * c.stride,
		depth       = depth,
		phase       = 1,
	}
}

// Makes it empty again, for a controller that is off.
@(private)
queue_reset :: proc "contextless" (q: ^Queue) {
	intrinsics.mem_zero(q.cq, int(q.depth) * size_of(CQE))
	q.sq_tail, q.cq_head, q.phase = 0, 0, 1
}

@(private)
queue_push :: proc "contextless" (q: ^Queue, cmd: ^SQE) {
	q.sq[q.sq_tail] = cmd^
	q.sq_tail = (q.sq_tail + 1) % q.depth
	arch.mfence()
	arch.mmio_write32(q.sq_doorbell, u32(q.sq_tail))
}

// Takes the next completion, if there is a new one.
@(private)
queue_pop :: proc "contextless" (q: ^Queue) -> (cqe: CQE, ok: bool) {
	cqe = queue_take(q) or_return
	arch.mmio_write32(q.cq_doorbell, u32(q.cq_head))
	return cqe, true
}

// The same without telling the controller. NVMe Base 2.4, 4.2.4 (the phase tag)
@(private)
queue_take :: proc "contextless" (q: ^Queue) -> (cqe: CQE, ok: bool) {
	entry := &q.cq[q.cq_head]
	// The tag is written last, so the rest is read after it.
	if intrinsics.atomic_load_explicit((^u16)(uintptr(entry) + offset_of(CQE, status)), .Acquire) & 1 != q.phase {
		return
	}
	cqe = entry^
	q.cq_head += 1
	if q.cq_head == q.depth {
		q.cq_head = 0
		q.phase ~= 1
	}
	return cqe, true
}

// Points the command at a buffer that is one piece of memory. NVMe Base 2.4, 4.3.1
@(private)
prp_set :: proc "contextless" (cmd: ^SQE, list: [^]u64, address, bytes: u64) {
	page := address &~ (PAGE - 1)
	pages := (address - page + bytes + PAGE - 1) / PAGE
	cmd.prp1 = address
	if pages == 2 {
		cmd.prp2 = page + PAGE
	} else if pages > 2 {
		for i in 1 ..< pages {
			list[i - 1] = page + i * PAGE
		}
		cmd.prp2 = u64(uintptr(list))
	}
}

// Submits one command in a free slot, if there is one. Needs the lock.
// NVMe NVM Command Set 1.3, 3.3.4 and 3.3.6; NVMe Base 2.4, 7.2 (Flush)
@(private)
slot_submit :: proc "contextless" (p: ^Pair, opcode: u8, lba, blocks, address, bytes: u64) -> (id: int, ok: bool) {
	for &slot, i in p.slots {
		if slot.state != .Free {
			continue
		}
		slot.state, slot.ended = .Pending, false
		cmd := SQE{
			opcode = opcode,
			cid    = u16(i),
			nsid   = 1,
		}
		if opcode != IO_FLUSH {
			cmd.cdw10 = u32(lba)
			cmd.cdw11 = u32(lba >> 32)
			cmd.cdw12 = u32(blocks - 1) // 0-based
			prp_set(&cmd, ([^]u64)(uintptr(p.lists + u64(i) * PAGE)), address, bytes)
		}
		queue_push(&p.queue, &cmd)
		return i, true
	}
	return
}

// Submits one command, waiting for a slot if all are taken. Fails only if the pair is dead or closed, and has not begun then.
@(private)
pair_submit :: proc "contextless" (p: ^Pair, opcode: u8, lba, blocks, address, bytes: u64) -> (id: int, ok: bool) {
	interrupts := arch.lock(&p.lock)
	dead := p.dead || p.closed
	if !dead && p.queued == 0 { // those who wait go first
		id, ok = slot_submit(p, opcode, lba, blocks, address, bytes)
	}
	if !dead && !ok {
		p.queued += 1
	}
	arch.unlock(&p.lock, interrupts)
	if dead || ok {
		return
	}

	// Only one thread waits for freed, so a slot freed before it waits is not missed.
	thread.mutex_lock(&p.gate)
	defer thread.mutex_unlock(&p.gate)
	for {
		interrupts = arch.lock(&p.lock)
		dead = p.dead || p.closed
		if !dead {
			id, ok = slot_submit(p, opcode, lba, blocks, address, bytes)
		}
		if dead || ok {
			p.queued -= 1
		}
		arch.unlock(&p.lock, interrupts)
		if dead || ok {
			return
		}
		thread.wait(&p.freed)
	}
}

// Hands out every new completion, waking their threads but not the caller's. Needs the lock.
@(private)
pair_reap :: proc "contextless" (p: ^Pair, own: int) {
	for _ in 0 ..< p.queue.depth {
		if p.dead {
			return
		}
		cqe := queue_pop(&p.queue) or_break
		id := int(cqe.cid)
		if id >= len(p.slots) || p.slots[id].state != .Pending {
			continue // not a command of ours
		}
		slot := &p.slots[id]
		slot.state, slot.status = .Done, cqe.status >> 1
		if id == own {
			continue
		}
		thread.raise(&slot.done)
		if p.leader == id + 1 {
			thread.raise(&p.irq) // the leader waits there
		}
	}
}

/*
Waits for the command in a slot. Of the threads that wait on a pair, one leads and waits for the
interrupt; the others wait for their slot's event, which whoever reaps raises. A thread that
leaves no leader behind wakes one that still waits, so the interrupt always finds a thread, and
every completion is handed out. `ended` if a reset came first, and then the buffer is ours again
as well. Drivers 8.2
*/
@(private)
pair_wait :: proc "contextless" (c: ^Ctrl, p: ^Pair, id: int) -> (status: u16, ended: bool) {
	slot := &p.slots[id]
	end := arch.tsc_us() + COMMAND_MS * 1000
	for {
		interrupts := arch.lock(&p.lock)
		pair_reap(p, id)
		if slot.state == .Pending && arch.tsc_us() >= end {
			arch.unlock(&p.lock, interrupts)
			ctrl_recover(c, p, id)
			continue
		}
		if slot.state == .Done {
			status, ended = slot.status, slot.ended
			slot.state = .Free
			if p.queued > 0 {
				thread.raise(&p.freed)
			}
			if p.leader == id + 1 {
				p.leader = 0
			}
			if p.leader == 0 {
				for &other, i in p.slots {
					if other.state == .Pending && i != id {
						thread.raise(&other.done)
						break
					}
				}
			}
			arch.unlock(&p.lock, interrupts)
			return
		}
		if p.leader == 0 {
			p.leader = id + 1
		}
		lead := p.leader == id + 1
		arch.unlock(&p.lock, interrupts)
		thread.wait(&p.irq if lead else &slot.done, end)
	}
}

@(private)
TRIES_MOST :: 3 // our choice
@(private)
AGAIN_MS :: u64(1_000) // our choice: after so long no other try begins, as a disk that takes this long has tried for itself

// Whether a command that failed may succeed when it runs again. Reading does no harm, and nobody else writes to the same
// blocks while the caller waits, so the same data may go there twice. A flush runs only once: the disk may have dropped
// what it could not write, and then a second one succeeds without it.
// NVMe Base 2.4, 4.2.3 (DNR). We do not enable retry delays (5.2.30.1.15), so CRD says nothing.
@(private)
is_worth_again :: proc "contextless" (opcode: u8, status: u16, tries: int, began: u64) -> bool {
	#assert(IO_FLUSH == 0) // no admin command that we send, which also ask here
	return opcode != IO_FLUSH && status & STATUS_NO_RETRY == 0 && tries < TRIES_MOST && arch.tsc_us() < began + AGAIN_MS * 1000
}

// Says what the disk answered to a command that failed. The first 8 times, and then only when there are twice as many, so
// that a disk that dies does not push everything else out of the log.
@(private)
error_log :: proc "contextless" (c: ^Ctrl, opcode: u8, lba, blocks: u64, status: u16, end: string) {
	number := intrinsics.atomic_add(&c.errors, 1) + 1
	if number > 8 && number & (number - 1) != 0 {
		return
	}
	disk := (uintptr(c) - uintptr(&g_ctrls)) / size_of(Ctrl)
	type, code := u64(status >> 8 & 7), log.Hex_Byte(status & 0xFF) // SCT and SC. NVMe Base 2.4, 4.2.3
	if opcode == IO_FLUSH {
		log.line("WARN", "NVMe disk ", u64(disk), ": error ", number, ", flush: status ", type, " ", code)
		return
	}
	what := ", write from block " if opcode == IO_WRITE else ", read from block "
	log.line("WARN", "NVMe disk ", u64(disk), ": error ", number, what, lba, " to ", lba + blocks - 1, ": status ", type, " ", code, end)
}

// Runs one command, again if that may help. One that a reset has ended runs once more, on the new queues. Drivers 8.5
@(private)
pair_run :: proc "contextless" (c: ^Ctrl, p: ^Pair, opcode: u8, lba, blocks, address, bytes: u64) -> bool {
	began := arch.tsc_us()
	tries, failed := 0, u16(0)
	for runs := 0; runs < 2; {
		if id, begun := pair_submit(p, opcode, lba, blocks, address, bytes); begun {
			status, ended := pair_wait(c, p, id)
			if !ended {
				if status == 0 {
					if tries > 0 {
						error_log(c, opcode, lba, blocks, failed, "; it went well after that")
					}
					if intrinsics.atomic_load(&c.resets) != 0 && intrinsics.atomic_exchange(&c.resets, 0) != 0 {
						log.line("INFO", "NVMe: the controller works again")
					}
					return true
				}
				failed = status
				tries += 1
				if !is_worth_again(opcode, status, tries, began) {
					error_log(c, opcode, lba, blocks, failed, "")
					return false
				}
				if tries > 1 {
					thread.sleep_ms(100) // our choice
				}
				continue
			}
			runs += 1
		}
		if !ctrl_is_back(c) {
			return false
		}
	}
	return false
}

@(private)
block_read :: proc "contextless" (dev: ^block.Device, lba: u64, count: u32, buf: rawptr) -> bool {
	return transfer(dev, IO_READ, lba, count, buf)
}

// No blocks at all mean: make what was written permanent.
@(private)
block_write :: proc "contextless" (dev: ^block.Device, lba: u64, count: u32, buf: rawptr) -> bool {
	c := (^Ctrl)(dev.driver_data)
	if count == 0 {
		return pair_run(c, &c.pairs[int(arch.core().index) % len(c.pairs)], IO_FLUSH, 0, 0, 0, 0)
	}
	return transfer(dev, IO_WRITE, lba, count, buf)
}

// Drivers 8.3
@(private)
transfer :: proc "contextless" (dev: ^block.Device, opcode: u8, lba: u64, count: u32, buf: rawptr) -> bool {
	c := (^Ctrl)(dev.driver_data)
	if lba >= c.ns_blocks || u64(count) > c.ns_blocks - lba {
		return false
	}
	bs := u64(c.block_size)
	// NVMe Base 2.4, 4.3.1: an offset is a multiple of 4
	direct := uintptr(buf) & 3 == 0 && pci.dma_is_mapped(c.device, u64(uintptr(buf)), u64(count) * bs)
	most := c.blocks_most if direct else PAGE / bs
	for done := u64(0); done < u64(count); {
		blocks := min(u64(count) - done, most)
		bytes := blocks * bs
		// The pair of this core. The thread may move at any moment, which only means that the
		// interrupt goes to another core. Drivers 8.1
		p := &c.pairs[int(arch.core().index) % len(c.pairs)]
		rest := ([^]u8)(buf)[done * bs:]
		if direct {
			pair_run(c, p, opcode, lba + done, blocks, u64(uintptr(rest)), bytes) or_return
		} else {
			thread.mutex_lock(&p.bounce_mutex)
			defer thread.mutex_unlock(&p.bounce_mutex)
			bounce := ([^]u8)(uintptr(p.bounce))[:bytes]
			if opcode == IO_WRITE {
				arch.bytes_copy(bounce, rest[:bytes])
			}
			pair_run(c, p, opcode, lba + done, blocks, p.bounce, bytes) or_return
			if opcode == IO_READ {
				arch.bytes_copy(rest[:bytes], bounce)
			}
		}
		done += blocks
	}
	return true
}

@(private)
block_buffer_allow :: proc "contextless" (dev: ^block.Device, start, bytes: u64) {
	pci.dma_map((^Ctrl)(dev.driver_data).device, start, bytes)
}
