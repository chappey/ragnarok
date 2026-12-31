package browse

import "lib:draw/image"
import "lib:ipc"

/*
GIFs that move. Each frame is drawn over those before it, so what is needed for that stays in memory for as long as the
picture is in sight, up to half of what a picture may take while it is unpacked. [doc:services/65-browse#65] (65.27)
*/

@(private = "file")
MOVING_MOST  :: 8 // our choice: at once
@(private = "file")
DELAY_LEAST  :: 20 // our choice: a file that asks for less than so many ms means no time at all,
@(private = "file")
DELAY_MS     :: 100 // and gets this, as in other browsers

@(private = "file")
Moving :: struct {
	key:     Key, // of its Resource. A serial of 0: it is free
	memory:  []u8,
	d:       ^image.Gif_Decoder,
	data:    []u8,
	picture: image.Picture,
	saved:   []u8,
	due_us:  u64, // when the next frame comes
	left:    int, // how often it begins anew, or -1 for always
	sight:   u32, // g_sight when it was last painted
}

@(private = "file")
g_moving: [MOVING_MOST]Moving
@(private = "file")
g_wanted: Key // one in sight that could move
g_sight: u32 // counts the pictures of the page
g_sight_ok: bool // the last one was seen
g_held_bytes: int // of g_unpack_most: what these have, and a form with files

// A new picture of the window begins.
moving_begin :: proc "contextless" () {
	g_sight += 1
}

// It is painted now.
moving_seen :: proc "contextless" (k: Key) {
	for &m in g_moving {
		if m.key == k {
			m.sight = g_sight
			return
		}
	}
	g_wanted = k
}

@(private = "file")
drop :: proc "contextless" (m: ^Moving) {
	if m.memory != nil {
		g_held_bytes -= len(m.memory)
		ipc.memory_free(raw_data(m.memory), len(m.memory))
	}
	m^ = {}
}

// Makes room for something else. They stay as they are now, and begin anew once there is room again.
moving_drop_all :: proc "contextless" () {
	for &m in g_moving {
		drop(&m)
	}
}

moving_drop :: proc "contextless" (k: Key) {
	for &m in g_moving {
		if m.key == k {
			drop(&m)
		}
	}
}

// What is left for a picture that is being unpacked
unpack_room :: proc "contextless" () -> int {
	return max(g_unpack_most - g_held_bytes, 0)
}

@(private = "file")
open :: proc "contextless" (k: Key) {
	r := resource_of(k)
	if r == nil || !r.moves || r.state != .Done {
		return
	}
	free: ^Moving
	for &m in g_moving {
		if m.key == k {
			return
		}
		if m.key.serial != 0 && m.sight != g_sight {
			drop(&m)
		}
		free = &m if m.key.serial == 0 else free
	}
	if free == nil {
		return
	}
	data := resource_bytes(r)
	head, error := image.gif_header(data)
	if error != .None || {head.width, head.height} != r.whole {
		r.moves = false
		return
	}
	pixels := head.width * head.height
	decoder := (size_of(image.Gif_Decoder) + 15) / 16 * 16
	need := decoder + len(data) + pixels * 4
	saved := pixels * 4 // for what a frame covers and gives back
	most := g_unpack_most / 2 - g_held_bytes
	if need + saved > most {
		saved = 0
	}
	if need > most {
		r.moves = g_held_bytes > 0 // or there never will be room for it
		return
	}
	need += saved
	m := free
	at := memory_try(need)
	if at == nil { // it stands still
		r.moves = false
		return
	}
	m.memory = at[:need]
	g_held_bytes += need
	m.d = (^image.Gif_Decoder)(raw_data(m.memory))
	m.data = m.memory[decoder:][:len(data)]
	copy(m.data, data)
	m.key, m.sight, m.left = k, g_sight, times_of(m.data)
	m.picture, _ = image.gif_open(m.d, m.data)
	m.picture.pixels = ([^]u8)(&m.memory[decoder + len(data)])
	m.picture.alpha = m.picture.pixels[pixels * 3:]
	m.saved = m.memory[need - saved:]
	step, ok := image.gif_next(m.d, &m.picture, 0xFFFFFF, m.saved)
	if !ok || m.d.at >= len(m.data) || m.data[m.d.at] == 0x3B { // the end of the file: there is only this one
		r.moves = false
		drop(m)
		return
	}
	frame_put(r, m, 0, head.height)
	m.due_us = ipc.now_us() + delay_of(step)
}

@(private = "file")
delay_of :: proc "contextless" (step: image.Gif_Step) -> u64 {
	return u64(step.delay_ms if step.delay_ms >= DELAY_LEAST else DELAY_MS) * 1000
}

// How often a file wants to begin anew: not at all, unless it says so in a block in front of the first frame that GIF89a
// leaves to applications, in section 26, and that all browsers know.
@(private = "file")
times_of :: proc "contextless" (data: []u8) -> int {
	NAME :: "NETSCAPE2.0\x03\x01"
	for at in 13 ..< min(len(data) - len(NAME) - 2, 4096) {
		if data[at] == 'N' && string(data[at:][:len(NAME)]) == NAME {
			times := int(data[at + len(NAME)]) | int(data[at + len(NAME) + 1]) << 8
			return times if times > 0 else -1
		}
	}
	return 0
}

// Shows the next frames of those in sight that are due. True if something looks different now.
moving_step :: proc "contextless" (now: u64) -> (news: bool) {
	if !g_sight_ok {
		return
	}
	if g_wanted != {} {
		open(g_wanted)
		g_wanted = {}
	}
	for &m in g_moving {
		if m.key.serial == 0 {
			continue
		}
		r := resource_of(m.key)
		if r == nil {
			drop(&m)
			continue
		}
		if m.sight != g_sight || now < m.due_us {
			continue
		}
		step, ok := image.gif_next(m.d, &m.picture, 0xFFFFFF, m.saved)
		if !ok && m.left != 0 && m.d.count > 1 {
			m.left -= 1 if m.left > 0 else 0
			image.gif_open(m.d, m.data)
			step, ok = image.gif_next(m.d, &m.picture, 0xFFFFFF, m.saved)
		}
		if !ok { // it stays at its last frame
			r.moves = false
			drop(&m)
			continue
		}
		frame_put(r, &m, step.top, step.height)
		m.due_us = ipc.now_us() + delay_of(step)
		news = true
	}
	return
}

// When the next one is due, or 0
moving_due :: proc "contextless" () -> (due: u64) {
	if !g_sight_ok {
		return
	}
	if g_wanted != {} {
		return 1
	}
	for &m in g_moving {
		if m.key.serial != 0 && m.sight == g_sight {
			due = m.due_us if due == 0 else min(due, m.due_us)
		}
	}
	return
}

// Puts the rows that changed where the page takes its pictures from.
@(private = "file")
frame_put :: proc "contextless" (r: ^Resource, m: ^Moving, top, count: int) {
	from, to := top, top + count
	if r.size.x == 0 { // it had to make room for others
		if !shrink_begin(r, m.picture.width, m.picture.height) {
			return
		}
		from, to = 0, m.picture.height
	}
	shrink_rows(r, &m.picture, from, to)
}
