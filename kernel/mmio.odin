package kernel

import "base:intrinsics"

mmio_read8 :: proc "contextless" (addr: u64) -> u8 {
	return intrinsics.volatile_load((^u8)(uintptr(addr)))
}

mmio_read32 :: proc "contextless" (addr: u64) -> u32 {
	return intrinsics.volatile_load((^u32)(uintptr(addr)))
}

mmio_write32 :: proc "contextless" (addr: u64, val: u32) {
	intrinsics.volatile_store((^u32)(uintptr(addr)), val)
}

// Waits until the masked bits equal `want`. On timeout it logs `what` and returns false.
mmio_wait32 :: proc "contextless" (what: string, addr: u64, mask, want: u32, ms: u64) -> bool {
	end := tsc_us() + ms * 1000
	for {
		if (mmio_read32(addr) & mask) == want {
			return true
		}
		if tsc_us() >= end {
			break
		}
		arch_pause()
	}
	klog_prefix("WARN")
	klog_puts("Timeout: ")
	klog_puts(what)
	klog_puts(" after ")
	klog_put_u64(ms)
	klog_puts(" ms\n")
	return false
}

mmio_read64 :: proc "contextless" (addr: u64) -> u64 {
	lo := u64(mmio_read32(addr))
	hi := u64(mmio_read32(addr + 4))
	return lo | (hi << 32)
}

mmio_write64 :: proc "contextless" (addr: u64, val: u64) {
	mmio_write32(addr, u32(val & 0xFFFF_FFFF))
	mmio_write32(addr + 4, u32(val >> 32))
}
