package nvme

import "base:intrinsics"
import "kernel:arch"
import "kernel:log"
import "kernel:pci"
import "kernel:thread"

// What happens when a command does not finish in time. The controller may still write to the buffer of any
// command that it has, so it is stopped before any thread gets its buffer back. Then it starts again with
// the same memory. NVMe Base 2.4, 3.7.2; Drivers 8.4

@(private)
RESETS_MOST :: 3 // our choice: in a row, without a command that succeeds

// Resets the controller, unless the command in this slot is over by now. Afterwards it is.
@(private)
ctrl_recover :: proc "contextless" (c: ^Ctrl, p: ^Pair, id: int) {
	thread.mutex_lock(&c.recovery)
	defer thread.mutex_unlock(&c.recovery)
	interrupts := arch.lock(&p.lock)
	pair_reap(p, id)
	pending := p.slots[id].state == .Pending
	arch.unlock(&p.lock, interrupts)
	if !pending { // another thread was here before, or the controller was only slow
		return
	}

	log.line("WARN", "Timeout: NVMe command; its controller is reset")
	for &q in c.pairs {
		interrupts = arch.lock(&q.lock)
		q.dead = true
		arch.unlock(&q.lock, interrupts)
	}
	stopped := ctrl_disable(c)
	if !stopped {
		pci.dma_forbid(c.device) // it does not obey, so it is cut off from memory
	}
	for &q in c.pairs {
		pair_end(&q)
	}
	for stopped && intrinsics.atomic_load(&c.resets) < RESETS_MOST {
		intrinsics.atomic_add(&c.resets, 1)
		if ctrl_restart(c) {
			log.line("INFO", "NVMe: the controller works again")
			return
		}
		stopped = ctrl_disable(c)
	}
	pci.dma_forbid(c.device)
	c.lost = true
	log.line("WARN", "NVMe: the controller does not come back; its disk is out of use")
}

// Gives every thread its buffer back. Only once the controller cannot reach memory.
@(private)
pair_end :: proc "contextless" (p: ^Pair) {
	interrupts := arch.lock(&p.lock)
	defer arch.unlock(&p.lock, interrupts)
	for _ in 0 ..< p.queue.depth { // what it had finished before it stopped
		cqe := queue_take(&p.queue) or_break
		if id := int(cqe.cid); id < len(p.slots) && p.slots[id].state == .Pending {
			p.slots[id].state, p.slots[id].ok = .Done, cqe.status >> 1 == 0
			thread.raise(&p.slots[id].done)
		}
	}
	for &slot in p.slots {
		if slot.state == .Pending {
			slot.state, slot.ok, slot.ended = .Done, false, true
			thread.raise(&slot.done)
		}
	}
	thread.raise(&p.irq) // the leader waits there
	thread.raise(&p.freed)
}

// Starts a controller that is off, and makes its queues anew. If that fails it may be on.
@(private)
ctrl_restart :: proc "contextless" (c: ^Ctrl) -> bool {
	c.restarting = true
	defer c.restarting = false
	queue_reset(&c.admin)
	c.health_asked = false
	ctrl_enable(c) or_return
	if pairs_request(c) < len(c.pairs) {
		return false
	}
	for &p, i in c.pairs {
		queue_reset(&p.queue)
		pair_connect(c, i) or_return
	}
	for &p in c.pairs {
		interrupts := arch.lock(&p.lock)
		p.dead = false
		arch.unlock(&p.lock, interrupts)
	}
	return true
}

// Waits until a reset is over, if there is one. False if no command will run any more.
@(private)
ctrl_is_back :: proc "contextless" (c: ^Ctrl) -> bool {
	thread.mutex_lock(&c.recovery)
	defer thread.mutex_unlock(&c.recovery)
	return !c.lost && !intrinsics.atomic_load(&c.stopping)
}
