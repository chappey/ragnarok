#+vet !unused-procedures
package music_ui

import "lib:draw"
import "lib:math"
import "lib:media/synth"
import "lib:ui"
import "lib:ui/theme"

// The parameters in groups, as they are shown
@(private="file")
Group :: struct {
	title:  string,
	params: []synth.Param,
}

@(private="file", rodata)
g_groups := [?]Group {
	{"Waves", {.Wave_A, .Wave_B, .Mix, .Tune, .Fine, .Width, .Bend, .Octave}},
	{"Loudness", {.Attack, .Decay, .Sustain, .Release, .Volume, .Pan, .Solo, .Glide}},
	{"Filter and tone", {.Filter, .Cutoff, .Resonance, .Sweep, .Follow, .Tone_Attack, .Tone_Decay, .Tone_Sustain}},
	{"Movement and room", {.Drop, .Drop_Time, .Vibrato, .Vibrato_Rate, .Chorus, .Echo, .Room}},
}

@(private="file")
GROUP_LINES :: 9 // of the longest, with its title

// Sliders for all that makes up the patch, in as many columns as fit. True if one of them was moved.
knobs_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, p: ^synth.Patch) -> (changed: bool) {
	line := ui.line_height(c)
	columns := clamp(area.w / ui.columns(c, 32), 1, len(g_groups))
	columns = 2 if columns == 3 else columns
	width := (area.w - (columns - 1) * 2 * theme.GAP_OUT) / columns
	seen := c.surface.clip
	for first := 0; first < len(g_groups); first += columns {
		band := draw.split_top(area, GROUP_LINES * line)
		for &g in g_groups[first:min(first + columns, len(g_groups))] {
			r := draw.split_left(&band, width)
			draw.split_left(&band, 2 * theme.GAP_OUT)
			ui.label(c, ui.line_take(c, &r), g.title, theme.MUTED_HI)
			for param in g.params {
				if row := ui.line_take(c, &r); row.y < seen.y + seen.h && row.y + row.h > seen.y {
					changed |= param_draw(c, row, p, param)
				}
			}
		}
	}
	return
}

@(private="file")
SLIDER_STEPS :: 1000

@(private="file")
param_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, p: ^synth.Patch, param: synth.Param) -> bool {
	rest, info := r, synth.param_info(param)
	heard := param_heard(p, param)
	ui.label(c, draw.split_left(&rest, ui.columns(c, 12)), info.label, theme.FG if heard else theme.MUTED)
	text: [24]u8
	ui.label(c, draw.split_right(&rest, ui.columns(c, 9)), synth.param_text(p, param, text[:]), theme.FG_HI if heard else theme.MUTED, .Right)
	draw.split_right(&rest, theme.GAP_OUT)
	span := f32(info.high - info.low)
	part := f32(p.values[param] - info.low) / span
	if info.curved {
		part = math.cbrt(part)
	}
	value, slide := ui.slider(c, rest, u64(part * SLIDER_STEPS + 0.5), SLIDER_STEPS, theme.ACCENT if heard else theme.MUTED)
	if slide == .None {
		return false
	}
	part = f32(value) / SLIDER_STEPS
	if info.curved {
		part = part * part * part
	}
	before := p.values[param]
	synth.param_set(p, param, info.low + i32(part * span + 0.5))
	return p.values[param] != before
}

// Whether turning it changes anything, with the others as they are.
@(private="file")
param_heard :: proc "contextless" (p: ^synth.Patch, param: synth.Param) -> bool {
	v := &p.values
	bends := v[.Bend] > 0 && synth.Wave(v[.Wave_A]) == .Sine
	#partial switch param {
	case .Wave_B:       return v[.Mix] > 0
	case .Tune, .Fine:  return v[.Mix] > 0 || bends
	case .Width:        return synth.Wave(v[.Wave_A]) == .Pulse && !bends || v[.Mix] > 0 && synth.Wave(v[.Wave_B]) == .Pulse
	case .Bend:         return synth.Wave(v[.Wave_A]) == .Sine
	case .Cutoff, .Resonance, .Sweep, .Follow: return synth.Filter(v[.Filter]) != .Off
	case .Tone_Attack, .Tone_Decay, .Tone_Sustain: return bends || v[.Sweep] != 0 && synth.Filter(v[.Filter]) != .Off
	case .Drop_Time:    return v[.Drop] != 0
	case .Vibrato_Rate: return v[.Vibrato] != 0
	}
	return true
}

// -- A part of a window that may be higher than there is room --

Scroll :: struct {
	at:     int, // pixels that are above what is seen
	needed: int, // the height of all of it, as it was the last time
	area:   draw.Rect,
	// as they were before
	surface:             draw.Surface,
	pointer, pressed_at: [2]int,
}

@(private="file")
AWAY :: [2]int{-1 << 20, -1 << 20}

// Where to draw. What is left of it goes to scroll_end.
scroll_begin :: proc "contextless" (c: ^ui.Context, s: ^Scroll, area: draw.Rect) -> draw.Rect {
	rest := area
	if s.needed > area.h {
		if draw.contains(area, c.pointer) {
			s.at -= c.wheel * 3 * ui.line_height(c)
		}
		draw.split_right(&rest, theme.GAP_IN)
		ui.scrollbar(c, draw.split_right(&rest, theme.GAP_IN), s.at, area.h, s.needed)
		draw.split_right(&rest, theme.GAP_IN)
	}
	s.at = clamp(s.at, 0, max(s.needed - area.h, 0))

	// What is hidden is not under the pointer. Pulling a slider goes on outside.
	s.area, s.surface, s.pointer, s.pressed_at = area, c.surface, c.pointer, c.pressed_at
	pulls := (c.down || c.released) && draw.contains(area, c.pressed_at)
	if !draw.contains(area, c.pointer) && !pulls {
		c.pointer = AWAY
	}
	if !draw.contains(area, c.pressed_at) {
		c.pressed_at = AWAY
	}
	c.surface = draw.clipped(c.surface, area)
	return {rest.x, rest.y - s.at, rest.w, 1 << 20}
}

scroll_end :: proc "contextless" (c: ^ui.Context, s: ^Scroll, left: draw.Rect) {
	s.needed = left.y - (s.area.y - s.at)
	c.surface, c.pointer, c.pressed_at = s.surface, s.pointer, s.pressed_at
}

// -- Buttons --

// A button that has a border also while nobody points at it.
key_button :: proc "contextless" (c: ^ui.Context, r: draw.Rect, text: string, on := false, color := theme.FG) -> bool {
	draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.SURFACE, theme.BORDER)
	return ui.button(c, r, text, on, color)
}

// Places things side by side in rows as wide as the area.
Flow :: struct {
	row, rest: draw.Rect,
}

flow_next :: proc "contextless" (c: ^ui.Context, f: ^Flow, area: ^draw.Rect, width: int) -> draw.Rect {
	if f.row.w == 0 || f.rest.w < width {
		if f.row.w != 0 {
			draw.split_top(area, theme.GAP_IN)
		}
		f.row = draw.split_top(area, ui.line_height(c) + theme.GAP_IN)
		f.rest = f.row
	}
	r := draw.split_left(&f.rest, width)
	draw.split_left(&f.rest, theme.GAP_IN)
	return r
}
