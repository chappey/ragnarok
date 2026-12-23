#+vet !unused-procedures
/*
The parts of a window, drawn anew for each picture: a call both draws a part and says what the user did
with it. The caller owns the Context and all state, and nothing allocates. Services 19
*/
package ui

import "base:intrinsics"
import "lib:draw"
import "lib:font"
import "lib:ipc"
import "lib:keys"
import "lib:theme"

SPOTS_MOST  :: 64 // our choice: parts that look different with the pointer on them
CLIPS_MOST  :: 8 // our choice
FIELD_BYTES :: 255 // as long as the name of a file

Context :: struct {
	surface:            draw.Surface, // with the clip of now
	text:               ^font.Renderer,
	clips:              [CLIPS_MOST]draw.Rect, // those to come back to
	clip_count:         int,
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
	c.clip_count, c.spot_count, c.held = 0, 0, false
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

// From here on nothing is drawn outside of `r`, until clip_pop. Not more than CLIPS_MOST deep.
clip_push :: proc "contextless" (c: ^Context, r: draw.Rect) {
	c.clips[c.clip_count] = c.surface.clip
	c.clip_count += 1
	c.surface = draw.clipped(c.surface, r)
}

clip_pop :: proc "contextless" (c: ^Context) {
	c.clip_count -= 1
	c.surface.clip = c.clips[c.clip_count]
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
	draw.rounded_rect(c.surface, r, theme.RADIUS, border)
	draw.rounded_rect(c.surface, draw.inset(r, 1), theme.RADIUS - 1, ground)
	return draw.inset(r, theme.PADDING)
}

// The last line of an area, on a ground of its own. Returns the area inside.
status_bar :: proc "contextless" (c: ^Context, area: ^draw.Rect) -> draw.Rect {
	r := draw.split_bottom(area, line_height(c) + theme.GAP_IN)
	draw.split_bottom(area, theme.GAP_OUT)
	draw.rounded_rect(c.surface, r, theme.RADIUS, theme.SURFACE)
	return {r.x + theme.PADDING, r.y, max(r.w - 2 * theme.PADDING, 0), r.h}
}

// -- Parts --

// True once the left button has been let go over a place where it also went down.
clicked :: proc "contextless" (c: ^Context, r: draw.Rect) -> bool {
	return c.released && draw.contains(r, c.pointer) && draw.contains(r, c.pressed_at)
}

// Something to click. One that is `on` stands for what is chosen now.
button :: proc "contextless" (c: ^Context, r: draw.Rect, text: string, on := false, color := theme.FG) -> bool {
	spot_add(c, r, r.h)
	over := draw.contains(r, c.pointer)
	color := color
	if on {
		draw.rounded_rect(c.surface, r, theme.RADIUS, theme.ACCENT)
		color = theme.WHITE
	} else if over {
		held := c.down && draw.contains(r, c.pressed_at)
		draw.rounded_rect(c.surface, r, theme.RADIUS, theme.SELECTED if held else theme.BORDER)
	}
	label(c, r, text, color, .Center)
	return clicked(c, r)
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
	HEIGHT :: theme.GAP_IN
	bar := draw.Rect{r.x, r.y + (r.h - HEIGHT) / 2, r.w, HEIGHT}
	meter(c, bar, value, whole, color)
	KNOB :: 3 * theme.GAP_IN
	x := int(min(value, whole) * u64(max(r.w - KNOB, 0)) / max(whole, 1))
	draw.rounded_rect(c.surface, {r.x + x, r.y + (r.h - KNOB) / 2, KNOB, KNOB}, KNOB / 2, theme.FG_HI if slide == .Held else color)
	return
}

// A line that is being typed. Its end stays in sight.
text_input :: proc "contextless" (c: ^Context, r: draw.Rect, prompt: string, f: ^Field, color := theme.ACCENT) {
	rest := r
	label_next(c, &rest, prompt, color)
	rest.w -= c.text.width // for the cursor
	x := label(c, rest, field_text(f), theme.FG_HI, .Tail)
	draw.fill(c.surface, {x, r.y + (r.h - c.text.height) / 2, theme.BORDER_SIZE, c.text.height}, theme.FG_HI)
}

Field :: struct {
	bytes: [FIELD_BYTES]u8,
	count: int,
}

field_text :: proc "contextless" (f: ^Field) -> string {
	return string(f.bytes[:f.count])
}

// Types into it. False if the key does nothing there.
field_key :: proc "contextless" (f: ^Field, key: keys.Key) -> bool {
	switch key {
	case keys.BACKSPACE:
		for f.count > 0 { // a whole character of UTF-8, not only its last byte
			f.count -= 1
			if f.bytes[f.count] & 0xC0 != 0x80 {
				break
			}
		}
	case keys.CONTROL | 'u': f.count = 0
	case ' ' ..= '~':
		if f.count < len(f.bytes) {
			f.bytes[f.count] = u8(key)
			f.count += 1
		}
	case: return false
	}
	return true
}
