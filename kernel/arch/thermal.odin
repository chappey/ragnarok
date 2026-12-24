package arch

// The thermal sensors inside processors of Intel. Those of AMD are not in the core, but behind registers
// of the chipset that differ by model. Intel SDM vol. 3, 17.8.5 and 17.9

@(private) MSR_THERM_STATUS         :: u32(0x19C)
@(private) MSR_PACKAGE_THERM_STATUS :: u32(0x1B1)
@(private) MSR_TEMPERATURE_TARGET   :: u32(0x1A2) // Intel SDM vol. 4, 2.11

Temperatures :: struct {
	core, whole: int, // of the core that asked, and the hottest place in the processor, in degrees Celsius
	limit:       int, // where the processor slows itself down
}

// Not ok if the processor does not say. A hypervisor may announce the sensors and still fault on their
// registers, so there is no use in asking under one.
temperatures_read :: proc "contextless" () -> (t: Temperatures, ok: bool) {
	most, features, sensors: [4]u32
	cpuid(0, 0, &most)
	cpuid(1, 0, &features)
	is_intel := most[1] == 0x756E_6547 && most[3] == 0x4965_6E69 && most[2] == 0x6C65_746E // "GenuineIntel"
	if !is_intel || most[0] < 6 || features[2] & (1 << 31) != 0 {
		return
	}
	cpuid(6, 0, &sensors)
	if sensors[0] & (1 << 0) == 0 || sensors[0] & (1 << 6) == 0 { // one in each core, and one for all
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
