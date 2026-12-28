package record

import "base:intrinsics"
import "lib:draw"
import "lib:draw/image"
import "lib:ipc"
import "lib:sys"

/*
Pictures of the screen. The window manager gives one for each wish, and only once something has changed: a screen on
which nothing moves costs nothing. Each is encoded at once and kept in a ring, from which both kinds of files are
written.
*/

FRAMES_MOST    :: 4096 // our choice: more than a minute of the most pictures a second
RING_BYTES     :: 16 << 20 // our choice
JPEG_BYTES     :: 4 << 20 // our choice: one picture. A larger one is left out
PREVIEW_US     :: u64(100_000) // our choice: between two pictures that only the window shows

Frame :: struct {
	at_us: u64,
	at:    int, // in the ring, without a break
	size:  int,
}

g_capture: ^ipc.Capture
g_capture_peer: sys.Handle
g_wished_us: u64 // when the last wish was made
g_preview := true
g_shown: ipc.Buffer // the last picture, for the window
g_shown_size: [2]int
g_picks: u32

g_encoder: image.Jpeg_Encoder
g_memory: struct {
	bytes:  [^]u8, // nil: nothing is kept
	jpeg:   [^]u8,
	sounds: [^]i16,
}
g_frame: [FRAMES_MOST]Frame // by their numbers, which only rise
g_frame_first, g_frame_end: u64
g_fill: int // where in the ring the next one goes
g_size: [2]int // of all of them
g_lost: u64

// Wishes for something else from now on.
screen_wish_set :: proc "contextless" () {
	c := g_capture
	c.rows_most, c.pointer = u32(g_options.capture.rows_most), b32(g_options.capture.pointer)
	c.known = 0
	sys.event_raise(g_capture_peer)
}

keeping :: proc "contextless" () -> bool {
	return g_memory.bytes != nil
}

keeping_begin :: proc "contextless" () {
	if keeping() {
		return
	}
	g_memory = {ipc.memory_new(RING_BYTES), ipc.memory_new(JPEG_BYTES), ([^]i16)(ipc.memory_new(SOUNDS_MOST * size_of(i16)))}
	g_frame_first, g_frame_end, g_fill, g_size, g_lost = 0, 0, 0, {}, 0
}

// Gives the memory back once nobody needs it.
keeping_end :: proc "contextless" () {
	if g_replaying || g_recording.active || g_replay.active || !keeping() {
		return
	}
	ipc.memory_free(g_memory.bytes, RING_BYTES)
	ipc.memory_free(g_memory.jpeg, JPEG_BYTES)
	ipc.memory_free(([^]u8)(g_memory.sounds), SOUNDS_MOST * size_of(i16))
	g_memory = {}
	g_frame_first, g_frame_end = 0, 0
}

// Between two pictures. The window alone needs only a few.
screen_pause_us :: proc "contextless" () -> u64 {
	fast := 1_000_000 / u64(g_options.capture.fps)
	return fast if keeping() else max(fast, PREVIEW_US)
}

screen_wanted :: proc "contextless" () -> bool {
	return keeping() || (g_preview && !g_capture.hidden)
}

// When there is something to do here, if nobody wakes us before.
screen_due_us :: proc "contextless" () -> u64 {
	waits := g_capture.wished != intrinsics.atomic_load(&g_capture.given)
	return max(u64) if waits || !screen_wanted() else g_wished_us + screen_pause_us()
}

// Takes the picture that is there, and wishes for the next when it is time. True if the window has to show it.
screen_step :: proc "contextless" (now: u64) -> (shows: bool) {
	c := g_capture
	@(static) taken: u32
	given := intrinsics.atomic_load(&c.given)
	if given == c.wished && given != taken {
		taken = given
		c.known = c.number
		size := [2]int{int(c.width), int(c.height)}
		if size.x > 0 && size.x <= ipc.CAPTURE_WIDTH && size.y > 0 && size.y <= ipc.CAPTURE_HEIGHT {
			if keeping() {
				frame_keep(size, c.at_us)
			}
			if g_preview && !c.hidden {
				ipc.buffer_fit(&g_shown, size.x * size.y)
				sys.pixels_copy(g_shown.pixels, ipc.capture_pixels(c), size.x * size.y)
				g_shown_size, shows = size, true
			}
		}
	}
	if given == c.wished && screen_wanted() && now >= g_wished_us + screen_pause_us() {
		g_wished_us = now
		intrinsics.atomic_store(&c.wished, c.wished + 1)
		sys.event_raise(g_capture_peer)
	}
	return
}

frame_keep :: proc "contextless" (size: [2]int, at_us: u64) {
	if size != g_size {
		if g_recording.active && g_recording.is_placed {
			recording_stop()
			g_message = "The recording ended, as the picture has another size now"
		}
		if g_recording.active && g_recording.is_placed || g_replay.active {
			return // they need what is there
		}
		g_frame_first = g_frame_end
		g_fill, g_size = 0, size
	}
	pixels := ipc.capture_pixels(g_capture)[:size.x * size.y]
	bytes, ok := image.jpeg_encode_bgra(&g_encoder, pixels, size.x, size.x, size.y, g_options.capture.quality, g_memory.jpeg[:JPEG_BYTES])
	if !ok || !ring_room(bytes) {
		g_lost += 1
		return
	}
	copy(g_memory.bytes[g_fill:RING_BYTES], g_memory.jpeg[:bytes])
	g_frame[g_frame_end % FRAMES_MOST] = {at_us, g_fill, bytes}
	g_frame_end += 1
	g_fill += bytes
	// What is older than anybody can ask for. The one that was on the screen at that time stays.
	oldest := at_us - min(at_us, u64(g_options.capture.replay_s) * 1_000_000)
	for g_frame_first + 1 < min(g_frame_end, frames_needed()) && g_frame[(g_frame_first + 1) % FRAMES_MOST].at_us <= oldest {
		g_frame_first += 1
	}
}

// The first one that is still to be written.
frames_needed :: proc "contextless" () -> u64 {
	needed := g_frame_end
	for w in ([2]^Writer{&g_recording, &g_replay}) {
		if w.active && w.is_placed {
			needed = min(needed, w.frame)
		}
	}
	return needed
}

// Makes room at g_fill by giving up the oldest. False if those are still needed.
ring_room :: proc "contextless" (bytes: int) -> bool {
	at := g_fill if g_fill + bytes <= RING_BYTES else 0
	needed := frames_needed()
	for g_frame_first < g_frame_end {
		f := g_frame[g_frame_first % FRAMES_MOST]
		passed := at < g_fill && f.at >= g_fill // it is in the end of the ring, which is left out now
		if !passed && (f.at >= at + bytes || f.at + f.size <= at) && g_frame_end - g_frame_first < FRAMES_MOST {
			break
		}
		if g_frame_first >= needed {
			return false
		}
		g_frame_first += 1
	}
	g_fill = at
	return true
}

kept_bytes :: proc "contextless" () -> (bytes: u64) {
	for i in g_frame_first ..< g_frame_end {
		bytes += u64(g_frame[i % FRAMES_MOST].size)
	}
	return
}

// Pictures of the last second. None is made of a screen on which nothing moves.
frames_lately :: proc "contextless" (now: u64) -> (count: u64) {
	for count < g_frame_end - g_frame_first && g_frame[(g_frame_end - 1 - count) % FRAMES_MOST].at_us + 1_000_000 > now {
		count += 1
	}
	return
}

buffered_us :: proc "contextless" (now: u64) -> u64 {
	if !g_replaying || g_frame_first == g_frame_end {
		return 0
	}
	return min(now - g_frame[g_frame_first % FRAMES_MOST].at_us, u64(g_options.capture.replay_s) * 1_000_000)
}

// -- Which part of the screen --

part_locked :: proc "contextless" () -> bool {
	if keeping() {
		g_message = "Stop the recording and the replay buffer first"
	}
	return keeping()
}

part_set :: proc "contextless" (part: [4]i32) {
	if !part_locked() {
		g_capture.part = part
		screen_wish_set()
	}
}

part_pick :: proc "contextless" () {
	if !part_locked() {
		g_picks += 1
		intrinsics.atomic_store(&g_capture.picks, g_picks)
		sys.event_raise(g_capture_peer)
	}
}

// Whether the user has chosen one, or none.
part_look :: proc "contextless" () -> bool {
	@(static) seen: u32
	picked := intrinsics.atomic_load(&g_capture.picked)
	if picked == seen {
		return false
	}
	seen = picked
	if part := g_capture.picked_part; !draw.is_empty({int(part[0]), int(part[1]), int(part[2]), int(part[3])}) {
		part_set(part)
	}
	return true
}

pointer_toggle :: proc "contextless" () {
	g_options.capture.pointer = !g_options.capture.pointer
	options_save()
}