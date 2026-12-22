/*
The queues and the reads that go through them. A pair belongs to the threads that hold its lock;
only the boot thread uses the admin queue.
*/
package nvme

import "base:intrinsics"
import "../arch"
import "../base"
import "../memory"
import "../thread"
import "../block"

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
	done:  thread.Signal,
	state: Slot_State,
	ok:    bool,
}

// An I/O queue pair with its interrupt. The lock covers queue, slots, leader and dead.
@(private)
Pair :: struct #align (64) {
	lock:         base.Lock,
	queue:        Queue,
	slots:        []Slot, // one less than the queue is deep, so it never fills. NVMe Base 2.4, 3.3.1.5
	leader:       int, // the slot plus 1 whose thread waits for the interrupt, or 0
	dead:         bool, // a command timed out; nothing is submitted any more
	irq:          thread.Signal,
	queued:       int, // threads that found no slot free, and have not got one yet
	gate:         thread.Mutex, // lets the first of them wait for freed
	freed:        thread.Signal,
	lists:        u64, // a page of PRP list for each slot
	bounce:       u64, // one page, for buffers the controller cannot reach
	bounce_mutex: thread.Mutex,
}

// NVMe PCIe Transport 1.4, 3.1.2 (the doorbells)
@(private)
queue_open :: proc "contextless" (bar0, stride, qid: u64, depth: u16) -> Queue {
	return {
		sq          = ([^]SQE)(uintptr(memory.boot_push_pages(1))),
		cq          = ([^]CQE)(uintptr(memory.boot_push_pages(1))),
		sq_doorbell = bar0 + 0x1000 + 2 * qid * stride,
		cq_doorbell = bar0 + 0x1000 + (2 * qid + 1) * stride,
		depth       = depth,
		phase       = 1,
	}
}

@(private)
queue_push :: proc "contextless" (q: ^Queue, cmd: ^SQE) {
	q.sq[q.sq_tail] = cmd^
	q.sq_tail = (q.sq_tail + 1) % q.depth
	arch.mfence()
	arch.mmio_write32(q.sq_doorbell, u32(q.sq_tail))
}

// Takes the next completion, if there is a new one. NVMe Base 2.4, 4.2.4 (the phase tag)
@(private)
queue_pop :: proc "contextless" (q: ^Queue) -> (cqe: CQE, ok: bool) {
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
	arch.mmio_write32(q.cq_doorbell, u32(q.cq_head))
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

// Submits one Read in a free slot, if there is one. Needs the lock.
// NVMe NVM Command Set 1.3, 3.3.4
@(private)
slot_submit :: proc "contextless" (p: ^Pair, lba, blocks, address, bytes: u64) -> (id: int, ok: bool) {
	for &slot, i in p.slots {
		if slot.state != .Free {
			continue
		}
		slot.state = .Pending
		cmd := SQE{
			opcode = IO_READ,
			cid    = u16(i),
			nsid   = 1,
			cdw10  = u32(lba),
			cdw11  = u32(lba >> 32),
			cdw12  = u32(blocks - 1), // 0-based
		}
		prp_set(&cmd, ([^]u64)(uintptr(p.lists + u64(i) * PAGE)), address, bytes)
		queue_push(&p.queue, &cmd)
		return i, true
	}
	return
}

// Submits one Read, waiting for a slot if all are taken. Fails only if the pair is dead.
@(private)
pair_submit :: proc "contextless" (p: ^Pair, lba, blocks, address, bytes: u64) -> (id: int, ok: bool) {
	interrupts := base.lock(&p.lock)
	dead := p.dead
	if !dead && p.queued == 0 { // those who wait go first
		id, ok = slot_submit(p, lba, blocks, address, bytes)
	}
	if !dead && !ok {
		p.queued += 1
	}
	base.unlock(&p.lock, interrupts)
	if dead || ok {
		return
	}

	// Only one thread waits for freed, so a slot freed before it waits is not missed.
	thread.mutex_lock(&p.gate)
	defer thread.mutex_unlock(&p.gate)
	for {
		interrupts = base.lock(&p.lock)
		dead = p.dead
		if !dead {
			id, ok = slot_submit(p, lba, blocks, address, bytes)
		}
		if dead || ok {
			p.queued -= 1
		}
		base.unlock(&p.lock, interrupts)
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
		cqe := queue_pop(&p.queue) or_break
		id := int(cqe.cid)
		if id >= len(p.slots) || p.slots[id].state != .Pending {
			continue // not a command of ours
		}
		slot := &p.slots[id]
		slot.state, slot.ok = .Done, cqe.status >> 1 == 0
		if id == own {
			continue
		}
		thread.raise(&slot.done)
		if p.leader == id + 1 {
			thread.raise(&p.irq) // the leader waits there
		}
	}
}

// Takes the pair out of use and wakes all who wait on it. Needs the lock. Drivers 8.4
@(private)
pair_kill :: proc "contextless" (p: ^Pair) {
	p.dead = true
	for &slot in p.slots {
		if slot.state == .Pending {
			thread.raise(&slot.done)
		}
	}
	thread.raise(&p.irq)
	thread.raise(&p.freed)
}

/*
Waits for the command in a slot. Of the threads that wait on a pair, one leads and waits for the
interrupt; the others wait for their slot's signal, which whoever reaps raises. A thread that
leaves no leader behind wakes one that still waits, so the interrupt always finds a thread, and
every completion is handed out. Drivers 8.2
*/
@(private)
pair_wait :: proc "contextless" (p: ^Pair, id: int) -> (ok: bool) {
	slot := &p.slots[id]
	end := arch.tsc_us() + COMMAND_MS * 1000
	for {
		interrupts := base.lock(&p.lock)
		pair_reap(p, id)
		timed_out := slot.state == .Pending && !p.dead && arch.tsc_us() >= end
		if timed_out {
			pair_kill(p)
		}
		if slot.state == .Done || p.dead {
			ok = slot.state == .Done && slot.ok
			// A command that never finished keeps its slot, as the controller may still use it.
			if slot.state == .Done {
				slot.state = .Free
				if p.queued > 0 {
					thread.raise(&p.freed)
				}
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
			base.unlock(&p.lock, interrupts)
			if timed_out {
				base.log_line("WARN", "Timeout: NVMe read; its queue pair is out of use")
			}
			return
		}
		if p.leader == 0 {
			p.leader = id + 1
		}
		lead := p.leader == id + 1
		base.unlock(&p.lock, interrupts)
		thread.wait(&p.irq if lead else &slot.done, end)
	}
}

@(private)
pair_read :: proc "contextless" (p: ^Pair, lba, blocks, address, bytes: u64) -> bool {
	id := pair_submit(p, lba, blocks, address, bytes) or_return
	return pair_wait(p, id)
}

// The pair of this core, or else the next that works. The thread may move at any moment, which
// only means that the interrupt goes to another core. Drivers 8.1
@(private)
pair_pick :: proc "contextless" (c: ^Ctrl) -> (^Pair, bool) {
	first := int(arch.core().index)
	for i in 0 ..< len(c.pairs) {
		p := &c.pairs[(first + i) % len(c.pairs)]
		if !p.dead { // a hint; pair_submit looks again under the lock
			return p, true
		}
	}
	return nil, false
}

// Drivers 8.3
@(private)
block_read :: proc "contextless" (dev: ^block.Device, lba: u64, count: u32, buf: rawptr) -> bool {
	c := (^Ctrl)(dev.driver_data)
	if lba >= c.ns_blocks || u64(count) > c.ns_blocks - lba {
		return false
	}
	bs := u64(c.block_size)
	direct := uintptr(buf) & 3 == 0 // NVMe Base 2.4, 4.3.1: an offset is a multiple of 4
	most := c.blocks_most if direct else PAGE / bs
	for done := u64(0); done < u64(count); {
		blocks := min(u64(count) - done, most)
		bytes := blocks * bs
		p := pair_pick(c) or_return
		rest := ([^]u8)(buf)[done * bs:]
		if direct {
			pair_read(p, lba + done, blocks, u64(uintptr(rest)), bytes) or_return
		} else {
			thread.mutex_lock(&p.bounce_mutex)
			defer thread.mutex_unlock(&p.bounce_mutex)
			pair_read(p, lba + done, blocks, p.bounce, bytes) or_return
			copy(rest[:bytes], ([^]u8)(uintptr(p.bounce))[:bytes])
		}
		done += blocks
	}
	return true
}
