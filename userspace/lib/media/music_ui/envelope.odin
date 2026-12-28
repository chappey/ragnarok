#+vet !unused-procedures
package music_ui

import "lib:draw"
import "lib:math"
import "lib:media/synth"
import "lib:ui"
import "lib:ui/theme"

/*
Both envelopes of a patch as curves with points that can be pulled: how fast it begins, how fast it falls and to where, and
how fast it ends. Short times have more room, as on the sliders.
*/

ENVELOPE_LINES :: 6

@(private="file")
Point :: enum {
	Attack,
	Decay, // and up and down for the sustain
	Release,
}

@(private="file")
Envelope :: struct {
	title:  string,
	params: [Point]synth.Param,
	level:  synth.Param,
	ends:   bool, // it has a release
}

@(private="file", rodata)
g_envelopes := [2]Envelope {
	{"Loudness", {.Attack = .Attack, .Decay = .Decay, .Release = .Release}, .Sustain, true},
	{"Filter and tone", {.Attack = .Tone_Attack, .Decay = .Tone_Decay, .Release = .Tone_Decay}, .Tone_Sustain, false},
}

// Which point is pulled, since the press that was there
@(private="file")
g_pulled: struct {
	at:    [2]int,
	point: Point,
}

// Side by side, or one above the other if there is no room for that. True if a point was moved.
envelopes_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, p: ^synth.Patch) -> (changed: bool) {
	height := ENVELOPE_LINES * ui.line_height(c)
	columns := 2 if area.w >= ui.columns(c, 64) else 1
	width := (area.w - (columns - 1) * theme.GAP_OUT) / columns
	band: draw.Rect
	for &e, i in g_envelopes {
		if i % columns == 0 {
			band = draw.split_top(area, height)
			draw.split_top(area, theme.GAP_OUT)
		}
		changed |= envelope_draw(c, draw.split_left(&band, width), &e, p)
		draw.split_left(&band, theme.GAP_OUT)
	}
	return
}

@(private="file")
envelope_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, e: ^Envelope, p: ^synth.Patch) -> (changed: bool) {
	inner := ui.panel(c, r, theme.SURFACE)
	ui.label(c, ui.line_take(c, &inner), e.title, theme.MUTED_HI)
	points := len(Point) if e.ends else len(Point) - 1
	hold := inner.w / 10 // between the last fall and the end
	span := (inner.w - hold) / points
	if span < 8 || inner.h < 16 {
		return
	}
	bottom := inner.y + inner.h - 1

	if (c.pressed || c.down || c.released) && draw.contains(r, c.pressed_at) {
		at := places(p, e, inner, span, hold)
		if c.pressed || g_pulled.at != c.pressed_at {
			g_pulled = {at = c.pressed_at}
			nearest := max(int)
			for point in Point {
				far := c.pressed_at - at[point]
				if distance := far.x * far.x + far.y * far.y; int(point) < points && distance < nearest {
					g_pulled.point, nearest = point, distance
				}
			}
		}
		before, start := p.values, inner.x
		switch g_pulled.point {
		case .Attack:
		case .Decay:
			start = at[.Attack].x
			synth.param_set(p, e.level, i32(100 * clamp(bottom - c.pointer.y, 0, inner.h - 1) / (inner.h - 1)))
		case .Release: start = at[.Decay].x + hold
		}
		param := e.params[g_pulled.point]
		info := synth.param_info(param)
		part := f32(clamp(c.pointer.x - start, 0, span)) / f32(span)
		synth.param_set(p, param, info.low + i32(part * part * part * f32(info.high - info.low) + 0.5))
		changed = p.values != before
		c.held = c.down
	}

	at := places(p, e, inner, span, hold)
	low := at[.Decay].y
	last := at[.Decay] + {hold, 0}
	line_thick(c.surface, {inner.x, bottom}, at[.Attack])
	line_thick(c.surface, at[.Attack], at[.Decay])
	line_thick(c.surface, {at[.Decay].x, low}, last)
	if e.ends {
		line_thick(c.surface, last, at[.Release])
	}
	for point in Point {
		if int(point) >= points {
			break
		}
		SIZE :: 3 * theme.GAP_IN
		knob := draw.Rect{at[point].x - SIZE / 2, clamp(at[point].y - SIZE / 2, inner.y, bottom - SIZE + 1), SIZE, SIZE}
		is_pulled := c.down && g_pulled.at == c.pressed_at && g_pulled.point == point && draw.contains(r, c.pressed_at)
		draw.rounded_rect(c.surface, knob, SIZE / 2, theme.FG_HI if is_pulled || draw.contains(knob, c.pointer) else theme.ACCENT)
	}
	return
}

@(private="file")
places :: proc "contextless" (p: ^synth.Patch, e: ^Envelope, r: draw.Rect, span, hold: int) -> (at: [Point][2]int) {
	x := r.x
	for point in Point {
		info := synth.param_info(e.params[point])
		x += int(math.cbrt(f32(p.values[e.params[point]] - info.low) / f32(info.high - info.low)) * f32(span) + 0.5)
		at[point].x = x
		x += hold if point == .Decay else 0
	}
	at[.Attack].y = r.y
	at[.Decay].y = r.y + r.h - 1 - int(p.values[e.level]) * (r.h - 1) / 100
	at[.Release].y = r.y + r.h - 1
	return
}

@(private="file")
line_thick :: proc "contextless" (to: draw.Surface, a, b: [2]int) {
	draw.line(to, a, b, theme.ACCENT)
	draw.line(to, a - {0, 1}, b - {0, 1}, theme.ACCENT)
}
