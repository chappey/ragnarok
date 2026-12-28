package net

import "lib:ipc"

/*
Sets the clock from a time server, https://www.rfc-editor.org/rfc/rfc4330.html, 4 and 5. Hosts on the way can forge the
answer, so without a user asking, the clock moves by at most a day. Others would have to guess 64 bits and a port. init
passes the time on to all programs. Services 4.9
*/

NTP_PORT      :: 123
NTP_HOST      :: "time.cloudflare.com" // our choice: a public server
SYNC_US       :: 2 * SECOND // our choice, for one answer
SYNC_NEXT_US  :: 16384 * SECOND // our choice, after an answer, and at most after none. Section 10 wants 15 s or more
SYNC_RETRY_US :: 64 * SECOND // after the first failure, and then twice as long each time
SYNC_LEAST_US :: 15 * SECOND // https://www.rfc-editor.org/rfc/rfc4330.html#section-10: never more often
DELAY_US_MOST :: i64(SECOND) // our choice, on the way there and back; the clock counts in seconds
STEP_MOST     :: i64(86400) // our choice: seconds, unless the user has asked

g_sync: struct {
	server:   Address, // the last one asked
	port:     u16,
	nonce:    u64be,
	asked:    u64, // when, or 0
	waiting:  bool,
	by_user:  bool,
	busy:     bool, // a job is asking
	problem:  string, // of the last try
	due:      u64, // when to ask again without a user
	tries:    uint, // failures since the last success
	refused:  [4]Address, // servers that sent a kiss of death, section 8
	refusals: uint,
	// The last success
	source:   Address, // 0: only the clock of the machine
	stratum:  u8,
	synced:   u64, // when
	step:     i64, // seconds that the clock was moved by
}

// Starts a job when the next sync is due.
sync_tick :: proc "contextless" () -> (due: u64) {
	y := &g_sync
	if y.busy || g_v4.address == {} && g_v6.address == {} {
		return 0
	}
	if now() < y.due {
		return y.due
	}
	job_start(nil, .Sync) // without a free job, the next one that ends wakes us
	return 0
}

// Asks `host`, or the default server if it is empty, and waits for the answer.
sync :: proc "contextless" (host: string, by_user: bool) -> string {
	y := &g_sync
	for y.busy {
		pump(0)
		if client_is_gone() {
			return GONE
		}
	}
	y.busy = true
	defer y.busy = false
	if problem := sync_begin(host, by_user); problem != "" {
		if !by_user {
			sync_end(problem)
		}
		return problem
	}
	for end := y.asked + SYNC_US; y.waiting && now() < end; {
		pump(end)
	}
	if y.waiting {
		sync_end("The time server does not answer")
	}
	if y.problem != "" || !by_user {
		return y.problem
	}
	put_address(y.source)
	put(" says that the clock was ")
	if y.step == 0 {
		put("right")
	} else {
		put_number(u64(abs(y.step)))
		put(" s behind" if y.step > 0 else " s ahead")
	}
	put("\n")
	chunk_send(.Note)
	return ""
}

@(private="file")
sync_begin :: proc "contextless" (host: string, by_user: bool) -> string {
	y := &g_sync
	to: [2]Address
	// Section 10: a server nearby first, if DHCP knows one, but not again if it did not help.
	if host == "" && g_v4.ntp != {} && !is_refused(g_v4.ntp) && y.tries % 2 == 0 {
		to[0] = g_v4.ntp
	} else {
		if !by_user && g_v4.dns == {} && g_v6.dns == {} {
			return "No name server"
		}
		if problem := host_find(host if host != "" else NTP_HOST, &to, DNS_TRIES if by_user else 2); problem != "" {
			return problem
		}
		if !by_user && to[1] != {} && y.tries / 2 % 2 == 1 { // by IPv4 if IPv6 leads nowhere, or the other way around
			to[0] = to[1]
		}
	}
	if is_refused(to[0]) {
		return "That time server wants no more questions from us"
	}
	if y.asked != 0 && to[0] == y.server && now() - y.asked < SYNC_LEAST_US {
		return "That server was asked just now. Wait 15 seconds"
	}
	if problem := route_wait(to[0]); problem != "" {
		return problem
	}
	p: Packet
	if !packet_begin(&p, to[0], PROTOCOL_UDP) {
		return "The network card is busy"
	}
	y.server, y.port, y.nonce = to[0], u16(49152 + random() % 16384), u64be(random())
	y.by_user, y.waiting = by_user && g_job.client.tunes, true // other clients are programs, and stay within a day
	// The server returns our transmit time, so we send a random number there to recognize the answer.
	(^Ntp)(raw_data(udp_begin(&p, y.port, NTP_PORT)))^ = {leap_version_mode = 4 << 3 | 3, transmit = y.nonce}
	udp_send(&p, size_of(Ntp))
	y.asked = now()
	return ""
}

@(private="file")
sync_end :: proc "contextless" (problem: string) {
	y := &g_sync
	y.waiting, y.problem = false, problem
	if problem == "" {
		y.tries, y.due = 0, now() + SYNC_NEXT_US
		return
	}
	y.due = now() + min(SYNC_RETRY_US << min(y.tries, 16), SYNC_NEXT_US) + random() % (8 * SECOND)
	y.tries += 1
}

@(private="file")
is_refused :: proc "contextless" (server: Address) -> bool {
	for refused in g_sync.refused {
		if refused == server {
			return true
		}
	}
	return false
}

// Ignores everything but the answer to our question. Section 5, items 1 to 3
sntp_in :: proc "contextless" (from: Address, port_from, port_to: u16, data: []u8) {
	y := &g_sync
	if !y.waiting || from != y.server || port_from != NTP_PORT || port_to != y.port || len(data) < size_of(Ntp) {
		return
	}
	answer := (^Ntp)(raw_data(data))^
	if answer.originate != y.nonce || answer.leap_version_mode & 0x3F != 4 << 3 | 4 { // version 4, from a server
		return
	}
	sync_end(answer_use(&answer, now()))
}

// Items 4 and 5, and our own limits. Item 4 says to refuse a leap indicator of 0, but the table above it uses 0 for good
// answers. It must mean 3, a server whose clock is not synchronized.
@(private="file")
answer_use :: proc "contextless" (answer: ^Ntp, arrived: u64) -> string {
	y := &g_sync
	if answer.stratum == 0 { // https://www.rfc-editor.org/rfc/rfc4330.html#section-8
		y.refused[y.refusals % len(y.refused)] = y.server
		y.refusals += 1
		return "The time server wants no more questions from us"
	}
	SECOND_16 :: 1 << 16
	if answer.leap_version_mode >> 6 == 3 || answer.stratum > 15 || answer.receive == 0 || answer.transmit == 0 ||
	   answer.root_delay < 0 || answer.root_delay >= SECOND_16 || answer.root_dispersion >= SECOND_16 {
		return "The time server does not know the time well"
	}
	received, sent := ntp_us(u64(answer.receive)), ntp_us(u64(answer.transmit))
	delay := i64(arrived - y.asked) - (sent - received)
	if sent < received || delay < 0 || delay > DELAY_US_MOST {
		return "The answer of the time server makes no sense, or took too long"
	}
	start := (sent + delay / 2 - i64(arrived) + SECOND / 2) / SECOND // to the nearest second
	@(static) first: i64 // the clock at the start, so that many small steps do not add up
	if first == 0 {
		first = ipc.g_start.clock.unix_start
	}
	if !y.by_user && abs(start - first) > STEP_MOST {
		return "The time server and the clock are more than a day apart. If the server is right: net sync"
	}
	step := start - ipc.g_start.clock.unix_start
	ipc.g_start.unix_start = start
	if ipc.request(.Clock) != .None {
		return "The server sent an invalid time"
	}
	if y.by_user {
		first = start
	}
	y.source, y.stratum, y.synced, y.step = y.server, answer.stratum, arrived, step
	return ""
}

// Microseconds since 1970, until 2104. https://www.rfc-editor.org/rfc/rfc4330.html#section-3
@(private="file")
ntp_us :: proc "contextless" (time: u64) -> i64 {
	seconds := i64(time >> 32) - 2_208_988_800 // from 1900 to 1970
	if time >> 63 == 0 {
		seconds += 1 << 32
	}
	return seconds * SECOND + i64((time & 0xFFFF_FFFF) * SECOND >> 32)
}

// For the command `net`
sync_status :: proc "contextless" () {
	y := &g_sync
	put("\n  clock  ")
	if y.source == {} {
		put("of this machine")
	} else {
		put("from ")
		put_address(y.source)
		put(" stratum ")
		put_number(u64(y.stratum))
		put(", ")
		put_number((now() - y.synced) / SECOND)
		put(" s ago")
	}
	if y.problem != "" {
		put("\n         ")
		put(y.problem)
	}
}
