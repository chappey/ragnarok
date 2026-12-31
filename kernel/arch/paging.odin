package arch

// Page table entries, and the registers that turn protection on.

// [spec:amd64-apm#p617] (vol. 2, 5.4.1)
PAGE_PRESENT    :: u64(1) << 0
PAGE_WRITE      :: u64(1) << 1
PAGE_PROGRAM    :: u64(1) << 2 // user-accessible; must be set at every level
PAGE_LARGE      :: u64(1) << 7
PAGE_GLOBAL     :: u64(1) << 8
PAGE_NO_EXECUTE :: u64(1) << 63
PAGE_ADDRESS    :: u64(0x000F_FFFF_FFFF_F000)

// PWT and PCD, which select an entry of PAT_TYPES and sit at the same bits for every page size. With
// neither, a page is write-back. [spec:amd64-apm#p692] (vol. 2, 7.8.2)
PAGE_WRITE_COMBINING :: u64(1) << 3
PAGE_UNCACHED        :: u64(3) << 3

// From entry 0: write-back, write-combining, UC-, uncached, then the same again. [spec:amd64-apm#p691] (vol. 2, 7.8.1)
@(private)
PAT_TYPES :: u64(0x0007_0106_0007_0106)

@(private)
MSR_PAT  :: u32(0x277) // [spec:intel-sdm#p3656] (vol. 3, 14.12.2), with the types of its Table 14-10
@(private)
MSR_EFER :: u32(0xC000_0080)

@(private)
EFER_SCE :: u64(1) << 0 // [spec:amd64-apm#p518] (vol. 2, 3.1.7)
@(private)
EFER_NXE :: u64(1) << 11 // [spec:amd64-apm#p518] (vol. 2, 3.1.7)
@(private)
CR0_WP   :: u64(1) << 16 // [spec:amd64-apm#p504] (vol. 2, 3.1.1)

// [spec:amd64-apm#p509] (vol. 2, 3.1.3)
@(private)
CR4_PGE  :: u64(1) << 7
@(private)
CR4_UMIP :: u64(1) << 11
@(private)
CR4_LA57 :: u64(1) << 12
@(private)
CR4_FSGSBASE :: u64(1) << 16
@(private)
CR4_OSXSAVE :: u64(1) << 18
@(private)
CR4_SMEP :: u64(1) << 20
@(private)
CR4_SMAP :: u64(1) << 21
@(private)
CR4_CET  :: u64(1) << 23

// The processor brand string, NUL-terminated. Empty if the processor does not report one.
// [spec:amd64-apm#p1973] (vol. 3, E.4.1) and [spec:amd64-apm#p1977] (vol. 3, E.4.3)
cpu_name :: proc "contextless" () -> (name: [48]u8) {
	most: [4]u32
	cpuid(0x8000_0000, 0, &most)
	if most[0] >= 0x8000_0004 {
		parts: [3][4]u32
		for &part, i in parts {
			cpuid(0x8000_0002 + u32(i), 0, &part)
		}
		name = transmute([48]u8)parts
	}
	return
}

// Returns the name of a required processor feature that is missing, or "".
// [spec:amd64-apm#p1955] (vol. 3, E.3.2), [spec:amd64-apm#p1960] (vol. 3, E.3.6) and [spec:amd64-apm#p1973] (vol. 3, E.4.2)
cpu_missing_feature :: proc "contextless" () -> string {
	standard, structured, extended: [4]u32
	cpuid(1, 0, &standard)
	cpuid(7, 0, &structured)
	cpuid(0x8000_0001, 0, &extended)
	switch {
	case standard[2] & (1 << 21) == 0:   return "x2APIC"
	case standard[2] & (1 << 9) == 0:    return "SSSE3" // this and the next two: TLS ciphers
	case standard[2] & (1 << 1) == 0:    return "PCLMULQDQ"
	case standard[2] & (1 << 25) == 0:   return "AES"
	case standard[2] & (1 << 30) == 0:   return "RDRAND" // the only seed that programs have for keys
	case structured[1] & (1 << 7) == 0:  return "SMEP"
	case structured[1] & (1 << 20) == 0: return "SMAP"
	case extended[3] & (1 << 20) == 0:   return "NX"
	case extended[3] & (1 << 26) == 0:   return "1 GiB pages"
	}
	return ""
}

// The number of table levels in use. The firmware chose it, and it cannot change in long mode.
paging_levels :: proc "contextless" () -> int {
	return 5 if read_cr4() & CR4_LA57 != 0 else 4
}

// Switches to our page tables. Flushes the caches and the TLB, as neither may keep types of the old PAT.
// [spec:amd64-apm#p695] (vol. 2, 7.8.7)
paging_enable :: proc "contextless" (root: u64) {
	wrmsr(MSR_EFER, rdmsr(MSR_EFER) | EFER_NXE)
	// OSXSAVE off: programs cannot use AVX, whose registers we do not save. FSGSBASE off: WRGSBASE faults.
	cr4 := read_cr4() &~ (CR4_PGE | CR4_CET | CR4_OSXSAVE | CR4_FSGSBASE)
	write_cr4(cr4)
	wbinvd()
	wrmsr(MSR_PAT, PAT_TYPES)
	write_cr3(root)
	wbinvd()
	write_cr0(read_cr0() | CR0_WP)
	structured: [4]u32
	cpuid(7, 0, &structured)
	umip := CR4_UMIP if structured[2] & (1 << 2) != 0 else 0 // [doc:security#4] (4.5)
	write_cr4(cr4 | CR4_PGE | umip | CR4_SMEP | CR4_SMAP)
}
