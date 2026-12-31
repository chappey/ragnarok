package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:sys"

/*
Pictures of the screen for the program that records it, and the orders for that, from keys and from other programs.
There is one such program at most, and nothing here waits for it. [doc:services/54-record#54]
*/

RECORDERS       :: 8 // our choice: programs that can give orders at the same time
RECORD_START_US :: u64(10_000_000) // our choice: in which `record` has to be there

g_capture: struct {
	shared:       ^ipc.Capture, // nil: nobody records
	id:           u32,
	region, peer: sys.Handle,
	pages:        u64,
	picks:        u32, // of its wishes to choose a part, the last that we know of
}

g_changes: u64 = 1 // how often what it can see has changed
g_pointer_changes: u64

// One that gives orders.
Recorder :: struct {
	shared:       ^ipc.Recorder, // nil: a free row
	id:           u32,
	region, peer: sys.Handle,
}

g_recorders: [RECORDERS]Recorder

g_order: struct {
	recorder: int, // whose it is, or -1 for a key
	is_out:   bool, // `record` has it
	until_us: u64, // it is not there yet, and has until then; 0: nobody has started it
}

capture_coming :: proc "contextless" (m: ^ipc.Message) {
	if g_capture.shared != nil {
		ipc.connection_drop(m)
		return
	}
	shared := ipc.connect(ipc.Capture, m)
	if shared == nil {
		ipc.connection_drop(m)
		return
	}
	g_capture = {shared, m.id, m.region, m.peer, u64(m.pages), shared.picks}
}

recorder_coming :: proc "contextless" (m: ^ipc.Message) {
	for &r in g_recorders {
		if r.shared == nil {
			r = {ipc.connect(ipc.Recorder, m), m.id, m.region, m.peer}
			if r.shared != nil {
				return
			}
			break
		}
	}
	ipc.connection_drop(m)
}

capture_left :: proc "contextless" (id: u32) {
	if g_capture.shared != nil && g_capture.id == id {
		ipc.connection_close(g_capture.shared, g_capture.pages, g_capture.region, g_capture.peer)
		g_capture = {}
		if g_order.is_out {
			order_end("record has ended", nil)
		}
		if g_snip_records {
			snip_end()
		}
	}
	for &r, i in g_recorders {
		if r.shared != nil && r.id == id {
			ipc.connection_close(r.shared, size_of(ipc.Recorder) / sys.PAGE_BYTES, r.region, r.peer)
			r = {}
			if g_order.recorder == i {
				g_order.recorder = -1
			}
		}
	}
}

// The part of the screen that is recorded.
capture_part :: proc "contextless" () -> Rect {
	p := intrinsics.volatile_load(&g_capture.shared.part)
	if p == {} {
		return g_screen
	}
	return draw.intersect(g_screen, {int(p[0]), int(p[1]), int(min(p[2], LINE_MOST)), int(min(p[3], LINE_MOST))})
}

// Something new is on the screen there.
capture_know :: proc "contextless" (r: Rect, pointer := false) {
	if g_capture.shared == nil || draw.is_empty(draw.intersect(capture_part(), r)) {
		return
	}
	if pointer {
		g_pointer_changes += 1
	} else {
		g_changes += 1
	}
}

// Gives the picture that is wished for, if there is a new one.
capture_look :: proc "contextless" () {
	c := g_capture.shared
	if c == nil {
		return
	}
	hidden := true
	id := intrinsics.volatile_load(&c.window)
	for w, i in g_windows {
		if w.shared != nil && w.id == id {
			hidden = draw.is_empty(g_rect[i])
		}
	}
	if b32(hidden) != c.hidden {
		c.hidden = b32(hidden)
		sys.event_raise(g_capture.peer)
	}
	if picks := intrinsics.atomic_load(&c.picks); picks != g_capture.picks {
		g_capture.picks = picks
		snip_begin(records = true)
	}
	wished := intrinsics.atomic_load(&c.wished)
	pointer := bool(intrinsics.volatile_load(&c.pointer))
	number := g_changes + (g_pointer_changes if pointer else 0)
	if wished == c.given || number == intrinsics.volatile_load(&c.known) {
		return
	}
	part := capture_part()
	width, height := capture_size(part, int(intrinsics.volatile_load(&c.rows_most)))
	c.at_us = ipc.now_us()
	if width * height > 0 && size_of(ipc.Capture) + width * height * size_of(u32) <= int(g_capture.pages) * sys.PAGE_BYTES {
		capture_draw(ipc.capture_pixels(c), part, width, height, pointer)
	} else {
		width, height = 0, 0
	}
	c.width, c.height, c.number = u32(width), u32(height), number
	intrinsics.atomic_store(&c.given, wished)
	sys.event_raise(g_capture.peer)
}

capture_picked :: proc "contextless" (part: Rect) {
	if c := g_capture.shared; c != nil {
		c.picked_part = {i32(part.x), i32(part.y), i32(part.w), i32(part.h)}
		intrinsics.atomic_store(&c.picked, g_capture.picks)
		sys.event_raise(g_capture.peer)
	}
}

// How large a picture of it is, with the same shape.
capture_size :: proc "contextless" (part: Rect, rows_most: int) -> (width, height: int) {
	width, height = part.w, part.h
	if rows := clamp(rows_most, 1, ipc.CAPTURE_HEIGHT); height > rows {
		width, height = max((width * rows + height / 2) / height, 1), rows
	}
	if width > ipc.CAPTURE_WIDTH {
		width, height = ipc.CAPTURE_WIDTH, max((height * ipc.CAPTURE_WIDTH + width / 2) / width, 1)
	}
	return
}

/*
Draws the part row by row, and as many of its pixels as go into one of the new picture become their mean, each counted
by how much of it lies there. The three colors are summed up in one number, 21 bits apart: a sum is at most 255 times
the pixels in a row or column.
*/
capture_draw :: proc "contextless" (to: [^]u32, part: Rect, width, height: int, pointer: bool) {
	#assert(255 * LINE_MOST + LINE_MOST / 2 < 1 << 21)
	@(static) across, down: [ipc.CAPTURE_WIDTH + 1]u64
	row := draw.Surface{&g_line[0], 0, g_screen.w, g_screen.h, part}
	line := g_line[part.x:][:part.w]
	out, need := 0, part.h // the row of the new picture, and what it still needs in parts of `height`
	down = {}
	for y in part.y ..< part.y + part.h {
		row.clip = {part.x, y, part.w, 1}
		screen_draw(row)
		if pointer {
			pointer_draw(row)
		}
		if width == part.w && height == part.h {
			sys.pixels_copy(to[(y - part.y) * width:], raw_data(line), width)
			continue
		}
		at, left := 0, part.w
		across[0] = 0
		for pixel in line {
			colors := capture_spread(pixel)
			if width < left {
				across[at] += colors * u64(width)
				left -= width
				continue
			}
			across[at] += colors * u64(left)
			at += 1
			across[at] = colors * u64(width - left)
			left += part.w - width
		}
		here := min(need, height)
		for i in 0 ..< width {
			colors := capture_spread(capture_mean(across[i], part.w))
			across[i] = colors
			down[i] += colors * u64(here)
		}
		need -= here
		if need == 0 && out < height {
			for i in 0 ..< width {
				to[out * width + i] = capture_mean(down[i], part.h)
				down[i] = across[i] * u64(height - here)
			}
			out += 1
			need = part.h - (height - here)
		}
	}
}

@(private="file")
capture_spread :: #force_inline proc "contextless" (pixel: u32) -> u64 {
	p := u64(pixel)
	return p & 0xFF | p & 0xFF00 << 13 | p & 0xFF0000 << 26
}

@(private="file")
capture_mean :: #force_inline proc "contextless" (sum: u64, of: int) -> u32 {
	half, share := u64(of) / 2, (1 << 32 + u64(of) - 1) / u64(of)
	r := ((sum >> 42 + half) * share) >> 32
	g := ((sum >> 21 & 0x1FFFFF + half) * share) >> 32
	b := ((sum & 0x1FFFFF + half) * share) >> 32
	return u32(r << 16 | g << 8 | b)
}

// -- Orders --

g_order_key: struct {
	op:     ipc.Record_Op,
	is_set: bool,
}

// By a key.
record_order :: proc "contextless" (op: ipc.Record_Op) {
	if g_capture.shared == nil {
		tell("", "record is not open", failed = true)
		return
	}
	g_order_key = {op, true}
}

// Hands on one order after another, and back what became of it.
orders_look :: proc "contextless" (now: u64) {
	c, o := g_capture.shared, &g_order
	if o.is_out {
		if intrinsics.atomic_load(&c.done) == c.ordered {
			answer := c.answer
			order_end(string(answer[:min(c.answer_count, len(answer))]), &c.status)
		}
		return
	}
	if c != nil && g_order_key.is_set {
		o.recorder, g_order_key.is_set = -1, false
		order_send(g_order_key.op, {})
		return
	}
	for &r, i in g_recorders {
		if r.shared == nil || intrinsics.atomic_load(&r.shared.turn) != .Requested {
			continue
		}
		op := intrinsics.volatile_load(&r.shared.op)
		o.recorder = i
		switch {
		case c != nil:
			o.until_us = 0
			order_send(op, r.shared.name)
			return
		case op == .Status:                    order_end("", nil)
		case op != .Start && op != .Replay_On: order_end("record is not open", nil)
		case o.until_us == 0:
			o.until_us = now + RECORD_START_US
			app_open(.Record)
		case now >= o.until_us: order_end("record did not start", nil)
		}
	}
}

// Whether `rec` or another program waits for `record` to start.
order_waits :: proc "contextless" () -> bool {
	return !g_order.is_out && g_order.until_us != 0 && g_order.recorder >= 0
}

order_send :: proc "contextless" (op: ipc.Record_Op, name: ipc.Record_Name) {
	c := g_capture.shared
	c.order, c.order_name = op, name
	c.order_name.count = min(name.count, len(name.bytes))
	g_order.is_out = true
	intrinsics.atomic_store(&c.ordered, c.done + 1)
	sys.event_raise(g_capture.peer)
}

order_end :: proc "contextless" (answer: string, status: ^ipc.Record_Status) {
	o := &g_order
	if o.recorder >= 0 {
		r := g_recorders[o.recorder]
		r.shared.status = status^ if status != nil else {}
		r.shared.answer_count = u32(copy(r.shared.answer[:], answer))
		intrinsics.atomic_store(&r.shared.turn, .Responded)
		sys.event_raise(r.peer)
	} else if answer != "" {
		tell("record", answer, failed = true)
	}
	o^ = {recorder = -1}
}