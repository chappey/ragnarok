package memory

import "kernel:dsa"

// A PE image, the format of UEFI applications and of our programs.
// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format

Pe :: struct {
	base:     u64, // the address it is linked for
	entry:    u32, // from the base, like every offset here
	size:     u32, // in memory
	stack:    u64, // bytes it asks for
	imports:  u32, // bytes of the import table
	relocations: u32, // and of the relocation table
	functions, functions_bytes: u32, // the exception directory, for unwinding
	sections: dsa.Reader, // `failed` is set if the headers were cut off
	left:     int, // section headers not read yet
}

// What the unwinder needs to know of an image
Code :: struct {
	base, size: u64,
	functions, functions_bytes: u32, // from the base, as in Pe
	vspace:     ^Vspace, // nil for the kernel
}

Pe_Section :: struct {
	offset, size:           u32, // in memory
	file_offset, file_size: u32,
	executable, writable:   bool,
}

// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#optional-header-image-only
pe_open :: proc "contextless" (image: []u8) -> (pe: Pe, ok: bool) {
	r := dsa.Reader{data = image, at = 0x3C}
	r.at = int(dsa.reader_read(&r, u32))
	signature := dsa.reader_read(&r, u32)
	dsa.reader_skip(&r, 2)
	pe.left = int(dsa.reader_read(&r, u16))
	dsa.reader_skip(&r, 12)
	optional_size := int(dsa.reader_read(&r, u16))
	dsa.reader_skip(&r, 2)

	pe.sections = r
	dsa.reader_skip(&pe.sections, optional_size)
	start := r.at
	kind := dsa.reader_read(&r, u16)
	r.at = start + 16
	pe.entry = dsa.reader_read(&r, u32)
	r.at = start + 24
	pe.base = dsa.reader_read(&r, u64)
	r.at = start + 56
	pe.size = dsa.reader_read(&r, u32)
	r.at = start + 72
	pe.stack = dsa.reader_read(&r, u64)
	r.at = start + 108
	if directories := dsa.reader_read(&r, u32); directories > 1 { // each has a u32 address and a u32 size
		r.at = start + 112 + 1 * 8 + 4
		pe.imports = dsa.reader_read(&r, u32)
		if directories > 3 {
			r.at = start + 112 + 3 * 8
			pe.functions = dsa.reader_read(&r, u32)
			pe.functions_bytes = dsa.reader_read(&r, u32)
		}
		if directories > 5 {
			r.at = start + 112 + 5 * 8 + 4
			pe.relocations = dsa.reader_read(&r, u32)
		}
	}
	// "PE\0\0", then PE32+
	return pe, !r.failed && !pe.sections.failed && signature == 0x4550 && kind == 0x20B
}

// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#section-table-section-headers
pe_section_next :: proc "contextless" (pe: ^Pe) -> (s: Pe_Section, ok: bool) {
	if pe.left == 0 {
		return
	}
	pe.left -= 1
	r := &pe.sections
	dsa.reader_skip(r, 8) // Name
	s.size = dsa.reader_read(r, u32)
	s.offset = dsa.reader_read(r, u32)
	s.file_size = dsa.reader_read(r, u32)
	s.file_offset = dsa.reader_read(r, u32)
	dsa.reader_skip(r, 12)
	access := dsa.reader_read(r, u32)
	s.executable, s.writable = access & 0x2000_0000 != 0, access & 0x8000_0000 != 0
	return s, !r.failed
}
