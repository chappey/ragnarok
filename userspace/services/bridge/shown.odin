package bridge

import "base:intrinsics"
import "lib:encoding/json"
import "lib:ipc"
import "lib:sys"

// What a window shows as text, and where. It is what a screenshot shows, without having to read a picture.
// [doc:services/24-bridge#24] (24.15)

SHOWN_US :: u64(5_000_000) // our choice: a program that draws no text by lib:draw/font, or is busy, does not answer

g_shown: ipc.Clip // our copy, as the window manager could write there again

text :: proc "contextless" (params: []json.Value) -> bool {
	if g_remote == nil {
		return refuse("There is no screen")
	}
	id := u64(0)
	if params[0].kind == .None {
		state := ipc.desktop_read(g_desktop)
		for w in state.windows[:state.count] {
			id = u64(w.id) if w.focused else id
		}
		if id == 0 {
			return refuse("No window has the keys, so it needs an id")
		}
	} else {
		ok: bool
		if id, ok = json.number_read(params[0]); !ok || id == 0 || id > u64(max(u32)) {
			return refuse("id is the number of a window")
		}
	}
	s := &g_remote.shown
	wish := shown_wish(u32(id))
	for end := ipc.now_us() + SHOWN_US; intrinsics.atomic_load(&s.told) != wish; {
		if ipc.now_us() >= end || g_remote == nil {
			shown_wish(0)
			return refuse("The program does not tell what it shows: it is busy, or it draws in its own way")
		}
		wait(end)
	}
	switch s.state {
	case .Told:
	case .Not_There: return refuse("There is no such window")
	case .Not_Seen:  return refuse("That window is not to be seen now: it is minimized or on another workspace, or the screen is locked")
	case:            return refuse("The window manager makes no sense")
	}
	g_shown.count = u32(copy(g_shown.bytes[:], s.text.bytes[:min(s.text.count, ipc.CLIP_BYTES_MOST)]))
	rest := g_shown.bytes[:g_shown.count]
	w := &g_out
	result_begin()
	number_put("id", id)
	bool_put("cut", bool(s.cut))
	json.name(w, "pieces")
	json.array_begin(w)
	for {
		piece, said := piece_next(&rest) or_break
		json.object_begin(w)
		text_put("text", said)
		bool_put("new_line", bool(piece.new_line))
		number_put("x", u64(max(piece.x, 0)))
		number_put("y", u64(max(piece.y, 0)))
		number_put("width", u64(piece.width))
		number_put("height", u64(piece.height))
		json.object_end(w)
	}
	json.array_end(w)
	return true
}

shown_wish :: proc "contextless" (id: u32) -> (wish: u32) {
	s := &g_remote.shown
	s.window = id
	wish = s.wishes + 1
	intrinsics.atomic_store(&s.wishes, wish)
	sys.event_raise(g_remote_peer)
	return
}

// A program has written them, so nothing in there has to be true.
piece_next :: proc "contextless" (rest: ^[]u8) -> (piece: ipc.Shown_Piece, said: string, ok: bool) {
	HEAD :: size_of(ipc.Shown_Piece)
	if len(rest) < HEAD {
		return
	}
	copy(([^]u8)(&piece)[:HEAD], rest^)
	if int(piece.count) > len(rest) - HEAD {
		return
	}
	said = string(rest[HEAD:][:piece.count])
	rest^ = rest[HEAD + int(piece.count):]
	return piece, said, true
}