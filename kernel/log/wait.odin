package log

import "kernel:arch"

// Waits until the masked bits equal `want`. On timeout it logs `what` and returns false.
mmio_wait32 :: proc "contextless" (what: string, addr: u64, mask, want: u32, ms: u64) -> bool {
	end := arch.tsc_us() + ms * 1000
	for {
		if (arch.mmio_read32(addr) & mask) == want {
			return true
		}
		if arch.tsc_us() >= end {
			break
		}
		arch.pause()
	}
	prefix("WARN")
	puts("Timeout: ")
	puts(what)
	puts(" after ")
	put_u64(ms)
	puts(" ms\n")
	return false
}
