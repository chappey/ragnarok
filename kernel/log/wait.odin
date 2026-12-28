package log

import "kernel:arch"

// Waits until the masked bits equal `want`. On timeout it logs `what` and returns false.
mmio_wait32 :: proc "contextless" (what: string, addr: u64, mask, want: u32, ms: u64) -> bool {
	end := arch.tsc_us() + ms * 1000
	for {
		is_late := arch.tsc_us() >= end // before the read: this thread may be preempted between the two
		if (arch.mmio_read32(addr) & mask) == want {
			return true
		}
		if is_late {
			break
		}
		arch.pause()
	}
	line("WARN", "Timeout: ", what, " after ", ms, " ms")
	return false
}
