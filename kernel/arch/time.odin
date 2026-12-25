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

@(private)
CALIBRATE_TRIES :: 5 // our choice

// Measures the TSC against the timer behind the port. `runs` is false when that timer does not.
// Firmware or a hypervisor can hold the processor up at any point. Between a look at the timer and one at the TSC that
// makes the clock wrong, and nothing in the result says so. So the TSC is read on both sides of the timer, and what
// passed there may be a hundredth of the whole at most. Not `exact`: it was more each time, and the best one counts.
tsc_calibrate :: proc "contextless" (pm_timer_port: u16) -> (runs, exact: bool) {
	if pm_timer_port == 0 {
		return
	}
	best := max(u64)
	for _ in 0 ..< CALIBRATE_TRIES {
		khz, doubt := tsc_measure(pm_timer_port) or_return
		if doubt < best {
			g_tsc_khz, best = max(khz, 1), doubt
		}
		if best <= 10 {
			return true, true
		}
	}
	return true, false
}

// One try. `doubt` is how far it can be off, in thousandths.
@(private)
tsc_measure :: proc "contextless" (pm_timer_port: u16) -> (khz, doubt: u64, runs: bool) {
	first, start, unsure := pm_timer_read(pm_timer_port)
	last := start
	for {
		count, now, late := pm_timer_read(pm_timer_port)
		passed, cycles := (count - first) & PM_TIMER_MASK, now - start
		if passed >= CALIBRATE_TICKS {
			if now - last > cycles / 2 { // held up for most of it, and the timer may have gone around meanwhile
				return cycles * PM_TIMER_HZ / (u64(passed) * 1000), 1000, true
			}
			return cycles * PM_TIMER_HZ / (u64(passed) * 1000), (unsure + late) * 1000 / max(cycles, 1), true
		}
		if passed == 0 && cycles > 1 << 34 { // seconds, on any processor
			return
		}
		last = now
		pause()
	}
}

// The timer, the TSC in the middle of that, and how long it took.
@(private)
pm_timer_read :: proc "contextless" (port: u16) -> (count: u32, at, took: u64) {
	before := rdtsc()
	count = inl(port)
	took = rdtsc() - before
	return count, before + took / 2, took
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
