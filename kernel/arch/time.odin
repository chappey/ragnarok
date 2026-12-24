package arch

g_tsc_boot: u64
g_tsc_khz:  u64 = 1_000_000 // ticks per ms; a guess until tsc_calibrate

// The power management timer runs at 3.579545 MHz and has at least 24 bits.
// https://uefi.org/specs/ACPI/6.6/04_ACPI_Hardware_Specification.html#power-management-timer-pm-tmr
@(private)
PM_TIMER_HZ     :: 3_579_545
@(private)
PM_TIMER_MASK   :: u32(0xFF_FFFF)
@(private)
CALIBRATE_TICKS :: u32(PM_TIMER_HZ / 50) // 20 ms

// AMD64 APM vol. 2, 13.2.4
tsc_init :: proc "contextless" () {
	g_tsc_boot = rdtsc()
}

// Measures the TSC against the timer behind the port. False when that timer does not run.
tsc_calibrate :: proc "contextless" (pm_timer_port: u16) -> bool {
	if pm_timer_port == 0 {
		return false
	}
	first := inl(pm_timer_port)
	start := rdtsc()
	for {
		passed := (inl(pm_timer_port) - first) & PM_TIMER_MASK
		cycles := rdtsc() - start
		if passed >= CALIBRATE_TICKS {
			g_tsc_khz = cycles * PM_TIMER_HZ / (u64(passed) * 1000)
			return true
		}
		if cycles > 1 << 34 { // seconds, on any processor
			return false
		}
		pause()
	}
}

// Whether the processor says that the TSC keeps its rate in all power states. QEMU without a hypervisor never says so.
// AMD64 APM vol. 3, E.4.6
tsc_is_invariant :: proc "contextless" () -> bool {
	most, power: [4]u32
	cpuid(0x8000_0000, 0, &most)
	if most[0] < 0x8000_0007 {
		return false
	}
	cpuid(0x8000_0007, 0, &power)
	return power[3] & (1 << 8) != 0
}

tsc_us :: proc "contextless" () -> u64 {
	cycles := rdtsc() - g_tsc_boot
	return cycles / g_tsc_khz * 1000 + cycles % g_tsc_khz * 1000 / g_tsc_khz // cycles * 1000 would overflow after weeks
}

tsc_ms :: proc "contextless" () -> u64 {
	return (rdtsc() - g_tsc_boot) / g_tsc_khz
}
