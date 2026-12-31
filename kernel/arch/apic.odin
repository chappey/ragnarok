package arch

// This core's own interrupt controller, in x2APIC mode: its registers are MSRs.
// [spec:amd64-apm#p1151] (vol. 2, 16.11.1)

@(private) MSR_APIC_BASE    :: u32(0x01B)
@(private) APIC_ID          :: u32(0x802)
@(private) APIC_PRIORITY    :: u32(0x808)
@(private) APIC_END         :: u32(0x80B)
@(private) APIC_SPURIOUS    :: u32(0x80F)
@(private) APIC_COMMAND     :: u32(0x830)
@(private) APIC_LVT_TIMER   :: u32(0x832)
@(private) APIC_LVT_THERMAL :: u32(0x833)
@(private) APIC_LVT_COUNTER :: u32(0x834)
@(private) APIC_LVT_LINT0   :: u32(0x835)
@(private) APIC_LVT_LINT1   :: u32(0x836)
@(private) APIC_LVT_ERROR   :: u32(0x837)
@(private) APIC_TIMER_START :: u32(0x838)
@(private) APIC_TIMER_LEFT  :: u32(0x839)
@(private) APIC_TIMER_RATE  :: u32(0x83E)

@(private) LVT_MASKED :: u64(1) << 16
@(private) LVT_MODE   :: u64(7) << 8 // [spec:intel-sdm#p3582] (vol. 3, 13.5.1)
@(private) LVT_FIXED  :: u64(0) << 8
@(private) LVT_NMI    :: u64(4) << 8

// [spec:amd64-apm#p1135] (vol. 2, 16.5)
@(private) IPI_NMI    :: u64(0x4400)
@(private) IPI_INIT   :: u64(0x4500)
@(private) IPI_START  :: u64(0x4600)
@(private) IPI_OTHERS :: u64(3) << 18

VECTOR_SPURIOUS :: u8(0xFF)

@(private)
g_apic_timer_khz: u64

@(private)
g_apic_thermal := LVT_MASKED // the thermal LVT entry of every core

// Enables the controller and masks every local source but the NMI and the thermal interrupt of the firmware.
// [spec:amd64-apm#p1150] (vol. 2, 16.9.1): the two mode bits are set one after the other.
apic_init :: proc "contextless" (timer_vector: u8) {
	mode := rdmsr(MSR_APIC_BASE)
	if mode & (1 << 10) == 0 {
		wrmsr(MSR_APIC_BASE, mode | 1 << 11)
		wrmsr(MSR_APIC_BASE, mode | 1 << 11 | 1 << 10)
	}
	// Firmware may route the thermal interrupt to itself, to cool the machine. Keep that. Only the first core has the
	// setting, so the others copy it.
	// https://github.com/torvalds/linux/blob/v6.12/drivers/thermal/intel/therm_throt.c#L732-L744
	if thermal := rdmsr(APIC_LVT_THERMAL); g_apic_timer_khz == 0 && thermal & LVT_MODE != LVT_FIXED {
		g_apic_thermal = thermal
	}
	wrmsr(APIC_LVT_THERMAL, g_apic_thermal)
	for source in ([?]u32{APIC_LVT_TIMER, APIC_LVT_COUNTER, APIC_LVT_LINT0, APIC_LVT_ERROR}) {
		wrmsr(source, LVT_MASKED)
	}
	wrmsr(APIC_LVT_LINT1, LVT_NMI)
	wrmsr(APIC_PRIORITY, 0)
	wrmsr(APIC_SPURIOUS, 1 << 8 | u64(VECTOR_SPURIOUS)) // bit 8 turns delivery on

	wrmsr(APIC_TIMER_RATE, 3) // divide by 16
	defer wrmsr(APIC_LVT_TIMER, u64(timer_vector)) // fires once per start
	if g_apic_timer_khz != 0 { // the same for every core
		return
	}
	// The timer's rate is not architectural, so measure it. [spec:amd64-apm#p1130] (vol. 2, 16.4.1)
	wrmsr(APIC_TIMER_START, 0xFFFF_FFFF)
	delay(10_000)
	g_apic_timer_khz = max((0xFFFF_FFFF - rdmsr(APIC_TIMER_LEFT)) / 10, 1)
	wrmsr(APIC_TIMER_START, 0)
}

// Raises a vector on one core, which may be this one.
ipi_send :: proc "contextless" (apic: u32, vector: u8) {
	msr_fence() // the other core must see what we wrote before the interrupt
	wrmsr(APIC_COMMAND, u64(apic) << 32 | u64(vector))
}

// Sends every other core an NMI, for a panic.
apic_stop_others :: proc "contextless" () {
	if g_apic_timer_khz != 0 { // or there is no other core yet
		wrmsr(APIC_COMMAND, IPI_OTHERS | IPI_NMI)
	}
}

apic_id :: proc "contextless" () -> u32 {
	return u32(rdmsr(APIC_ID))
}

// Tells the controller that the current interrupt has been handled.
apic_eoi :: proc "contextless" () {
	wrmsr(APIC_END, 0)
}

// Restarts the timer. 0 stops it. A wait longer than the counter can hold fires early.
apic_timer_start :: proc "contextless" (us: u64) {
	ticks := min(us, 1 << 32) * g_apic_timer_khz / 1000
	wrmsr(APIC_TIMER_START, clamp(ticks, 1, 0xFFFF_FFFF) if us > 0 else 0)
}
