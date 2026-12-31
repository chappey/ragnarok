#+vet !unused-procedures
/*
The parts of a window, drawn anew for each picture: a call both draws a part and says what the user did
with it. The caller owns the Context and all state, and nothing allocates. Services 19
*/
// [doc:services/19#19]
package ui

import "base:intrinsics"
import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:text/utf8"
import "lib:ui/keys"
import "lib:ui/theme"

SPOTS_MOST  :: 64 // our choice: parts that look different with the pointer on them
FIELD_BYTES :: 765 // as long as the name of a file

Context :: struct {
	surface:            draw.Surface, // with the clip of now
	text:               ^font.Renderer,
	using input:        Input,
	kept:               Input, // for the dialog, while what is behind it is drawn
	down:               bool, // the left button
	held:               bool, // it is down on a slider, so every move of the pointer counts
	// A press is for what the window showed when it was made. Events are counted as in ipc.Events
	pressed_event:      u64,
	shown_event:        u64, // the first one after the last picture was shown
	asks:               bool, // there is a dialog in this picture
	asked:              bool, // and in the last one
	asked_event:        u64, // the first one after that began or ended
	// Where the last picture can change with the pointer
	spots:              [SPOTS_MOST]Spot,
	spot_count:         int,
}

// What the user did since the last picture.
Input :: struct {
	pointer:           [2]int, // outside of everything if it is not known
	pressed_at:        [2]int,
	pressed, released: bool,
	wheel:             int, // lines up
}

@(private)
Spot :: struct {
	rect:   draw.Rect,
	height: int, // of each of its rows
}

// Takes in an event. True if a new picture could look different. Draw after each Button, or a second
// click could replace the first.
event :: proc "contextless" (c: ^Context, e: ipc.Event) -> bool {
	#partial switch e.kind {
	case .Motion:
		was := spot_at(c)
		c.pointer = {int(e.x), int(e.y)}
		return spot_at(c) != was || c.held
	case .Button:
		if e.code != 1 {
			return false
		}
		c.pointer = {int(e.x), int(e.y)}
		if e.down {
			c.pressed, c.pressed_at = true, c.pointer
			c.pressed_event = ipc.g_window.events.popped - 1 if ipc.g_window != nil else 0
		} else {
			c.released = c.down
		}
		c.down = e.down
	case .Wheel: c.wheel += int(e.y)
	case .Blur:  c.pointer, c.down = {-1, -1}, false
	case .Key:   return e.down
	}
	return true
}

begin :: proc "contextless" (c: ^Context, surface: draw.Surface, text: ^font.Renderer) {
	c.surface, c.text = surface, text
	c.spot_count, c.held = 0, false
	c.kept, c.asks = c.input, false
	press_keep(c, !c.asked)
}

// Call it once the picture is shown: the window may get clicks until then, and they are for the one before.
end :: proc "contextless" (c: ^Context) {
	c.pressed, c.released, c.wheel = false, false, 0
	if ipc.g_window != nil { // the window manager has none
		c.shown_event = intrinsics.atomic_load(&ipc.g_window.events.pushed)
	}
	// More memory for the window counts from 0 again.
	c.asked_event = c.shown_event if c.asks != c.asked else min(c.asked_event, c.shown_event)
	c.asked = c.asks
}

// Forgets the press if it was for something else: for the list, say, and now there is a dialog on top of it.
@(private)
press_keep :: proc "contextless" (c: ^Context, same: bool) {
	if !same || c.pressed_event < c.asked_event {
		c.pressed, c.released, c.pressed_at = false, false, -1
	}
}

@(private)
spot_add :: proc "contextless" (c: ^Context, r: draw.Rect, height: int) {
	if c.spot_count < len(c.spots) {
		c.spots[c.spot_count] = {draw.intersect(r, c.surface.clip), max(height, 1)}
		c.spot_count += 1
	}
}

// The part under the pointer and the row in it; the same numbers mean the same look.
@(private)
spot_at :: proc "contextless" (c: ^Context) -> [2]int {
	for spot, i in c.spots[:c.spot_count] {
		if draw.contains(spot.rect, c.pointer) {
			return {i, (c.pointer.y - spot.rect.y) / spot.height}
		}
	}
	return -1
}

// -- Places --

line_height :: proc "contextless" (c: ^Context) -> int {
	return c.text.height + theme.GAP_IN
}

// Takes a line off the top of an area.
line_take :: proc "contextless" (c: ^Context, area: ^draw.Rect) -> draw.Rect {
	return draw.split_top(area, line_height(c))
}

// The pixels that so many characters take.
columns :: proc "contextless" (c: ^Context, count: int) -> int {
	return count * c.text.width
}

// A box with a border and round corners. Returns the area inside.
panel :: proc "contextless" (c: ^Context, r: draw.Rect, ground := theme.BG, border := theme.BORDER) -> draw.Rect {
	draw.rounded_box(c.surface, r, theme.RADIUS, 1, ground, border)
	return draw.inset(r, theme.PADDING)
}

// The last line of an area, on a ground of its own. Returns the area inside.
status_bar :: proc "contextless" (c: ^Context, area: ^draw.Rect) -> draw.Rect {
	r := draw.split_bottom(area, line_height(c) + theme.GAP_IN)
	draw.split_bottom(area, theme.GAP_OUT)
	draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.SURFACE, theme.BORDER_LO)
	return {r.x + theme.PADDING, r.y, max(r.w - 2 * theme.PADDING, 0), r.h}
}

// -- Parts --

// True once the left button has been let go over a place where it also went down.
clicked :: proc "contextless" (c: ^Context, r: draw.Rect) -> bool {
	return c.released && draw.contains(r, c.pointer) && draw.contains(r, c.pressed_at)
}

// Something to click. One that is `on` stands for what is chosen now.
button :: proc "contextless" (c: ^Context, r: draw.Rect, text: string, on := false, color := theme.FG) -> bool {
	place := button_ground(c, r, on)
	label(c, place, text, theme.ON_ACCENT if on else color, .Center)
	return clicked(c, r)
}

// What a button looks like without anything on it, and where that goes: it sinks by a pixel while it is pressed.
@(private)
button_ground :: proc "contextless" (c: ^Context, r: draw.Rect, on: bool) -> draw.Rect {
	spot_add(c, r, r.h)
	over := draw.contains(r, c.pointer)
	held := over && c.down && draw.contains(r, c.pressed_at)
	switch {
	case on:   draw.rounded_rect(c.surface, r, theme.RADIUS, theme.ACCENT)
	case held: draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.SELECTED, theme.ACCENT)
	case over: draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.HOVER, theme.BORDER_HI)
	}
	return draw.intersect({r.x, r.y + 1, r.w, r.h}, r) if held else r
}

// As much of the width in color as `part` is of `whole`.
meter :: proc "contextless" (c: ^Context, r: draw.Rect, part, whole: u64, color: u32) {
	draw.rounded_rect(c.surface, r, r.h / 2, theme.BORDER)
	filled := r
	filled.w = int(min(part, whole) * u64(max(r.w, 0)) / max(whole, 1))
	draw.rounded_rect(draw.clipped(c.surface, filled), r, r.h / 2, color)
}

Slide :: enum {
	None,
	Held, // the button is still down
	Done,
}

// A meter that the pointer can set, by a click or by pulling. It shows and returns `part`, or where the
// pointer is meanwhile.
slider :: proc "contextless" (c: ^Context, r: draw.Rect, part, whole: u64, color := theme.ACCENT) -> (value: u64, slide: Slide) {
	value = part
	if (c.pressed || c.down || c.released) && r.w > 0 && draw.contains(r, c.pressed_at) {
		value = u64(clamp(c.pointer.x - r.x, 0, r.w)) * whole / u64(r.w)
		slide = .Done if c.released else .Held
		c.held = c.down
	}
	spot_add(c, r, r.h)
	HEIGHT :: theme.GAP_IN
	meter(c, draw.intersect({r.x, r.y + (r.h - HEIGHT) / 2, r.w, HEIGHT}, r), value, whole, color)
	KNOB :: 3 * theme.GAP_IN
	x := int(min(value, whole) * u64(max(r.w - KNOB, 0)) / max(whole, 1))
	bright := slide == .Held || draw.contains(r, c.pointer)
	draw.rounded_rect(draw.clipped(c.surface, r), {r.x + x, r.y + (r.h - KNOB) / 2, KNOB, KNOB}, KNOB / 2, theme.FG_HI if bright else color)
	return
}

// A line that is being typed. The cursor stays in sight, and the end too if there is room for both.
text_input :: proc "contextless" (c: ^Context, r: draw.Rect, prompt: string, f: ^Field, color := theme.ACCENT) {
	rest := r
	label_next(c, &rest, prompt, color)
	rest.w -= c.text.width // for the cursor
	first := field_first(f, rest.w / c.text.width)
	text := field_text(f)
	at := rest.x + columns(c, text_columns(text[:field_at(f)]) - first)
	if first > 0 {
		label_next(c, &rest, "…", theme.MUTED)
		at += columns(c, 1)
	}
	for _ in 0 ..< first {
		text = text[character_end(text, 0):]
	}
	label(c, rest, text, theme.FG_HI)
	draw.fill(draw.clipped(c.surface, r), {at, r.y + (r.h - c.text.height) / 2, theme.BORDER_SIZE, c.text.height}, theme.FG_HI)
}

// To put another text in, use field_set, which moves the cursor to its end. Emptying it by `count` alone is fine.
Field :: struct {
	bytes: [FIELD_BYTES]u8,
	count: int,
	after: int, // bytes behind the cursor. A larger number than there are is the start
}

field_text :: proc "contextless" (f: ^Field) -> string {
	return string(f.bytes[:f.count])
}

// The byte that the cursor is in front of.
field_at :: proc "contextless" (f: ^Field) -> int {
	return max(f.count - f.after, 0)
}

// The characters that text_input leaves out at the start, with a … in their place, if it has so many columns.
field_first :: proc "contextless" (f: ^Field, room: int) -> int {
	CONTEXT :: 4 // our choice: columns to the left of the cursor, once it has left the end
	text := field_text(f)
	count, at := text_columns(text), text_columns(text[:field_at(f)])
	if count <= room {
		return 0
	}
	first := min(count - max(room - 1, 0), max(at - min(CONTEXT, max(room - 1, 0)), 0))
	return 0 if first <= 1 && at <= room else first
}

// As much of a text as there is room for, up to a whole character.
field_set :: proc "contextless" (f: ^Field, text: string) {
	f.count, f.after = 0, 0
	for at := 0; at < len(text); {
		end := character_end(text, at)
		field_put(f, text[at:end]) or_break
		at = end
	}
}

// Puts a text in front of the cursor: all of it, or nothing and false if there is no room.
field_put :: proc "contextless" (f: ^Field, text: string) -> bool {
	at := field_at(f)
	if f.count + len(text) > len(f.bytes) {
		return false
	}
	copy(f.bytes[at + len(text):], f.bytes[at:f.count])
	copy(f.bytes[at:], text)
	f.count += len(text)
	f.after = f.count - at - len(text)
	return true
}

// Puts text from the clipboard in front of the cursor, as many whole characters as there is room for. What cannot be seen
// becomes one space, and nothing at the end: a line that was copied often has its own end with it.
field_paste :: proc "contextless" (f: ^Field, text: []u8, lines := false) {
	gap := false
	for c in string(text) {
		if c < ' ' && !(lines && c == '\n') || c == 0x7F || c == 0xFFFD {
			gap = true
			continue
		}
		if gap && f.count > 0 && !field_put(f, " ") {
			return
		}
		gap = false
		bytes, count := utf8.encode_rune(c)
		if !field_put(f, string(bytes[:count])) {
			return
		}
	}
}

// Types into it, with the keys of readline as in lib:terminal/line. False if the key does nothing there. Nothing can be selected
// in it, so Ctrl+C and Ctrl+X take all of it. What Ctrl+V asks for comes as a Paste, for field_paste.
field_key :: proc "contextless" (f: ^Field, key: keys.Key) -> bool {
	text, at := field_text(f), field_at(f)
	switch key {
	case keys.CONTROL | 'v', keys.CONTROL | 'c', keys.CONTROL | 'x':
		if !ipc.g_window_clipboard {
			return false
		}
		if key == keys.CONTROL | 'v' {
			ipc.clip_request()
		} else if f.count > 0 {
			ipc.clip_copy(f.bytes[:f.count])
			f.count = 0 if key == keys.CONTROL | 'x' else f.count
		}
	case keys.CONTROL | 'a', keys.HOME:             f.after = f.count
	case keys.CONTROL | 'e', keys.END:              f.after = 0
	case keys.CONTROL | 'b', keys.LEFT:             f.after = f.count - character_start(text, at)
	case keys.CONTROL | 'f', keys.RIGHT:            f.after = f.count - character_end(text, at)
	case keys.ALT | 'b', keys.CONTROL | keys.LEFT:  f.after = f.count - word_start(text, at)
	case keys.ALT | 'f', keys.CONTROL | keys.RIGHT: f.after = f.count - word_end(text, at)
	case keys.BACKSPACE, keys.CONTROL | 'h':        field_cut(f, character_start(text, at), at)
	case keys.DELETE, keys.CONTROL | 'd':           field_cut(f, at, character_end(text, at))
	case keys.CONTROL | 'k':                        field_cut(f, at, f.count)
	case keys.CONTROL | 'u':                        field_cut(f, 0, at)
	case keys.ALT | 'd':                            field_cut(f, at, word_end(text, at))
	case keys.CONTROL | 'w', keys.ALT | keys.BACKSPACE, keys.CONTROL | keys.BACKSPACE:
		field_cut(f, word_start(text, at), at)
	case ' ' ..= '~':
		c := [1]u8{u8(key)}
		field_put(f, string(c[:]))
	case: return false
	}
	return true
}

// The cursor is then where the bytes were.
@(private)
field_cut :: proc "contextless" (f: ^Field, from, to: int) {
	copy(f.bytes[from:], f.bytes[to:f.count])
	f.count -= to - from
	f.after = f.count - from
}

// Where the character of UTF-8 in front of `at` begins.
@(private)
character_start :: proc "contextless" (text: string, at: int) -> int {
	at := at
	at = max(at - 1, 0)
	for at > 0 && text[at] & 0xC0 == 0x80 {
		at -= 1
	}
	return at
}

// Where the character at `at` ends.
@(private)
character_end :: proc "contextless" (text: string, at: int) -> int {
	at := at
	at = min(at + 1, len(text))
	for at < len(text) && text[at] & 0xC0 == 0x80 {
		at += 1
	}
	return at
}

// Words end at spaces and at the ends of lines, as in lib:terminal/line.
@(private)
word_start :: proc "contextless" (text: string, at: int) -> int {
	at := at
	for at > 0 && text[at - 1] <= ' ' {
		at -= 1
	}
	for at > 0 && text[at - 1] > ' ' {
		at -= 1
	}
	return at
}

@(private)
word_end :: proc "contextless" (text: string, at: int) -> int {
	at := at
	for at < len(text) && text[at] <= ' ' {
		at += 1
	}
	for at < len(text) && text[at] > ' ' {
		at += 1
	}
	return at
}
