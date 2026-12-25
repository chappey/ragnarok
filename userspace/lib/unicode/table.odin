package lib_unicode // core has a package with the name of the folder

// Reading of the two files

@(private)
number_in :: #force_inline proc "contextless" (data: []u8, at, bytes: int) -> (number: int) {
	for i in 0 ..< bytes {
		number |= int(data[at + i]) << uint(i * 8)
	}
	return
}

@(private)
section_in :: #force_inline proc "contextless" (data: []u8, section: int) -> (from, to: int) {
	return number_in(data, section * 4, 4), number_in(data, section * 4 + 4, 4)
}

// A record of up to 8 bytes. Behind the last one are enough.
@(private)
record_in :: #force_inline proc "contextless" (data: []u8, at: int) -> u64 {
	return u64((^u64le)(raw_data(data[at:at + 8]))^ if ODIN_ARCH == .amd64 else u64le(number_in(data, at, 8)))
}

// The record that has a character, or the last one before that, for those that are for several. They begin with 21 bits for it.
@(private)
record_find :: #force_inline proc "contextless" (data: []u8, section, size: int, c: rune) -> (record: u64, found: bool) {
	from, to := section_in(data, section)
	low, high := 0, (to - from) / size
	for low < high {
		middle := (low + high) / 2
		if record_in(data, from + middle * size) & 0x1FFFFF <= u64(c) {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return record_in(data, from + (low - 1) * size) if low > 0 else 0, low > 0
}

// Where the units begin that a character becomes, and how many there are, or 0. meta/unicode_text.odin says what is in a record.
@(private)
longer_find :: #force_inline proc "contextless" (data: []u8, section, units: int, c: rune) -> (at, count: int) {
	record, found := record_find(data, section, 5, c)
	if !found || rune(record & 0x1FFFFF) != c {
		return
	}
	return units + int(record >> 21 & 0x3FFF) * 2, int(record >> 35 & 31) + 1
}

// The next character of these units
@(private)
longer_next :: proc "contextless" (data: []u8, at, count: ^int) -> rune {
	c := rune(number_in(data, at^, 2))
	size := 1
	if c >= 0xD800 && c < 0xDC00 {
		c = 0x10000 + (c - 0xD800) << 10 + (rune(number_in(data, at^ + 2, 2)) - 0xDC00)
		size = 2
	}
	at^ += size * 2
	count^ -= size
	return c
}
