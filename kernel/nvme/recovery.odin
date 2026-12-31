package nvme

import "base:intrinsics"
import "kernel:arch"
import "kernel:log"
import "kernel:pci"
import "kernel:thread"

// Recovery from a command timeout. The controller may still write to the buffers of commands in flight, so it is disabled
// before any thread gets its buffer back, and then restarted. [spec:nvme-base-2.4#3.7.2]; [doc:drivers#8] (8.4)

@(private)
RESETS_MOST :: 3 // our choice: in a row, without a successful command

// Resets the controller, unless the command in this slot has completed by now. On return it has, or was aborted.
@(private)
ctrl_recover :: proc "contextless" (c: ^Ctrl, p: ^Pair, id: int) {
	thread.mutex_lock(&c.recovery)
	defer thread.mutex_unlock(&c.recovery)
	interrupts := arch.lock(&p.lock)
	pair_reap(p, id)
	pending := p.slots[id].state == .Pending
	arch.unlock(&p.lock, interrupts)
	if !pending { // another thread has reset the controller, or it was only slow
		return
	}

	log.line("WARN", "Timeout: NVMe command, resetting the controller")
	for &q in c.pairs {
		interrupts = arch.lock(&q.lock)
		q.dead = true
		arch.unlock(&q.lock, interrupts)
	}
	stopped := ctrl_disable(c)
	if !stopped {
		pci.dma_disable(c.device) // it does not stop, so block its DMA
	}
	for &q in c.pairs {
		pair_abort(&q)
	}
	for stopped && intrinsics.atomic_load(&c.resets) < RESETS_MOST {
		intrinsics.atomic_add(&c.resets, 1)
		if ctrl_restart(c) { // c.resets is cleared by the next successful command
			return
		}
		stopped = ctrl_disable(c)
	}
	pci.dma_disable(c.device)
	c.lost = true
	log.line("WARN", "NVMe: the controller does not recover, its disk is offline")
}

// Completes or aborts all commands of a pair and wakes their threads. The controller must no longer access memory.
@(private)
pair_abort :: proc "contextless" (p: ^Pair) {
	interrupts := arch.lock(&p.lock)
	defer arch.unlock(&p.lock, interrupts)
	for _ in 0 ..< p.queue.depth { // completions from before it stopped
		cqe := cqe_next(&p.queue) or_break
		if id := int(cqe.cid); id < len(p.slots) && p.slots[id].state == .Pending {
			p.slots[id].state, p.slots[id].status = .Done, cqe.status >> 1
			thread.raise(&p.slots[id].done)
		}
	}
	for &slot in p.slots {
		if slot.state == .Pending {
			slot.state, slot.ended = .Done, true
			thread.raise(&slot.done)
		}
	}
	thread.raise(&p.irq) // the leader waits there
	thread.raise(&p.freed)
}

// Enables a disabled controller and creates its queues again. On failure it may be left enabled.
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

// Waits for a running reset, if any. False if the controller is lost or shutting down.
@(private)
ctrl_recovered :: proc "contextless" (c: ^Ctrl) -> bool {
	thread.mutex_lock(&c.recovery)
	defer thread.mutex_unlock(&c.recovery)
	return !c.lost && !intrinsics.atomic_load(&c.stopping)
}
