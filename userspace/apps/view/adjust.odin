package view

import "lib:draw/image"

/*
Brightness, contrast and the negative, and going back through all that was changed. The pixels stay as the file has them:
each number of a color is looked up in a table when it is shown, copied or saved. So a state is a few numbers, and going
back loses nothing.
*/

STATES_MOST :: 64 // our choice. Of more, the oldest are forgotten
TONE_STEP   :: 5 // our choice: percent for each key

Tone :: struct {
	brightness, contrast: int, // from -100 to 100
	inverted:             bool,
}

Change :: enum u8 {
	Shape,
	Brightness,
	Contrast,
	Invert,
}

State :: struct {
	shape:  image.Shape,
	whole:  bool, // that is all of the picture: a drawing can have it in another size by then
	tone:   Tone,
	change: Change, // what led here
}

g_tone: Tone
g_levels: [256]u8 // what is shown for each number
g_plain: bool // the picture is shown without them for now, to compare
g_states: [STATES_MOST]State // the first is what they begin with
g_state: int // the one of now
g_state_count: int

// For a new picture.
states_begin :: proc "contextless" () {
	g_tone, g_plain = {}, false
	g_states[0] = {whole = true}
	g_state, g_state_count = 0, 1
	levels_make()
}

/*
Contrast turns the line around the middle, up to four times as steep, and brightness moves it, up to all the way from
black to white. Both work on the numbers of sRGB, as most such programs do.
*/
level_of :: proc "contextless" (value: int, t: Tone) -> u8 {
	steep := 100 + t.contrast * (3 if t.contrast > 0 else 1) // percent
	// In 1/200, as the middle is 127.5
	level := (2 * value - 255) * steep + 255 * 100 + 2 * 255 * t.brightness
	level = clamp((level + 100) / 200, 0, 255) if level > 0 else 0
	return u8(255 - level if t.inverted else level)
}

levels_make :: proc "contextless" () {
	for &level, value in g_levels {
		level = level_of(value, {} if g_plain else g_tone)
	}
}

// Something is different now, which can be undone. Steps of the same number count as one.
state_add :: proc "contextless" (change: Change) {
	s := State{g_shape, !is_shaped(), g_tone, change}
	is_number := change == .Brightness || change == .Contrast
	if !(is_number && g_state > 0 && g_state == g_state_count - 1 && g_states[g_state].change == change) {
		if g_state == STATES_MOST - 1 {
			copy(g_states[:], g_states[1:])
			g_state -= 1
		}
		g_state += 1
	}
	g_states[g_state] = s
	g_state_count = g_state + 1
}

undo :: proc "contextless" (way: int) {
	if g_picture.pixels == nil {
		return
	}
	next := g_state + way
	if next < 0 || next >= g_state_count {
		note_set(true, "There is nothing to undo" if way < 0 else "There is nothing to do again")
		return
	}
	g_state = next
	s := &g_states[next]
	if !s.whole {
		drawing_fix() // the shape is of that size
	}
	shape := image.shape_whole(&g_picture) if s.whole else s.shape
	if shape.width != g_shape.width || shape.height != g_shape.height {
		g_fitted = true
	}
	g_shape, g_tone, g_plain = shape, s.tone, false
	g_cutting, g_cut = false, {}
	levels_make()
}

tone_set :: proc "contextless" (t: Tone, change: Change) {
	t := t
	t.brightness, t.contrast = clamp(t.brightness, -100, 100), clamp(t.contrast, -100, 100)
	if g_picture.pixels == nil {
		return
	}
	if t != g_tone {
		g_tone = t
		slides_stop()
		state_add(change)
	}
	g_plain = false
	levels_make()
	switch change {
	case .Brightness: note_number("Brightness ", t.brightness)
	case .Contrast:   note_number("Contrast ", t.contrast)
	case .Invert:     note_set(false, "Negative" if t.inverted else "Not a negative")
	case .Shape:
	}
}

// All as the file has it, which can be undone as well.
original_set :: proc "contextless" () {
	if is_changed() {
		drawing_fix()
		g_shape, g_tone, g_plain, g_fitted = image.shape_whole(&g_picture), {}, false, true
		g_cutting, g_cut = false, {}
		levels_make()
		state_add(.Shape)
		note_set(false, "As in the file. u brings it back")
	}
}

compare_toggle :: proc "contextless" () {
	if g_tone != {} {
		g_plain = !g_plain
		levels_make()
		note_set(false, "Without the changes to its colors" if g_plain else "With them")
	}
}
