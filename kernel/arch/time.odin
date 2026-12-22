package arch

g_tsc_boot: u64
g_tsc_khz:  u64 = 1_000_000 // ticks per ms (calibrated via PIT Ch2 on boot)

// AMD64 APM vol. 2, 13.2.4
tsc_init :: proc "contextless" () {
	g_tsc_boot = rdtsc()

	// Calibrate TSC over a 10 ms PIT Channel 2 window (11932 ticks @ 1.193182 MHz)
	gate := inb(0x61)
	outb(0x61, (gate & 0xFC) | 0x01)
	ticks :: u16(11932)
	t0 := rdtsc()
	outb(0x43, 0xB0)
	outb(0x42, u8(ticks & 0xFF))
	outb(0x42, u8((ticks >> 8) & 0xFF))
	for (inb(0x61) & 0x20) == 0 {
		pause()
	}
	delta := rdtsc() - t0
	khz := delta / 10
	if khz < 1000 {
		khz = 1_000_000
	}
	g_tsc_khz = khz
}

tsc_us :: proc "contextless" () -> u64 {
	if g_tsc_khz == 0 {
		return 0
	}
	return ((rdtsc() - g_tsc_boot) * 1000) / g_tsc_khz
}

tsc_ms :: proc "contextless" () -> u64 {
	if g_tsc_khz == 0 {
		return 0
	}
	return (rdtsc() - g_tsc_boot) / g_tsc_khz
}
