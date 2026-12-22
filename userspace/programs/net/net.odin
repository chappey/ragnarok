/*
The network nugget: everything from Ethernet frames up to a page on the web, in one thread. It
answers one question at a time, and while an answer waits for the network, `pump` keeps the rest
going. It never lets a program in from outside, so nothing listens. Nuggets 8
*/
package net

import "base:intrinsics"
import "lib:sys"
import shared "lib:proto/net"

s: ^shared.Shared
g_received_read: u64
g_sent: u64
g_sending: bool // the card has not been told yet
g_failed: bool // a connection broke, which somebody may be waiting for
g_dropped: bool // the kernel asked something else in the middle of an answer

@(export, link_name="program_main")
program_main :: proc "c" (memory: ^shared.Shared) -> ! {
	s = memory
	g_received_read, g_sent = s.received_read.count, s.sent.count
	for {
		text := string(s.text[:min(s.text_count, shared.TEXT_BYTES_MOST)])
		problem := ""
		g_dropped = false
		#partial switch intrinsics.atomic_load(&s.step) {
		case .None, .Done:
			pump(0)
			continue
		case .Status: status()
		case .Ping:   problem = ping(text)
		case .Get:    problem = get(text)
		}
		connections_drop()
		if !g_dropped {
			s.data_count = 0
			put(problem)
			answer(.Failed if problem != "" else .End)
		}
	}
}

// Hands over what is in `data`. False if the kernel does not want the rest.
piece :: proc "contextless" (kind: shared.Answer) -> bool {
	answer(kind)
	for s.step == .Done {
		pump(0)
	}
	g_dropped = s.step != .More
	return !g_dropped
}

answer :: proc "contextless" (kind: shared.Answer) {
	s.answer = kind
	intrinsics.atomic_store(&s.step, .Done)
	sys.event_raise(shared.ANSWERED)
}

// Microseconds, on the kernel's clock
now :: proc "contextless" () -> u64 {
	return (u64(intrinsics.read_cycle_counter()) - s.clock_start) * 1000 / s.clock_khz
}

// The generator of the processor. AMD64 APM vol. 3, RDRAND
random :: proc "contextless" () -> u64 {
	for {
		if value, ok := rdrand(); ok != 0 {
			return value
		}
	}
}

@(default_calling_convention="none")
foreign {
	@(link_name="llvm.x86.rdrand.64")
	rdrand_64 :: proc() -> (u64, u32) ---
}

@(enable_target_feature="rdrnd")
rdrand :: proc "contextless" () -> (u64, u32) {
	return rdrand_64()
}

// Does what is due, then waits for frames, a timer, a question or `until`, whichever is first, and
// takes the frames in.
pump :: proc "contextless" (until: u64) {
	due := until
	for at in ([3]u64{dhcp_tick(), router_tick(), tcp_tick()}) {
		if at != 0 && (due == 0 || at < due) {
			due = at
		}
	}
	frames_flush()
	if !g_failed && intrinsics.atomic_load_explicit(&s.received.count, .Acquire) == g_received_read {
		sys.event_wait(shared.WORK, due)
	}
	g_failed = false
	for _ in 0 ..< shared.SLOTS {
		if intrinsics.atomic_load_explicit(&s.received.count, .Acquire) == g_received_read {
			break
		}
		item := s.received_list[g_received_read % shared.SLOTS]
		if item.slot < shared.SLOTS && item.length <= shared.FRAME_BYTES_MOST {
			frame_in(s.received_data.slots[item.slot][shared.FRAME_AT:][:item.length])
		}
		g_received_read += 1
		intrinsics.atomic_store_explicit(&s.received_read.count, g_received_read, .Release)
		g_sending = true
	}
	tcp_acks_send()
	frames_flush()
}

frames_flush :: proc "contextless" () {
	if g_sending {
		g_sending = false
		sys.event_raise(shared.CARD)
	}
}

// Where the next frame goes; nil if the card is behind.
frame_begin :: proc "contextless" () -> []u8 {
	if g_sent - intrinsics.atomic_load_explicit(&s.sent_read.count, .Acquire) >= shared.SLOTS {
		return nil
	}
	return s.sent_data.slots[g_sent % shared.SLOTS][shared.FRAME_AT:][:shared.FRAME_BYTES_MOST]
}

frame_send :: proc "contextless" (length: int) {
	s.sent_lengths[g_sent % shared.SLOTS] = u32(length)
	g_sent += 1
	intrinsics.atomic_store_explicit(&s.sent.count, g_sent, .Release)
	g_sending = true
}

frame_in :: proc "contextless" (frame: []u8) {
	if len(frame) < ETHERNET_BYTES {
		return
	}
	header := (^Ethernet)(raw_data(frame))
	if header.to != s.mac && header.to[0] & 1 == 0 { // for another
		return
	}
	switch header.type {
	case TYPE_ARP:  arp_in(frame[ETHERNET_BYTES:])
	case TYPE_IPV4: ipv4_in(frame[ETHERNET_BYTES:])
	case TYPE_IPV6: ipv6_in(frame[ETHERNET_BYTES:])
	}
}

// For `net`
status :: proc "contextless" () {
	s.data_count = 0
	put("  mac    ")
	put_mac(s.mac)
	put("\n  ipv4   ")
	if g_v4.address == {} {
		put("none yet")
	} else {
		put_address(mapped(g_v4.address))
		put("/")
		put_number(u64(intrinsics.count_ones(transmute(u32)g_v4.mask)))
		put(" router ")
		put_address(mapped(g_v4.router))
	}
	put("\n  ipv6   ")
	put_address(g_v6.link)
	if g_v6.address != {} {
		put("\n         ")
		put_address(g_v6.address)
		put("/64 router ")
		put_address(g_v6.router)
	}
	put("\n  dns    ")
	for server in ([2]Address{g_v4.dns, g_v6.dns}) {
		if server != {} {
			put_address(server)
			put(" ")
		}
	}
	put("\n  frames ")
	put_number(g_received_read)
	put(" in, ")
	put_number(g_sent)
	put(" out\n")
	piece(.Note)
}
