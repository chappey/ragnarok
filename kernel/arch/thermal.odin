package arch

// Thermal sensors of Intel processors. Those of AMD are not read, as they are behind chipset registers that
// differ by model. [spec:intel-sdm#p3718] (vol. 3, 17.8.5) and [spec:intel-sdm#p3721] (vol. 3, 17.9)

@(private) MSR_THERM_STATUS         :: u32(0x19C)
@(private) MSR_PACKAGE_THERM_STATUS :: u32(0x1B1)
@(private) MSR_TEMPERATURE_TARGET   :: u32(0x1A2) // [spec:intel-sdm#p4963] (vol. 4, 2.11)

Temperatures :: struct {
	core, whole: int, // this core, and the whole package, in degrees Celsius
	limit:       int, // where the processor throttles
}

// Not ok without sensors, or under a hypervisor, which may announce them and still fault on their registers.
temperatures_read :: proc "contextless" () -> (t: Temperatures, ok: bool) {
	most, features, sensors: [4]u32
	cpuid(0, 0, &most)
	cpuid(1, 0, &features)
	is_intel := most[1] == 0x756E_6547 && most[3] == 0x4965_6E69 && most[2] == 0x6C65_746E // "GenuineIntel"
	if !is_intel || most[0] < 6 || features[2] & (1 << 31) != 0 {
		return
	}
	cpuid(6, 0, &sensors)
	if sensors[0] & (1 << 0) == 0 || sensors[0] & (1 << 6) == 0 { // per core, and for the package
		return
	}
	// Both count down from the limit.
	core := rdmsr(MSR_THERM_STATUS)
	limit := int(rdmsr(MSR_TEMPERATURE_TARGET) >> 16 & 0xFF)
	if core & (1 << 31) == 0 || limit == 0 {
		return
	}
	return {limit - int(core >> 16 & 0x7F), limit - int(rdmsr(MSR_PACKAGE_THERM_STATUS) >> 16 & 0x7F), limit}, true
}
