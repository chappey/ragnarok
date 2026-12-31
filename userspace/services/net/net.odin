/*
The network service: the whole stack from Ethernet frames to HTTP, in one thread. Up to 16 requests run at once as jobs
(job.odin), and the main loop waits for them and the card. Only a program that init allows can listen (listen.odin).
[doc:services/04-net#4]
*/
package net

import "base:intrinsics"
import generator "lib:crypto/random"
import "lib:ipc"
import "lib:sys"
import "lib:net/wifi"

PATIENCE_US :: u64(10_000_000) // our choice: how long a client may leave a response unread

Client :: struct {
	channel: ^ipc.Net_Channel, // nil: a free row
	id:      u32,
	region:  sys.Handle,
	peer:    sys.Handle,
	gone:    bool, // disconnected, but its request is still being served
	limited: bool, // it may only ask for the status
	raw:     bool, // it may open TCP connections
	listens: bool, // it may accept connections
	routed:  bool, // it may also accept them from beyond our link. [doc:security#3] (3.31)
	tunes:   bool, // it may choose the wireless network
	port:    u16, // that it listens on, or 0
	far:     bool, // it listens for hosts beyond our link
	job:     ^Job, // serving its request, or nil
	stream:  ^Connection, // from Tcp_Open, or nil
	tls:     ^Tls, // of the stream, or nil if it is not secure
	socket:  ^Socket, // from Ws_Open, over `stream`, or nil
	starved: bool, // its last Tcp_Recv or Ws_Recv found nothing
	stuffed: bool, // its last Tcp_Send or Ws_Send did not fit
}

g_card: ^ipc.Net_Card
g_card_notify: sys.Handle
g_clients: [ipc.CLIENTS_MOST]Client
g_received_read: u64
g_sent: u64
g_sending: bool // the card has not been notified yet

// Host tests link several programs into one, where only one can be called program_main.
@(export, link_name="program_main" when ODIN_OS == .Freestanding else "net_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	messages_read()
	if g_card == nil {
		ipc.exit("There is no network card")
	}
	// After a restart of this service, go on where the kernel is.
	g_received_read, g_sent = g_card.received.count, g_card.sent_seen.count
	intrinsics.atomic_store(&g_card.sent.count, g_sent)
	intrinsics.atomic_store(&g_card.received_read.count, g_received_read)
	sys.event_raise(g_card_notify)
	first := 0
	for {
		g_again = false
		for i in 0 ..< len(g_clients) { // starting at another one each time, to be fair
			c := &g_clients[(first + i) % len(g_clients)]
			if c.channel != nil && c.job == nil && intrinsics.atomic_load(&c.channel.turn) == .Requested {
				request_begin(c)
			}
		}
		first = (first + 1) % len(g_clients)
		due := sooner(sync_tick(), sessions_run())
		due = sooner(due, jobs_run())
		due = sooner(sooner(due, wifi_tick()), sooner(tcp_tick(), idle_tick()))
		if g_up {
			due = sooner(sooner(due, dhcp_tick()), router_tick())
		}
		due = sooner(due, streams_tell())
		frames_flush()
		if !g_again && intrinsics.atomic_load_explicit(&g_card.received.count, .Acquire) == g_received_read {
			ipc.wake_wait(due)
			messages_read()
		}
		frames_receive()
	}
}

// Answers quick requests at once and starts a job for the others. Without a free job, the request stays pending.
request_begin :: proc "contextless" (c: ^Client) {
	channel := c.channel
	op := intrinsics.volatile_load(&channel.op)
	if c.limited && op != .None && op != .Cancel && op != .More && op != .Status && (op < .Wifi || op > .Wifi_Leave) {
		op = REFUSED
	}
	if !c.raw && (op == .Tcp_Open || !c.listens && op >= .Tcp_Send && op <= .Tcp_Close) {
		op = REFUSED
	}
	if c.socket != nil && op >= .Tcp_Send && op <= .Tcp_Close { // only we write to the stream of a WebSocket
		op = REFUSED
	}
	if !c.listens && (op == .Tcp_Listen || op == .Tcp_Accept) {
		op = REFUSED
	}
	#partial switch op {
	case .None, .Cancel:
		intrinsics.atomic_store(&channel.turn, .Idle)
		sys.event_raise(c.peer)
	case .Tcp_Send:  stream_send(c)
	case .Tcp_Recv:  stream_receive(c)
	case .Tcp_Close:
		stream_close(c)
		respond(c, .End, 0)
	case .Tcp_Listen:
		problem := listener_open(c)
		respond(c, .Failed if problem != "" else .End, copy(channel.data[:], problem))
	case .Tcp_Accept: listener_accept(c)
	case .Ws_Send:  socket_send(c)
	case .Ws_Recv:  socket_receive(c)
	case .Ws_Close: socket_close(c)
	case .Wifi, .Wifi_Scan, .Wifi_Join, .Wifi_Leave: wifi_request(c, op)
	case:
		if !job_start(c, op) && !jobs_busy() {
			respond(c, .Failed, copy(channel.data[:], "Not enough memory"))
		}
	}
}

REFUSED :: max(ipc.Net_Op) + ipc.Net_Op(1) // an unknown request, or one that this client may not make

// Serves the request of the current job.
request_serve :: proc "contextless" () {
	j := g_job
	text := string(j.text[:j.text_count])
	problem := ""
	#partial switch j.op {
	case .Ping, .Host, .Sync, .Tcp_Open, .Name:
		if text, problem = host_to_ascii(j.text[:], text); problem != "" {
			put(problem)
			respond(j.client, .Failed, j.data_count)
			return
		}
	}
	#partial switch j.op {
	case .More:     problem = "The answer took too long to read"
	case .Status:   status()
	case .Ping:     problem = ping(text)
	case .Host:     problem = host_report(text)
	case .Get:      problem = get(text)
	case .Http:     problem = http(text)
	case .Sync:
		problem = sync(text, by_user = j.client != nil)
		if j.client == nil {
			return
		}
	case .Tcp_Open: problem = stream_open(j.client, text)
	case .Ws_Open:  problem = socket_open(j.client, text)
	case .Name:
		c := j.client.channel
		c.text_count = u32(copy(c.text[:], text))
	case:           problem = "Unknown request"
	}
	if !j.dropped {
		if problem != "" || j.op != .Ws_Open && j.op != .Ping {
			j.data_count = 0 // drop what is left of an incomplete page
		}
		put(problem)
		respond(j.client, .Failed if problem != "" else .End, j.data_count)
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
			case .Files:
				g_wifi.files = ipc.files_open(m)
			}
		case .Disconnect:
			if m.id == g_wifi.files.id && g_wifi.files.channel != nil {
				ipc.files_close(&g_wifi.files)
			}
			for &c in g_clients {
				if c.channel != nil && c.id == m.id {
					c.gone = true
					if c.job == nil {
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
		c = {channel = channel, id = m.id, region = m.region, peer = m.peer, limited = !bool(m.writable), raw = bool(m.raw), listens = bool(m.listens), routed = bool(m.routed), tunes = bool(m.tunes)}
		if m.restored {
			if intrinsics.atomic_load(&channel.turn) == .Requested { // it may have caused the failure, so it is not tried again
				respond(&c, .Failed, copy(channel.data[:], "The network service failed and was started again"))
			} else {
				client_notify(&c) // its connections are gone, and it may be waiting on one
			}
		}
		return
	}
	ipc.connection_drop(m)
}

GONE :: "The program that asked has ended"

// Whether the client of the current job has ended, so that the job can stop early.
client_is_gone :: proc "contextless" () -> bool {
	return g_job.client != nil && g_job.client.gone
}

client_close :: proc "contextless" (c: ^Client) {
	stream_close(c)
	listener_close(c)
	ipc.connection_close(c.channel, size_of(ipc.Net_Channel) / sys.PAGE_BYTES, c.region, c.peer)
	c^ = {}
}

// Sends `data` to the client, empties it and waits for the next request. False if the client does not want the rest.
chunk_send :: proc "contextless" (kind: ipc.Response) -> bool {
	j := g_job
	c := j.client
	respond(c, kind, j.data_count)
	j.data_count, j.send_by = 0, 0
	end := now() + PATIENCE_US
	for intrinsics.atomic_load(&c.channel.turn) != .Requested && !c.gone && now() < end {
		pump(end)
	}
	j.dropped = c.gone || intrinsics.atomic_load(&c.channel.turn) != .Requested || c.channel.op != .More
	return !j.dropped
}
respond :: proc "contextless" (c: ^Client, kind: ipc.Response, data_count: int) {
	c.channel.response = kind
	c.channel.data_count = u32(data_count)
	intrinsics.atomic_store(&c.channel.turn, .Responded)
	sys.event_raise(c.peer)
}

// Microseconds since boot
now :: proc "contextless" () -> u64 {
	return ipc.now_us()
}

// For ports, sequence numbers and TLS keys, which nobody may guess. [doc:services/12-cipher#12] (12.6)
random :: proc "contextless" () -> (value: u64) {
	if !generator.fill(([^]u8)(&value)[:size_of(value)]) {
		ipc.exit("The processor gives no random numbers")
	}
	return
}

// Processes the frames that have arrived.
frames_receive :: proc "contextless" () {
	for _ in 0 ..< ipc.SLOTS {
		if intrinsics.atomic_load_explicit(&g_card.received.count, .Acquire) == g_received_read {
			break
		}
		item := g_card.received_list[g_received_read % ipc.SLOTS]
		if item.slot < ipc.SLOTS && item.length <= ipc.RADIO_FRAME_BYTES_MOST {
			frame := g_card.received_data.slots[item.slot][ipc.FRAME_AT:][:item.length]
			if g_card.is_radio {
				wifi_in(frame, item.channel, item.signal)
			} else {
				frame_in(frame)
			}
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

// The buffer for the next frame, or nil if the card is behind or there is no network.
frame_begin :: proc "contextless" () -> []u8 {
	slot := slot_free()
	if slot == nil || !g_up {
		return nil
	}
	return slot[wifi.ETHERNET_AT if g_card.is_radio else 0:][:ipc.FRAME_BYTES_MOST]
}

frame_send :: proc "contextless" (length: int) {
	length := length
	if g_card.is_radio {
		length = wifi_wrap(slot_free(), length)
		if length == 0 { // the network went away meanwhile
			return
		}
	}
	slot_send(length)
}

slot_free :: proc "contextless" () -> []u8 {
	if g_sent - intrinsics.atomic_load_explicit(&g_card.sent_read.count, .Acquire) >= ipc.SLOTS {
		return nil
	}
	return g_card.sent_data.slots[g_sent % ipc.SLOTS][ipc.FRAME_AT:]
}

slot_send :: proc "contextless" (length: int) {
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
	if header.to != g_card.mac && header.to[0] & 1 == 0 { // for another host
		return
	}
	switch header.type {
	case TYPE_ARP:  arp_in(frame[ETHERNET_BYTES:])
	case TYPE_IPV4: ipv4_in(frame[ETHERNET_BYTES:])
	case TYPE_IPV6: ipv6_in(frame[ETHERNET_BYTES:])
	}
}

// For the command `net`
status :: proc "contextless" () {
	put("  mac    ")
	put_mac(g_card.mac)
	if g_card.is_radio {
		put("\n  wifi   ")
		put(wifi.network_name(&g_wifi.target) if g_up else "no network")
	}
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
	if last := g_tls_last; last.group != nil {
		put("\n  tls    ")
		put(last.group.name)
		put(", ")
		put(last.suite.name)
		put(" with a ticket" if last.resumed else "")
		put(" the last time")
	}
	if g_kept.requests > 0 {
		put("\n  web    ")
		put_number(g_kept.requests)
		put(" requests, ")
		put_number(g_kept.connections)
		put(" connections, ")
		put_number(g_kept.tickets)
		put(" of them with a ticket, ")
		put_number(g_kept.shared)
		put(" requests over HTTP/2")
	}
	put("\n  frames ")
	put_number(g_received_read)
	put(" in, ")
	put_number(g_sent)
	put(" out\n")
	chunk_send(.Note)
}
