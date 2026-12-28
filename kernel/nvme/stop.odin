package nvme

import "base:intrinsics"
import "kernel:arch"
import "kernel:log"
import "kernel:thread"

// Tells every disk that its power is about to go, so that it writes down what it has only in its own memory.
// Without this it has to repair itself at the next start, and may lose what was never flushed.

@(private)
STOP_MS_LEAST :: 1_000 // for a controller that does not say. NVMe Base 2.4, 3.6.1
@(private)
STOP_MS_MOST  :: 10_000 // our choice
@(private)
DRAIN_MS      :: 2_000 // our choice: for the commands that are still under way

// No disk can be used after this. NVMe Base 2.4, 3.6.1
stop :: proc "contextless" () {
	for &c in g_ctrls[:g_count] {
		intrinsics.atomic_store(&c.stopping, true)
		for &p in c.pairs {
			interrupts := arch.lock(&p.lock)
			p.closed = true
			arch.unlock(&p.lock, interrupts)
		}
	}
	// It also says to delete the queues, which is to end what they still hold. Ours are empty by then.
	drained := arch.tsc_us() + DRAIN_MS * 1000
	for &c in g_ctrls[:g_count] {
		for &p in c.pairs {
			for pair_is_busy(&p) && arch.tsc_us() < drained {
				thread.sleep_ms(1)
			}
		}
	}
	started := arch.tsc_us()
	for &c in g_ctrls[:g_count] {
		if !c.lost {
			arch.mmio_write32(c.bar0 + CC, arch.mmio_read32(c.bar0 + CC) &~ CC_SHUTDOWN | CC_SHUTDOWN_NORMAL)
		}
	}
	for &c in g_ctrls[:g_count] {
		for !c.lost {
			is_late := arch.tsc_us() >= started + c.stop_ms * 1000 // before the read, as in log.mmio_wait32
			status := arch.mmio_read32(c.bar0 + CSTS)
			if status == max(u32) || status & CSTS_SHUTDOWN == CSTS_SHUTDOWN_DONE {
				break
			}
			if is_late {
				log.line("WARN", "Timeout: NVMe shutdown after ", c.stop_ms, " ms")
				break
			}
			thread.sleep_ms(1)
		}
	}
}

@(private)
pair_is_busy :: proc "contextless" (p: ^Pair) -> bool {
	interrupts := arch.lock(&p.lock)
	defer arch.unlock(&p.lock, interrupts)
	for slot in p.slots {
		if slot.state == .Pending {
			return true
		}
	}
	return false
}
