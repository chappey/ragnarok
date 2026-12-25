package tests

import "core:testing"
import "../userspace/lib/fmt"

@(test)
sizes_in_words :: proc(t: ^testing.T) {
	Case :: struct {
		bytes: u64,
		text:  string,
	}
	buffer: [fmt.SIZE_BYTES]u8
	for c in ([]Case {
		{0, "0 bytes"}, {1, "1 byte"}, {1023, "1023 bytes"}, {1024, "1.0 KiB"}, {1484, "1.4 KiB"}, {1485, "1.5 KiB"},
		{102_348, "99.9 KiB"}, {102_349, "100 KiB"}, {1_048_063, "1023 KiB"}, {1_048_064, "1.0 MiB"}, {1 << 30, "1.0 GiB"},
		{250 << 30, "250 GiB"}, {1 << 60, "1.0 EiB"}, {max(u64), "16.0 EiB"},
	}) {
		testing.expect_value(t, fmt.size_text(buffer[:], c.bytes), c.text)
	}
}
