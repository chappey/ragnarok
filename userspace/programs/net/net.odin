/*
The network service: everything from Ethernet frames up to a page on the web, in one thread. It
serves one request at a time, and while a response waits for the network, `pump` keeps the rest
going. It never lets a program in from outside, so nothing listens. Services 4
*/
package net

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

PATIENCE_US :: u64(10_000_000) // our choice: how long a client may leave a response unread

Client :: struct {
	channel: ^ipc.Net_Channel, // nil: a free row
	id:      u32,
	region:  sys.Handle,
	peer:    sys.Handle,
	gone:    bool, // but its request is still being served
	limited: bool, // it can only ask how the network is
}

g_card: ^ipc.Net_Card
g_card_notify: sys.Handle
g_clients: [ipc.CLIENTS_MOST]Client
g_client: ^Client // whose request it is, or nil
g_data_count: int // what we have put in its `data`; ours, as the client can write to the channel
g_received_read: u64
g_sent: u64
g_sending: bool // the card has not been told yet
g_failed: bool // a connection broke, which somebody may be waiting for
g_dropped: bool // nobody wants the rest of the response

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	messages_read()
	if g_card == nil {
		ipc.exit("There is no network card")
	}
	// We may not be the first: go on where the kernel is.
	g_received_read, g_sent = g_card.received.count, g_card.sent_seen.count
	intrinsics.atomic_store(&g_card.sent.count, g_sent)
	intrinsics.atomic_store(&g_card.received_read.count, g_received_read)
	sys.event_raise(g_card_notify)
	next := 0
	for {
		g_client = nil
		for _ in 0 ..< len(g_clients) {
			c := &g_clients[next]
			next = (next + 1) % len(g_clients)
			if c.channel != nil && intrinsics.atomic_load(&c.channel.turn) == .Requested {
				g_client = c
				break
			}
		}
		if g_client == nil {
			pump(sync_tick())
			continue
		}
		request_serve()
		if g_client.gone {
			client_close(g_client)
		}
	}
}

request_serve :: proc "contextless" () {
	@(static) bytes: [ipc.NET_TEXT_BYTES_MOST]u8 // our copy, as the client can still write there
	channel := g_client.channel
	text := string(bytes[:copy(bytes[:], channel.text[:min(channel.text_count, ipc.NET_TEXT_BYTES_MOST)])])
	problem := ""
	g_dropped = false
	g_data_count = 0
	op := intrinsics.volatile_load(&channel.op)
	if g_client.limited && (op == .Ping || op == .Get || op == .Sync) {
		op = max(ipc.Net_Op) + ipc.Net_Op(1) // it is none, for this client
	}
	switch op {
	case .None, .Cancel:
		intrinsics.atomic_store(&channel.turn, .Idle)
		sys.event_raise(g_client.peer)
		return
	case .More:   problem = "The answer took too long to read"
	case .Status: status()
	case .Ping:   problem = ping(text)
	case .Get:    problem = get(text)
	case .Sync:   problem = sync(text)
	case:         problem = "That is no question"
	}
	connections_drop()
	if !g_dropped {
		g_data_count = 0 // a part of a page that did not become whole
		put(problem)
		respond(g_client, .Failed if problem != "" else .End, g_data_count)
	}
}

messages_read :: proc "contextless" () {
	for m in ipc.message_pop() {
		#partial switch m.kind {
		case .Connect:
			#partial switch m.service {
			case .Card:
				g_card, g_card_notify = ipc.connect(ipc.Net_Card, m), m.peer
				ipc.wake_add(m.arrived)
			case .Net:
				client_add(m)
			}
		case .Disconnect:
			for &c in g_clients {
				if c.channel != nil && c.id == m.id {
					c.gone = true
					if &c != g_client {
						client_close(&c)
					}
				}
			}
		}
	}
}

client_add :: proc "contextless" (m: ^ipc.Message) {
	for &c in g_clients {
		if c.channel != nil {
			continue
		}
		channel := ipc.connect(ipc.Net_Channel, m)
		if channel == nil {
			break
		}
		c = {channel = channel, id = m.id, region = m.region, peer = m.peer, limited = !bool(m.writable)}
		if m.restored && intrinsics.atomic_load(&channel.turn) == .Requested { // it may be what ended us
			respond(&c, .Failed, copy(channel.data[:], "The network service failed and was started again"))
		}
		return
	}
	ipc.connection_drop(m)
}

GONE :: "Nobody waits for that any more"

// Whoever asked has ended meanwhile, and others may be waiting for their turn.
client_is_gone :: proc "contextless" () -> bool {
	return g_client != nil && g_client.gone
}

client_close :: proc "contextless" (c: ^Client) {
	ipc.connection_close(c.channel, size_of(ipc.Net_Channel) / sys.PAGE_BYTES, c.region, c.peer)
	c^ = {}
}

// Hands over what is in `data`, which is empty then. False if the client does not want the rest.
chunk_send :: proc "contextless" (kind: ipc.Response) -> bool {
	respond(g_client, kind, g_data_count)
	g_data_count = 0
	channel := g_client.channel
	end := now() + PATIENCE_US
	for intrinsics.atomic_load(&channel.turn) != .Requested && !g_client.gone && now() < end {
		pump(end)
	}
	g_dropped = g_client.gone || intrinsics.atomic_load(&channel.turn) != .Requested || channel.op != .More
	return !g_dropped
}

respond :: proc "contextless" (c: ^Client, kind: ipc.Response, data_count: int) {
	c.channel.response = kind
	c.channel.data_count = u32(data_count)
	intrinsics.atomic_store(&c.channel.turn, .Responded)
	sys.event_raise(c.peer)
}

// Microseconds, on the kernel's clock
now :: proc "contextless" () -> u64 {
	return ipc.now_us()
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

// Does what is due, then waits for frames, a timer, a request or `until`, whichever is first, and
// takes the frames in.
pump :: proc "contextless" (until: u64) {
	due := until
	for at in ([3]u64{dhcp_tick(), router_tick(), tcp_tick()}) {
		if at != 0 && (due == 0 || at < due) {
			due = at
		}
	}
	frames_flush()
	if !g_failed && intrinsics.atomic_load_explicit(&g_card.received.count, .Acquire) == g_received_read {
		ipc.wake_wait(due)
		messages_read()
	}
	g_failed = false
	for _ in 0 ..< ipc.SLOTS {
		if intrinsics.atomic_load_explicit(&g_card.received.count, .Acquire) == g_received_read {
			break
		}
		item := g_card.received_list[g_received_read % ipc.SLOTS]
		if item.slot < ipc.SLOTS && item.length <= ipc.FRAME_BYTES_MOST {
			frame_in(g_card.received_data.slots[item.slot][ipc.FRAME_AT:][:item.length])
		}
		g_received_read += 1
		intrinsics.atomic_store_explicit(&g_card.received_read.count, g_received_read, .Release)
		g_sending = true
	}
	tcp_acks_send()
	frames_flush()
}

frames_flush :: proc "contextless" () {
	if g_sending {
		g_sending = false
		sys.event_raise(g_card_notify)
	}
}

// Where the next frame goes; nil if the card is behind.
frame_begin :: proc "contextless" () -> []u8 {
	if g_sent - intrinsics.atomic_load_explicit(&g_card.sent_read.count, .Acquire) >= ipc.SLOTS {
		return nil
	}
	return g_card.sent_data.slots[g_sent % ipc.SLOTS][ipc.FRAME_AT:][:ipc.FRAME_BYTES_MOST]
}

frame_send :: proc "contextless" (length: int) {
	g_card.sent_lengths[g_sent % ipc.SLOTS] = u32(length)
	g_sent += 1
	intrinsics.atomic_store_explicit(&g_card.sent.count, g_sent, .Release)
	g_sending = true
}

frame_in :: proc "contextless" (frame: []u8) {
	if len(frame) < ETHERNET_BYTES {
		return
	}
	header := (^Ethernet)(raw_data(frame))
	if header.to != g_card.mac && header.to[0] & 1 == 0 { // for another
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
	put("  mac    ")
	put_mac(g_card.mac)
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
	sync_status()
	if last := g_tls.last; last.group != nil {
		put("\n  tls    ")
		put(last.group.name)
		put(", ")
		put(last.suite.name)
		put(" the last time")
	}
	put("\n  frames ")
	put_number(g_received_read)
	put(" in, ")
	put_number(g_sent)
	put(" out\n")
	chunk_send(.Note)
}
