package base

// A PE image, the format of UEFI applications and of our programs.
// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format

Pe :: struct {
	base:     u64, // the address it is linked for
	entry:    u32, // from the base, like every offset here
	size:     u32, // in memory
	stack:    u64, // bytes it asks for
	imports:  u32, // bytes of those, and
	relocations: u32,
	sections: Reader, // failed after the last one if they were cut off
	left:     int,
}

Pe_Section :: struct {
	offset, size:           u32, // in memory
	file_offset, file_size: u32,
	executable, writable:   bool,
}

// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#optional-header-image-only
pe_open :: proc "contextless" (image: []u8) -> (pe: Pe, ok: bool) {
	r := Reader{data = image, at = 0x3C}
	r.at = int(reader_read(&r, u32))
	signature := reader_read(&r, u32)
	reader_skip(&r, 2)
	pe.left = int(reader_read(&r, u16))
	reader_skip(&r, 12)
	optional_size := int(reader_read(&r, u16))
	reader_skip(&r, 2)

	pe.sections = r
	reader_skip(&pe.sections, optional_size)
	start := r.at
	kind := reader_read(&r, u16)
	r.at = start + 16
	pe.entry = reader_read(&r, u32)
	r.at = start + 24
	pe.base = reader_read(&r, u64)
	r.at = start + 56
	pe.size = reader_read(&r, u32)
	r.at = start + 72
	pe.stack = reader_read(&r, u64)
	r.at = start + 108
	if directories := reader_read(&r, u32); directories > 1 { // each 8 bytes, with the size last
		r.at = start + 112 + 1 * 8 + 4
		pe.imports = reader_read(&r, u32)
		if directories > 5 {
			r.at = start + 112 + 5 * 8 + 4
			pe.relocations = reader_read(&r, u32)
		}
	}
	// "PE" with two zeros, then 64-bit addresses
	return pe, !r.failed && !pe.sections.failed && signature == 0x4550 && kind == 0x20B
}

// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#section-table-section-headers
pe_section_next :: proc "contextless" (pe: ^Pe) -> (s: Pe_Section, ok: bool) {
	if pe.left == 0 {
		return
	}
	pe.left -= 1
	r := &pe.sections
	reader_skip(r, 8) // Name
	s.size = reader_read(r, u32)
	s.offset = reader_read(r, u32)
	s.file_size = reader_read(r, u32)
	s.file_offset = reader_read(r, u32)
	reader_skip(r, 12)
	access := reader_read(r, u32)
	s.executable, s.writable = access & 0x2000_0000 != 0, access & 0x8000_0000 != 0
	return s, !r.failed
}
