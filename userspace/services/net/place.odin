package net

/*
Whether an address is on the internet, at home, or neither. Scripts of a page run on this machine, so they could reach the
router and other hosts at home. So a program can restrict a request to public addresses, and learns whether an answer
came from home. [doc:services/04-net#4] (4.27), [doc:security#3] (3.34)
*/

Place :: enum u8 {
	Public,
	Home, // this machine, its link, or a network that nobody on the internet reaches
	Other, // neither: not allowed for public requests, and not trusted as home either
}

NOT_PUBLIC :: "That address is not on the internet"

@(private="file")
Range :: struct {
	first: u32,
	bits:  u32,
	place: Place,
}

// https://www.rfc-editor.org/rfc/rfc6890.html#section-2.2.2, and for the last one, where groups of hosts are:
// https://www.iana.org/assignments/ipv4-address-space
@(private="file", rodata)
g_ranges := [?]Range {
	{0x00_00_00_00, 8, .Other},
	{0x0A_00_00_00, 8, .Home},
	{0x64_40_00_00, 10, .Other}, // shared by a provider and its customers, so strangers use it too
	{0x7F_00_00_00, 8, .Home},
	{0xA9_FE_00_00, 16, .Home},
	{0xAC_10_00_00, 12, .Home},
	{0xC0_00_00_00, 24, .Other},
	{0xC0_00_02_00, 24, .Other},
	{0xC0_58_63_00, 24, .Other},
	{0xC0_A8_00_00, 16, .Home},
	{0xC6_12_00_00, 15, .Other},
	{0xC6_33_64_00, 24, .Other},
	{0xCB_00_71_00, 24, .Other},
	{0xF0_00_00_00, 4, .Other},
	{0xE0_00_00_00, 4, .Other},
}

// From the address alone, whatever network we are in.
place_of :: proc "contextless" (a: Address) -> Place {
	// A gateway turns those that begin with 64:ff9b:: into IPv4: https://www.rfc-editor.org/rfc/rfc6890.html#section-2.2.3
	if is_v4(a) || transmute(u128be)a >> 32 == 0x64_FF9B << 64 {
		v4 := u32(transmute(u32be)v4_of(a))
		for r in g_ranges {
			if (v4 ~ r.first) >> (32 - r.bits) == 0 {
				return r.place
			}
		}
		return .Public
	}
	// The same section, and all that is not given out: https://www.iana.org/assignments/ipv6-address-space
	switch {
	case a == {15 = 1}, a[0] & 0xFE == 0xFC, a[0] == 0xFE && a[1] & 0xC0 == 0x80:
		return .Home
	case a[0] & 0xE0 != 0x20,
	     a[0] == 0x20 && a[1] == 0x01 && a[2] < 2,
	     a[0] == 0x20 && a[1] == 0x01 && a[2] == 0x0D && a[3] == 0xB8,
	     a[0] == 0x20 && a[1] == 0x02: // has an IPv4 address in it, which can be one at home
		return .Other
	}
	return .Public
}

// Also counts hosts on our link as home: with IPv6 they have addresses that look public.
place_now :: proc "contextless" (a: Address) -> Place {
	return .Home if is_near(a) else place_of(a)
}

// Whether the current job may connect there.
may_reach :: proc "contextless" (a: Address) -> bool {
	return !g_job.is_public || place_now(a) == .Public
}
