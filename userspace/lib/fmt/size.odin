#+vet !unused-procedures
package lib_fmt

SIZE_BYTES :: 16 // fits any result of size_text

// Formats a size for people: 1 byte, 640 bytes, 1.4 MiB, 250 GiB. Rounded, with one decimal below 100.
size_text :: proc "contextless" (buffer: []u8, bytes: u64) -> string {
	if bytes < 1024 {
		return bprintf(buffer, "%i byte%s", bytes, "" if bytes == 1 else "s")
	}
	@(static, rodata) units := [6]string{"KiB", "MiB", "GiB", "TiB", "PiB", "EiB"}
	unit, shift := 0, uint(10)
	for part_of(bytes, shift, 1) >= 1024 && unit < len(units) - 1 {
		unit += 1
		shift += 10
	}
	if tenths := part_of(bytes, shift, 10); tenths < 1000 {
		return bprintf(buffer, "%i.%i %s", tenths / 10, tenths % 10, units[unit])
	}
	return bprintf(buffer, "%i %s", part_of(bytes, shift, 1), units[unit])
}

// Returns bytes * parts / 2^shift, rounded. Splitting it avoids overflow for up to 10 parts of 2^60.
@(private)
part_of :: proc "contextless" (bytes: u64, shift: uint, parts: u64) -> u64 {
	return (bytes >> shift) * parts + ((bytes & (1 << shift - 1)) * parts + 1 << (shift - 1)) >> shift
}
