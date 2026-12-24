package net

import "base:intrinsics"
import "lib:fmt"
import "lib:h2"
import "lib:ipc"
import "lib:sys"
import "lib:url"

/*
HTTP/2: one connection to a server that all jobs share, each with a stream of its own. What comes in is taken by
sessions_run, outside of any job, which never waits, and hands each part to its stream. A job only looks at its own.
Services 4.21, https://www.rfc-editor.org/rfc/rfc9113.html
*/

SESSIONS_MOST :: 12 // our choice: as many as there are idle connections of HTTP/1.1
SESSION_TRIES :: 3 // our choice: how often a request that no server has looked at is sent
HEARD_US_MOST :: 5 * SECOND // our choice: how long ago a server was heard that gets what must not be sent twice
PLAIN_MOST    :: 32 // our choice
PLAIN_US      :: 600 * SECOND // our choice: how long we remember that a server has no HTTP/2
REPLY_BYTES   :: 1024 // our choice: more than TLS says by itself for one record
#assert(h2.REPLY_BYTES_MOST > RECORD_BYTES_MOST + 1024)
// The longest header has to fit: stream_open wants twice its fields, and we add less than 256 bytes to those.
#assert(2 * (ipc.NET_HEAD_BYTES_MOST + 256) + url.BYTES_MOST + NAME_BYTES_MOST + 512 < h2.OUT_BYTES - h2.REPLY_BYTES_MOST)
#assert(h2.STREAMS_MOST == JOBS)

Session :: struct {
	state:   enum u8 {
		Free,
		Opening, // a job connects, and others who want the same server wait for that
		Open,
		Over, // but jobs still look at what they had there
	},
	server:  Server,
	claims:  u32, // how often it was taken for a server
	c:       ^Connection, // nil once it is over
	users:   int, // jobs
	used:    bool, // for a request before this one
	heard:   u64, // when something came in
	until:   u64, // when it ends if nobody uses it
	problem: string, // why it is over
	said:    [64]u8, // room for that
	tls:     Tls,
	h2:      h2.Connection,
}

g_sessions: [SESSIONS_MOST]^Session // nil: not needed so far
g_plain: [PLAIN_MOST]struct { // servers that only have HTTP/1.1
	server: Server,
	until:  u64,
}

plain_find :: proc "contextless" (server: ^Server) -> bool {
	for &p in g_plain {
		if now() < p.until && server_same(&p.server, server) {
			return true
		}
	}
	return false
}

plain_add :: proc "contextless" (server: ^Server) {
	row := &g_plain[0]
	for &p in g_plain {
		if p.until < row.until {
			row = &p
		}
	}
	row.server, row.until = server^, now() + PLAIN_US
}

// The session for a server, or nil. If another job is connecting to it, that is waited for, but only once: if it did not
// work, all go on by themselves, or each would wait for a dead server in turn. What must not be sent `twice` only goes
// over one that was heard just now, as an older one may be dead without our knowing it.
session_find :: proc "contextless" (server: ^Server, twice: bool) -> ^Session {
	waited := false
	search: for !client_is_gone() {
		for s in g_sessions {
			if s == nil || s.state != .Opening && s.state != .Open || !server_same(&s.server, server) {
				continue
			}
			if s.state == .Opening {
				if waited {
					continue
				}
				for claim := s.claims; s.state == .Opening && s.claims == claim && !client_is_gone(); {
					pump(0)
				}
				waited = true
				continue search
			}
			if s.h2.leaving {
				continue
			}
			from, _, ok := route(s.c.to)
			if !ok || from != s.c.from { // we are in another network now
				session_end(s, "The network has changed")
				continue
			}
			if !twice && now() - s.heard > HEARD_US_MOST {
				s.h2.leaving = true
				continue
			}
			return s
		}
		break
	}
	return nil
}

// A row for a connection that this job is about to make, which it has to begin or release. Nil if it is to be HTTP/1.1.
session_claim :: proc "contextless" (server: ^Server) -> ^Session {
	if !server.secure || plain_find(server) {
		return nil
	}
	row: ^^Session
	for &s in g_sessions {
		if s != nil && s.state == .Free {
			row = &s
			break
		}
		if s == nil && row == nil {
			row = &s
		}
	}
	if row == nil {
		s := session_oldest()
		if s == nil {
			return nil
		}
		session_end(s, "")
		return session_claim(server)
	}
	if row^ == nil {
		region, error := sys.region_new((size_of(Session) + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
		if error != .None {
			return nil
		}
		defer sys.handle_close(region) // the mapping keeps it
		at, wrong := sys.region_map(region, {.Read, .Write})
		if wrong != .None {
			return nil
		}
		row^ = (^Session)(at)
	}
	s := row^
	s.state, s.server, s.c, s.users, s.used, s.problem = .Opening, server^, nil, 0, false, ""
	s.claims += 1
	return s
}

session_release :: proc "contextless" (s: ^Session) {
	if s != nil && s.state == .Opening {
		s.state = .Free
		g_again = true // whoever waits for it has to connect by itself
	}
}

// Takes over the connection that this job has made secure, and is for the server whose certificate that was.
session_begin :: proc "contextless" (s: ^Session, c: ^Connection) {
	ours := g_tls
	g_tls = &s.tls
	defer g_tls = ours
	s.server = ours.server
	tls_again(c, &s.server)
	s.tls.live, s.tls.steady = ours.live, true
	intrinsics.mem_zero_volatile(&ours.live, size_of(Live))
	c.job = nil
	s.c, s.state, s.heard, s.until = c, .Open, now(), now() + IDLE_US
	h2.begin(&s.h2)
	g_again = true
}

// The one that nobody has used for the longest, or nil
session_oldest :: proc "contextless" () -> (oldest: ^Session) {
	for s in g_sessions {
		if s != nil && s.state == .Open && s.users == 0 && (oldest == nil || s.until < oldest.until) {
			oldest = s
		}
	}
	return
}

// Drops the one that waits for the longest, if there is any, as its connection is wanted.
session_yield :: proc "contextless" () -> bool {
	s := session_oldest()
	if s == nil {
		return false
	}
	c := s.c
	session_end(s, "")
	tcp_abort(c)
	return true
}

// Closes the connection. The row stays for as long as a job looks at it.
session_end :: proc "contextless" (s: ^Session, problem: string) {
	if s.c != nil {
		h2.goodbye(&s.h2)
		session_flush(s)
		ours := g_tls
		g_tls = &s.tls
		if s.c.state == .Open && OUT_BYTES - s.c.out_count >= REPLY_BYTES {
			tls_close()
		}
		g_tls = ours
		tcp_close(s.c)
		s.c = nil
		intrinsics.mem_zero_volatile(&s.tls.live, size_of(Live))
	}
	s.problem = problem
	s.state = .Over if s.users > 0 else .Free
	g_again = true
}

// Hands on all that has come in, and ends what is over. Runs in the main loop, where nothing can wait.
sessions_run :: proc "contextless" () -> (due: u64) {
	for s in g_sessions {
		if s == nil || s.state != .Open {
			continue
		}
		session_flush(s) // first, as what waits there can keep us from taking more in
		session_receive(s)
		session_flush(s)
		problem := s.tls.problem
		switch {
		case s.h2.failed && s.h2.code != .None:
			session_end(s, h2.code_text(s.said[:], s.h2.code))
		case problem != "" || s.tls.over:
			session_end(s, problem if problem != "" else ENDED)
		case s.c.state != .Open:
			session_end(s, s.c.problem if s.c.problem != "" else ENDED)
		case s.c.peer_finished && !session_has_record(s):
			session_end(s, ENDED)
		case s.users == 0 && (s.h2.leaving || now() >= s.until):
			session_end(s, "")
		case s.users == 0:
			due = sooner(due, s.until)
		}
	}
	return
}

@(private="file")
ENDED :: "The server ended the connection"

// Whether a whole record is there, so that reading it does not have to wait. One that is too long is its reader's problem.
@(private="file")
session_has_record :: proc "contextless" (s: ^Session) -> bool {
	c := s.c
	if c.in_count < 5 {
		return false
	}
	high, low := c.in_bytes[(c.in_first + 3) % IN_BYTES], c.in_bytes[(c.in_first + 4) % IN_BYTES]
	length := u32(high) << 8 | u32(low)
	return length > SEALED_BYTES_MOST || c.in_count >= 5 + length
}

@(private="file")
session_receive :: proc "contextless" (s: ^Session) {
	ours := g_tls
	g_tls = &s.tls
	defer g_tls = ours
	t := &s.tls
	took := false
	// What TLS or HTTP/2 has to say to it needs room, and if there is none the server has to wait. What came before a
	// connection broke still counts, as it does for HTTP/1.1.
	for session_has_record(s) && !s.h2.failed && (s.c.state != .Open || OUT_BYTES - s.c.out_count >= REPLY_BYTES) && h2.can_receive(&s.h2) {
		took = true
		if !tls_record_take() {
			break
		}
		h2.receive(&s.h2, t.record[t.at:t.count])
		t.at = t.count
	}
	if took {
		s.heard = now()
		tcp_acks_send() // the window may have opened again, and nothing else might come that says so
	}
}

// Sends what waits, as much as the connection has room for. The rest goes from sessions_run.
session_flush :: proc "contextless" (s: ^Session) {
	SEAL_BYTES :: 22 // record_seal
	ours := g_tls
	g_tls = &s.tls
	defer g_tls = ours
	for s.c != nil && s.c.state == .Open && s.h2.out_count > 0 {
		room := int(OUT_BYTES - s.c.out_count) - SEAL_BYTES
		count := min(s.h2.out_count, RECORD_BYTES_MOST)
		if room < min(count, REPLY_BYTES) {
			return
		}
		count = min(count, room)
		if !tls_write(s.h2.out[:count]) {
			return
		}
		h2.out_taken(&s.h2, count)
	}
}

// One request and its response, over a stream of its own. `again` if the server has not even looked at it.
session_exchange :: proc "contextless" (s: ^Session, r: ^Response, to: url.Url, address: string, notes, twice: bool) -> (problem, leads: string, status: u64, again: bool) {
	old := s.used
	s.users += 1
	s.used = true
	r.heard, r.stays, r.read = false, false, false
	defer {
		if r.stream != nil {
			h2.stream_close(&s.h2, r.stream)
			session_flush(s)
		}
		r.stream, r.session = nil, nil
		s.users -= 1
		s.until = now() + IDLE_US
		if s.users == 0 && s.state == .Over {
			s.state = .Free
		}
		g_again = true // there may be room for another
	}

	request := request_make(r, to)
	end := now() + SILENCE_US
	for {
		if s.state != .Open || s.h2.leaving {
			return s.problem if s.problem != "" else ENDED, "", 0, true
		}
		r.stream = h2.stream_open(&s.h2, request, r.head[:], g_job.ring_h2[:])
		if r.stream != nil {
			break
		}
		if client_is_gone() {
			return GONE, "", 0, false
		}
		if now() >= end {
			return "The server takes no more requests", "", 0, false
		}
		pump(end)
	}
	r.session = s
	g_kept.shared += 1
	session_flush(s)
	if problem = body_send(r); problem != "" || g_job.dropped {
		return
	}
	problem, leads, status = response_read(r, address, notes)
	if problem != "" && !r.heard && !g_job.dropped && !client_is_gone() {
		again = r.stream.untouched || old && twice && s.state != .Open
		if r.stream.code == .Http_1_1_Required { // https://www.rfc-editor.org/rfc/rfc9113.html#section-7
			plain_add(&s.server)
			s.h2.leaving = true // or the next try would come here again
			again = twice || r.stream.untouched
		}
		again &&= !g_job.request.sent_more
	}
	return
}

// What HTTP/2 says in place of the first line and `Host`. All of it lies in `out`.
@(private="file")
request_make :: proc "contextless" (r: ^Response, to: url.Url) -> (q: h2.Request) {
	@(static, rodata) METHODS := [ipc.Http_Method]string{.Get = "GET", .Head = "HEAD", .Post = "POST", .Put = "PUT"}
	count := 0
	authority_put(r, &count, to)
	q.authority = string(r.out[:count])
	start := count
	if to.path == "" || to.path[0] != '/' {
		out_put(r, &count, "/")
	}
	out_put(r, &count, to.path)
	q.path = string(r.out[start:count])
	start = count
	fields_put(r, &count)
	q.fields = string(r.out[start:count])
	q.method = METHODS[g_job.request.method]
	q.ends = g_job.request.body_bytes == 0
	return
}

// Lets the others go on until something has come for this stream. False, with a problem, if it will not.
@(private="file")
stream_wait :: proc "contextless" (r: ^Response, end: u64) -> (problem: string) {
	s := r.session
	switch {
	case client_is_gone():
		return GONE
	case r.stream.reset || s.state != .Open:
		return stream_why(r)
	case now() >= end:
		if now() - s.heard >= SILENCE_US && s.state == .Open { // so nobody else has to find that out
			session_end(s, SILENT)
		}
		return SILENT
	}
	pump(end)
	return ""
}

@(private="file")
SILENT :: "The host has gone silent"

// Why a stream is over
stream_why :: proc "contextless" (r: ^Response) -> string {
	if r.stream.reset {
		return h2.code_text(r.line[:], r.stream.code)
	}
	return r.session.problem if r.session.problem != "" else ENDED
}

// Sends a part of the body. It ends early if the server does not want the rest.
stream_body_send :: proc "contextless" (r: ^Response, data: []u8, last: bool) {
	rest := data
	end := now() + SILENCE_US
	for !r.stream.sent_all && stream_wants_more(r) {
		n := h2.stream_write(&r.session.h2, r.stream, rest, last)
		session_flush(r.session)
		if n > 0 {
			rest = rest[n:]
			end = now() + SILENCE_US
		}
		if len(rest) == 0 && (!last || r.stream.sent_all) || stream_wait(r, end) != "" {
			return
		}
	}
}

stream_wants_more :: proc "contextless" (r: ^Response) -> bool {
	return r.session.state == .Open && !r.stream.reset && r.stream.status == 0
}

// Waits for the header, whose fields are in `head` then, one in each line.
stream_head_read :: proc "contextless" (r: ^Response) -> (head: Head, problem: string) {
	head.length = -1
	end := now() + SILENCE_US
	for r.stream.status == 0 {
		if problem = stream_wait(r, end); problem != "" {
			return
		}
	}
	r.heard = true
	head.status = u64(r.stream.status)
	head.reason = fmt.bprintf(g_job.problem[:], "The server says %i", r.stream.status)
	r.head_count = r.stream.head_count
	for rest := string(r.head[:r.head_count]); rest != "" && problem == ""; {
		end := find(rest, '\n')
		problem = field_in(r, &head, rest[:end])
		rest = rest[end + 1:]
	}
	return
}

// The next part of the page, which stays until the next call. Empty at its end.
stream_next :: proc "contextless" (r: ^Response) -> []u8 {
	b := &g_job.body
	end := now() + (g_job.patience if g_job.patience > 0 else SILENCE_US)
	for !b.ended {
		n := h2.stream_read(&r.session.h2, r.stream, r.bytes[:])
		session_flush(r.session) // it can have made room without any data: padding
		if n > 0 {
			b.left -= i64(n)
			if b.left < 0 { // https://www.rfc-editor.org/rfc/rfc9113.html#section-8.1.1
				b.ended = true
				b.problem = TOO_LARGE if b.to_end else BROKEN
				return nil
			}
			return r.bytes[:n]
		}
		if r.stream.ended {
			b.ended = true
			if !b.to_end && b.left > 0 {
				b.problem = "The connection ended before the page did"
			}
			break
		}
		if problem := stream_wait(r, end); problem != "" {
			b.ended, b.problem = true, problem
		}
	}
	return nil
}
