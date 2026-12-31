package net

import "base:intrinsics"
import "lib:compress/brotli"
import "lib:compress/inflate"
import "lib:ipc"
import "lib:net/h2"
import "lib:sys"

/*
What a request needs while it is served, and a stack of its own. So each is written from top to bottom as if it were
the only one, and where it has to wait, `pump` goes on with the others. They change only there, so nothing is locked.
[doc:services/04-net#4] (4.4)
*/

JOBS        :: 16 // our choice: requests at the same time. More wait for their turn
STACK_BYTES :: 64 * 1024 // our choice: over three times the 18 KiB that TLS with large sites was seen to take

Job :: struct {
	stack:      [STACK_BYTES]u8, // first, as the page in front of it is never mapped
	sp:         u64, // where it goes on; 0: free
	until:      u64, // when it goes on in any case, or 0
	client:     ^Client, // nil: a question of our own
	op:         ipc.Net_Op,
	data_count: int, // what we have put in its `data`; ours, as the client can write to the channel
	send_by:    u64, // when that goes to the client even if more could come, if it is of a page, or 0
	dropped:    bool, // nobody wants the rest of the response
	is_public:  bool, // it must not reach what is at home: place.odin
	opens:      bool, // a WebSocket to the host in `response`, and others to that host wait: socket.odin
	patience:   u64, // how long to wait for the next bytes, or 0 for SILENCE_US
	end:        u64, // when it stops to connect and to read in any case, or 0
	text:       [ipc.NET_TEXT_BYTES_MOST]u8, // our copy, as the client can still write there
	text_count: int,
	echo:       Echo,
	request:    Request,
	response:   Response,
	body:       Body,
	problem:    [128]u8,
	decoder:    inflate.Decoder, // of the page
	unpacker:   brotli.Decoder, // or this one
	ring:       [brotli.RING_LEAST]u8, // for it, as long as that is enough
	more:       []u8, // and then this
	tls:        Tls,
	ring_h2:    [h2.WINDOW_BYTES]u8, // what has come for its stream: session.odin
}

g_jobs: [JOBS]^Job // nil: not needed so far
g_job: ^Job // the one that runs
g_tls: ^Tls // that of the job, or of the session whose connection is looked at
g_sp: u64 // of the loop that runs them
g_again: bool // something changed that a job may be waiting for

// Begins one, or not if there is no room now.
job_start :: proc "contextless" (client: ^Client, op: ipc.Net_Op) -> bool {
	for &j in g_jobs {
		if j != nil && j.sp != 0 {
			continue
		}
		if j == nil {
			j = (^Job)(pages_new(size_of(Job)))
			if j == nil {
				return false
			}
		}
		j.client, j.op, j.until, j.data_count, j.dropped, j.is_public, j.opens, j.patience, j.end, j.send_by = client, op, 0, 0, false, false, false, 0, 0, 0
		j.echo = {}
		j.text_count = 0
		if client != nil {
			client.job = j
			c := client.channel
			j.text_count = copy(j.text[:], c.text[:min(intrinsics.volatile_load(&c.text_count), ipc.NET_TEXT_BYTES_MOST)])
			j.is_public = bool(intrinsics.volatile_load(&c.public_only))
			request_take(j, c)
		}
		// As after a call: 8 bytes off a multiple of 16, and 32 of the caller above that. Microsoft x64
		top := uintptr(&j.stack) + STACK_BYTES - 64
		(^proc "c" () -> !)(top)^ = job_main
		j.sp = u64(top)
		return true
	}
	return false
}

// Memory with zeros in it, or nil if there is none left. For what is large and few, as there is no heap.
pages_new :: proc "contextless" (bytes: u64) -> rawptr {
	region, error := sys.region_new((bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
	if error != .None {
		return nil
	}
	defer sys.handle_close(region) // the mapping keeps it
	at, wrong := sys.region_map(region, {.Read, .Write})
	return at if wrong == .None else nil
}

// Gives it back.
pages_drop :: proc "contextless" (at: rawptr, bytes: u64) {
	sys.region_unmap(at, (bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
}

jobs_busy :: proc "contextless" () -> bool {
	for j in g_jobs {
		if j != nil && j.sp != 0 {
			return true
		}
	}
	return false
}

job_main :: proc "c" () -> ! {
	for {
		request_serve()
		connections_drop(g_job)
		if c := g_job.client; c != nil {
			c.job = nil
			if c.gone {
				client_close(c)
			}
		}
		g_again = true // somebody may want the place, or what it held
		j := g_job
		j.sp = 0
		left: u64
		sys.stack_switch(&left, g_sp) // and never back
	}
}

// Goes on with each until it waits again. Returns when the first of them wants to go on in any case.
jobs_run :: proc "contextless" () -> (due: u64) {
	for j in g_jobs {
		if j == nil || j.sp == 0 {
			continue
		}
		g_job, g_tls = j, &j.tls
		sys.stack_switch(&g_sp, j.sp)
		g_job, g_tls = nil, nil
		if j.sp != 0 {
			due = sooner(due, j.until)
		}
	}
	return
}

// Lets the others go on until something has happened, or it is `until`. Look at everything after it.
pump :: proc "contextless" (until: u64) {
	j := g_job
	j.until = until
	sys.stack_switch(&j.sp, g_sp)
}

// The earlier of two times, of which 0 is never.
sooner :: proc "contextless" (a, b: u64) -> u64 {
	return a if b == 0 || (a != 0 && a < b) else b
}
