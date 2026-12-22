package base

import "base:intrinsics"

// Reads through bytes the kernel did not write. Foundations 8

Reader :: struct {
	data:   []u8,
	at:     int,
	failed: bool, // sticks once a read passes the end
}

// The next little-endian integer, or 0 past the end.
reader_read :: proc "contextless" (r: ^Reader, $T: typeid) -> T where intrinsics.type_is_integer(T) {
	at := r.at
	if !reader_skip(r, size_of(T)) {
		return 0
	}
	return intrinsics.unaligned_load((^T)(&r.data[at]))
}

reader_skip :: proc "contextless" (r: ^Reader, count: int) -> bool {
	if r.failed || count < 0 || count > len(r.data) - r.at {
		r.failed = true
		return false
	}
	r.at += count
	return true
}
