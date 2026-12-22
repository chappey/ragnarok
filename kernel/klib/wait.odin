package klib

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
	log_prefix("WARN")
	log_puts("Timeout: ")
	log_puts(what)
	log_puts(" after ")
	log_put_u64(ms)
	log_puts(" ms\n")
	return false
}
