package net

// What the headers on the wire look like. All their numbers are big endian.

ETHERNET_BYTES :: 14 // https://www.rfc-editor.org/rfc/rfc894.html
Ethernet :: struct #packed {
	to:   [6]u8,
	from: [6]u8,
	type: u16be,
}
#assert(size_of(Ethernet) == ETHERNET_BYTES)
TYPE_IPV4 :: 0x0800
TYPE_ARP  :: 0x0806
TYPE_IPV6 :: 0x86DD // https://www.rfc-editor.org/rfc/rfc8200.html#section-3

// https://www.rfc-editor.org/rfc/rfc826.html, for IPv4 on Ethernet
Arp :: struct #packed {
	hardware:       u16be,
	protocol:       u16be,
	hardware_bytes: u8,
	protocol_bytes: u8,
	operation:      u16be, // 1 requests, 2 replies
	sender_mac:     [6]u8,
	sender:         [4]u8,
	target_mac:     [6]u8,
	target:         [4]u8,
}
#assert(size_of(Arp) == 28)

// https://www.rfc-editor.org/rfc/rfc791.html#section-3.1
Ipv4 :: struct #packed {
	version_words: u8,
	service:       u8,
	length:        u16be,
	id:            u16be,
	fragment:      u16be,
	hops:          u8,
	protocol:      u8,
	checksum:      u16be,
	from:          [4]u8,
	to:            [4]u8,
}
#assert(size_of(Ipv4) == 20)

// https://www.rfc-editor.org/rfc/rfc8200.html#section-3
Ipv6 :: struct #packed {
	version_flow: u32be,
	length:       u16be,
	protocol:     u8,
	hops:         u8,
	from:         [16]u8,
	to:           [16]u8,
}
#assert(size_of(Ipv6) == 40)

PROTOCOL_ICMP   :: 1
PROTOCOL_TCP    :: 6
PROTOCOL_UDP    :: 17
PROTOCOL_ICMPV6 :: 58

// https://www.rfc-editor.org/rfc/rfc768.html
Udp :: struct #packed {
	from:     u16be,
	to:       u16be,
	length:   u16be,
	checksum: u16be,
}
#assert(size_of(Udp) == 8)

// An echo, https://www.rfc-editor.org/rfc/rfc792.html and https://www.rfc-editor.org/rfc/rfc4443.html#section-4.1
Icmp :: struct #packed {
	type:     u8,
	code:     u8,
	checksum: u16be,
	id:       u16be,
	sequence: u16be,
}
#assert(size_of(Icmp) == 8)

// https://www.rfc-editor.org/rfc/rfc9293.html#section-3.1
Tcp :: struct #packed {
	from:     u16be,
	to:       u16be,
	sequence: u32be,
	ack:      u32be,
	words:    u8, // of the header, in the upper half
	flags:    u8,
	window:   u16be,
	checksum: u16be,
	urgent:   u16be,
}
#assert(size_of(Tcp) == 20)
FIN :: 0x01
SYN :: 0x02
RST :: 0x04
PSH :: 0x08
ACK :: 0x10

// https://www.rfc-editor.org/rfc/rfc2131.html#section-2, with the cookie of section 3
Dhcp :: struct #packed {
	operation:      u8, // 1 to the server, 2 from it
	hardware:       u8,
	hardware_bytes: u8,
	hops:           u8,
	id:             u32be,
	seconds:        u16be,
	flags:          u16be,
	client:         [4]u8,
	yours:          [4]u8,
	server:         [4]u8,
	relay:          [4]u8,
	client_mac:     [16]u8,
	server_name:    [64]u8,
	file:           [128]u8,
	cookie:         u32be,
}
#assert(size_of(Dhcp) == 240)

// https://www.rfc-editor.org/rfc/rfc4330.html#section-4. Times are in 1/2^32 seconds since 1900
Ntp :: struct #packed {
	leap_version_mode: u8, // 2, 3 and 3 bits
	stratum:           u8,
	poll:              u8,
	precision:         i8,
	root_delay:        i32be, // this and the next in 1/2^16 seconds
	root_dispersion:   u32be,
	reference:         [4]u8,
	reference_time:    u64be,
	originate:         u64be, // what the client had in `transmit`
	receive:           u64be,
	transmit:          u64be,
}
#assert(size_of(Ntp) == 48)

// https://www.rfc-editor.org/rfc/rfc1035.html#section-4.1.1
Dns :: struct #packed {
	id:          u16be,
	flags:       u16be,
	questions:   u16be,
	answers:     u16be,
	authorities: u16be,
	additional:  u16be,
}
#assert(size_of(Dns) == 12)
