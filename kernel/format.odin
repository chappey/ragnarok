package kernel

// Numbers as text, written into the caller's buffer.

format_u64 :: proc "contextless" (buf: ^[20]u8, value: u64) -> string {
	v := value
	i := len(buf)
	for {
		i -= 1
		buf[i] = u8('0' + v % 10)
		v /= 10
		if v == 0 {return string(buf[i:])}
	}
}

// Exactly `digits` hexadecimal digits, without a prefix.
format_hex :: proc "contextless" (buf: ^[16]u8, value: u64, digits: int) -> string {
	table := "0123456789ABCDEF"
	v := value
	#reverse for &c in buf {
		c = table[v & 0xF]
		v >>= 4
	}
	return string(buf[len(buf) - digits:])
}
