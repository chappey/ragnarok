package synth_app

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:math"
import "lib:synth"
import "lib:theme"
import "lib:ui"

/*
From top to bottom: the sound and what it looks like, the sounds to choose from, how to play them, the loops, all that makes
up the sound, and the piano.
*/

// The parameters in groups, as they are shown
Group :: struct {
	title:  string,
	params: []synth.Param,
}

@(rodata)
g_groups := [?]Group {
	{"Waves", {.Wave_A, .Wave_B, .Mix, .Tune, .Fine, .Width, .Bend, .Octave}},
	{"Loudness", {.Attack, .Decay, .Sustain, .Release, .Volume, .Pan, .Solo, .Glide}},
	{"Filter and tone", {.Filter, .Cutoff, .Resonance, .Sweep, .Follow, .Tone_Attack, .Tone_Decay, .Tone_Sustain}},
	{"Movement and room", {.Drop, .Drop_Time, .Vibrato, .Vibrato_Rate, .Chorus, .Echo, .Room}},
}
GROUP_LINES :: 9 // of the longest, with its title

g_piano: draw.Rect // where it was drawn last
g_scroll: int // pixels of the middle that are above what is seen

view_draw :: proc "contextless" () {
	c := &g_ui
	if !app.frame_begin(c) {
		return
	}
	defer app.frame_end(c)
	if g_question != .None {
		ui.dialog_begin(c)
	}
	area := draw.inset(c.surface.clip, theme.PADDING)
	status_draw(c, &area)
	line := ui.line_height(c)
	g_piano = draw.split_bottom(&area, clamp(area.h / 6, 2 * line, 6 * line))
	draw.split_bottom(&area, theme.GAP_OUT)
	sound_draw(c, draw.split_top(&area, 3 * line + 2 * theme.PADDING))
	draw.split_top(&area, theme.GAP_OUT)
	middle_draw(c, area)
	piano_draw(c)

	if g_question != .None {
		answer_take(ui.dialog(c, "Lose what is not saved?", file_name(), "Lose it (y)"))
	}
	ipc.window_title("synth" if !g_file_is_there && !g_changed else title_text())
}

title_text :: proc "contextless" () -> string {
	@(static) title: ui.Phrase
	title = {}
	ui.phrase_add(&title, file_name(), " [+]" if g_changed else "")
	return ui.phrase_text(&title)
}

// All between the sound and the piano. A low window shows a part of it, and the wheel moves that.
middle_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	@(static) needed: int // the height of all of it, as it was the last time
	rest := area
	if needed > area.h {
		if draw.contains(area, c.pointer) {
			g_scroll -= c.wheel * 3 * ui.line_height(c)
		}
		draw.split_right(&rest, theme.GAP_IN)
		ui.scrollbar(c, draw.split_right(&rest, theme.GAP_IN), g_scroll, area.h, needed)
		draw.split_right(&rest, theme.GAP_IN)
	}
	g_scroll = clamp(g_scroll, 0, max(needed - area.h, 0))

	// What is hidden is not under the pointer. Pulling a slider goes on outside.
	surface, pointer, pressed_at := c.surface, c.pointer, c.pressed_at
	pulls := (c.down || c.released) && draw.contains(area, pressed_at)
	if !draw.contains(area, pointer) && !pulls {
		c.pointer = AWAY
	}
	if !draw.contains(area, pressed_at) {
		c.pressed_at = AWAY
	}
	c.surface = draw.clipped(surface, area)
	all := draw.Rect{rest.x, rest.y - g_scroll, rest.w, 1 << 20}
	top := all.y
	patches_draw(c, &all)
	app.g_meanwhile()
	tools_draw(c, &all)
	loops_draw(c, &all)
	app.g_meanwhile()
	groups_draw(c, &all)
	app.g_meanwhile()
	needed = all.y - top
	c.surface, c.pointer, c.pressed_at = surface, pointer, pressed_at
}

AWAY :: [2]int{-1 << 20, -1 << 20}

// A button that has a border also while nobody points at it.
key_button :: proc "contextless" (c: ^ui.Context, r: draw.Rect, text: string, on := false, color := theme.FG) -> bool {
	draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.SURFACE, theme.BORDER)
	return ui.button(c, r, text, on, color)
}

status_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	r := ui.status_bar(c, area)
	switch {
	case g_wav.runs:
		text: ui.Phrase
		ui.phrase_add(&text, "Writing the WAV file: ")
		ui.phrase_number(&text, u64(min(g_wav.at * 100 / max(g_wav.length, 1), 100)))
		ui.phrase_add(&text, " %")
		ui.label(c, r, ui.phrase_text(&text), theme.ACCENT)
	case g_message.count > 0:
		ui.label(c, r, ui.phrase_text(&g_message), theme.ERR if g_message_wrong else theme.FG)
	case:
		text: ui.Phrase
		ui.phrase_add(&text, "What you play is heard about ")
		waits := AHEAD if song_runs() || !synth.is_silent(&g_synth) else 0
		ui.phrase_number(&text, u64((waits + ipc.MIX_FRAMES + ipc.CARD_FRAMES + synth.DELAY) * 100 / synth.RATE * 10))
		ui.phrase_add(&text, " ms later")
		ui.label(c, r, ui.phrase_text(&text), theme.MUTED)
	}
}

// Its name, and the wave that is heard now
sound_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	inner := ui.panel(c, r, theme.SURFACE)
	left := draw.split_left(&inner, min(ui.columns(c, 30), inner.w / 2))
	draw.split_left(&inner, theme.PADDING)
	p := &g_patches[g_slot]
	name := ui.line_take(c, &left)
	if g_naming {
		ui.text_input(c, name, "Name: ", &g_name)
	} else {
		ui.label(c, name, synth.patch_name(p), theme.FG_HI)
	}
	about := "F2 gives it another name"
	if g_naming {
		about = "Enter keeps it"
	}
	ui.label(c, ui.line_take(c, &left), about, theme.MUTED)
	if original := synth.preset(g_slot); p^ != original {
		if ui.button(c, draw.split_left(&left, ui.columns(c, 22)), "Back to the original", color = theme.WARN) {
			p^ = original
			g_changed = true
		}
	} else {
		ui.label(c, left, "Shift holds the notes", theme.ACCENT if g_pedal else theme.MUTED)
	}

	middle := inner.y + inner.h / 2
	draw.hline(c.surface, inner.x, middle, inner.w, theme.BORDER)
	s := app.g_sound
	if s == nil || synth.is_silent(&g_synth) || inner.w < 2 {
		return
	}
	first := max(frame_heard() - synth.RATE / 10, 0)
	at := first
	for i in first ..< first + 1600 { // the picture stands still if it always begins where the wave rises
		if s.frames[i % ipc.STREAM_FRAMES].x < 0 && s.frames[(i + 1) % ipc.STREAM_FRAMES].x >= 0 {
			at = i
			break
		}
	}
	loudest := 6000 // our choice: what is softer than that looks so
	for x in 0 ..< inner.w {
		frame := s.frames[(at + x * 2) % ipc.STREAM_FRAMES]
		loudest = max(loudest, abs(int(frame.x) + int(frame.y)))
	}
	clipped := draw.clipped(c.surface, inner)
	last := middle
	for x in 0 ..< inner.w {
		frame := s.frames[(at + x * 2) % ipc.STREAM_FRAMES]
		y := middle - (int(frame.x) + int(frame.y)) * (inner.h - 2) / (2 * loudest)
		if x > 0 {
			draw.line(clipped, {inner.x + x - 1, last}, {inner.x + x, y}, theme.ACCENT)
		}
		last = y
	}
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

patches_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	least := ui.columns(c, 16)
	columns := clamp((area.w + theme.GAP_IN) / (least + theme.GAP_IN), 1, 7)
	width := (area.w - (columns - 1) * theme.GAP_IN) / columns
	f: Flow
	for &p, i in g_patches {
		if key_button(c, flow_next(c, &f, area, width), synth.patch_name(&p), on = i == g_slot) {
			slot_set(i)
		}
	}
	draw.split_top(area, theme.GAP_OUT)
}

// How the keys play
tools_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	f: Flow
	place :: proc "contextless" (c: ^ui.Context, f: ^Flow, area: ^draw.Rect, columns: int) -> draw.Rect {
		return flow_next(c, f, area, ui.columns(c, columns))
	}
	record := [Recording]string{.Off = "Space: record a loop", .Waits = "Space: waiting...", .On = "Space: end the loop"}
	if key_button(c, place(c, &f, area, 22), record[g_recording], g_recording != .Off) {
		record_toggle()
	}
	if key_button(c, place(c, &f, area, 14), "`: metronome", g_metronome) {
		metronome_toggle()
	}
	if key_button(c, place(c, &f, area, 19), text_of("Tab: ", g_chord_names[g_chords]), g_chords != .Off) {
		chords_step()
	}
	if key_button(c, place(c, &f, area, 23), text_of("Enter: ", g_arpeggio_names[g_arpeggio]), g_arpeggio != .Off) {
		arpeggio_toggle()
	}
	octave := place(c, &f, area, 21)
	draw.rounded_box(c.surface, octave, theme.RADIUS, 1, theme.SURFACE, theme.BORDER)
	if ui.button(c, draw.split_left(&octave, ui.columns(c, 3)), "←") {
		octave_set(g_octave - 1)
	}
	if ui.button(c, draw.split_right(&octave, ui.columns(c, 3)), "→") {
		octave_set(g_octave + 1)
	}
	text: ui.Phrase
	ui.phrase_add(&text, "Octave ", "-" if g_octave < 0 else "+" if g_octave > 0 else "")
	ui.phrase_number(&text, u64(abs(g_octave)))
	ui.label(c, octave, ui.phrase_text(&text), align = .Center)

	tempo := place(c, &f, area, 34)
	fixed := g_round != 0 // the loops have their notes already
	text = {}
	ui.phrase_number(&text, u64(tempo_get()))
	ui.phrase_add(&text, " a minute")
	ui.label(c, draw.split_left(&tempo, ui.columns(c, 6)), "Tempo", theme.MUTED if fixed else theme.MUTED_HI)
	ui.label(c, draw.split_right(&tempo, ui.columns(c, 13)), ui.phrase_text(&text), theme.MUTED if fixed else theme.FG, .Right)
	value, slide := ui.slider(c, tempo, u64(tempo_get() - TEMPO_LEAST), TEMPO_MOST - TEMPO_LEAST, theme.MUTED if fixed else theme.ACCENT)
	if slide != .None && !fixed {
		tempo_set(int(value) + TEMPO_LEAST)
	}
	files := flow_next(c, &f, area, 3 * ui.columns(c, 12) + 2 * theme.GAP_IN) // those stay together
	if key_button(c, draw.split_left(&files, ui.columns(c, 12)), "Ctrl+O open") {
		ask(.Open)
	}
	draw.split_left(&files, theme.GAP_IN)
	if key_button(c, draw.split_left(&files, ui.columns(c, 12)), "Ctrl+S save") {
		song_save()
	}
	draw.split_left(&files, theme.GAP_IN)
	if key_button(c, files, "Ctrl+E WAV") {
		wav_begin()
	}
	draw.split_top(area, theme.GAP_OUT)
}

@(private="file")
text_of :: proc "contextless" (a, b: string) -> string {
	@(static) text: ui.Phrase
	text = {}
	ui.phrase_add(&text, a, b)
	return ui.phrase_text(&text)
}

loops_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	if loops_count() == 0 && g_recording == .Off {
		return
	}
	shown_recording := false
	song := song_heard()
	for &t, number in g_tracks {
		if t.length == 0 && (g_recording == .Off || shown_recording) {
			continue
		}
		row := draw.split_top(area, ui.line_height(c) + theme.GAP_IN)
		draw.split_top(area, theme.GAP_IN)
		digit := [1]u8{'1' + u8(number)}
		if t.length == 0 {
			shown_recording = true
			ui.label(c, draw.split_left(&row, ui.columns(c, 4)), string(digit[:]), theme.ERR, .Center)
			text: ui.Phrase
			if g_recording == .Waits {
				ui.phrase_add(&text, "Waits for the first note")
			} else {
				tenths := max(song - g_taken_from, 0) * 10 / synth.RATE
				ui.phrase_add(&text, "Recording: ")
				ui.phrase_number(&text, u64(tenths / 10))
				ui.phrase_add(&text, ".")
				ui.phrase_number(&text, u64(tenths % 10))
				ui.phrase_add(&text, " s, notes: ")
				ui.phrase_number(&text, u64(g_taken.count))
			}
			ui.label(c, row, ui.phrase_text(&text), theme.ERR)
			continue
		}
		if key_button(c, draw.split_left(&row, ui.columns(c, 4)), string(digit[:]), !t.muted) {
			track_mute(number)
		}
		draw.split_left(&row, theme.GAP_OUT)
		ui.label(c, draw.split_left(&row, ui.columns(c, 15)), synth.patch_name(&t.patch), theme.MUTED if t.muted else theme.FG)
		clear := ui.button(c, draw.split_right(&row, ui.columns(c, 8)), "Clear", color = theme.MUTED_HI)
		draw.split_right(&row, theme.GAP_OUT)
		loop_draw(c, row, &t, song)
		if clear {
			track_clear(number)
		}
	}
	draw.split_top(area, theme.GAP_IN)
}

// The notes of a loop, and where it is
@(private="file")
loop_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, t: ^Track, song: int) {
	draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.SURFACE, theme.BORDER)
	if r.w < 8 || t.length <= 0 {
		return
	}
	low, high := 127, 0
	for n in t.notes[:t.count] {
		low, high = min(low, int(n.key)), max(high, int(n.key))
	}
	inner := draw.Rect{r.x + 4, r.y + 3, r.w - 8, r.h - 6}
	at := song % t.length
	for round := g_round; round > 0 && round < t.length; round += g_round {
		draw.fill(c.surface, {inner.x + round * inner.w / t.length, r.y + 1, 1, r.h - 2}, theme.BORDER)
	}
	to := draw.clipped(c.surface, inner)
	for n in t.notes[:t.count] {
		y := inner.y + (high - int(n.key)) * (inner.h - 3) / max(high - low, 1)
		x := inner.x + int(n.start) * inner.w / t.length
		sounds := !t.muted && at >= int(n.start) && at < int(n.start + n.length)
		color := theme.OK if sounds else theme.MUTED if t.muted else theme.ACCENT
		draw.fill(to, {x, y, max(int(n.length) * inner.w / t.length, 2), 3}, color)
	}
	draw.fill(c.surface, {inner.x + at * inner.w / t.length, r.y + 1, 2, r.h - 2}, theme.FG_HI)
}

groups_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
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
					param_draw(c, row, param)
				}
			}
		}
	}
}

SLIDER_STEPS :: 1000

@(private="file")
param_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, param: synth.Param) {
	rest, info, p := r, synth.param_info(param), &g_patches[g_slot]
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
	if slide != .None {
		part = f32(value) / SLIDER_STEPS
		if info.curved {
			part = part * part * part
		}
		before := p.values[param]
		synth.param_set(p, param, info.low + i32(part * span + 0.5))
		g_changed |= p.values[param] != before
	}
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

// -- The piano --

is_black :: proc "contextless" (above: int) -> bool {
	return u32(0b0101_0100_1010) >> u32(above % 12) & 1 != 0
}

// White keys on the left of it
@(private="file")
whites_before :: proc "contextless" (above: int) -> (count: int) {
	for i in 0 ..< above {
		count += int(!is_black(i))
	}
	return
}

piano_rect :: proc "contextless" (above: int) -> draw.Rect {
	r, all := g_piano, whites_before(PIANO_KEYS)
	before := whites_before(above)
	x := before * r.w / all
	if is_black(above) {
		w := r.w * 6 / (all * 10)
		return {r.x + x - w / 2, r.y, w, r.h * 6 / 10}
	}
	return {r.x + x, r.y, (before + 1) * r.w / all - x - 1, r.h}
}

piano_draw :: proc "contextless" (c: ^ui.Context) {
	white, black := theme.FG_HI, theme.BG
	if theme.g_name == .Light {
		white, black = theme.BG, theme.FG_HI
	}
	played, looped: [PIANO_KEYS]bool
	for &held in g_held {
		if held.usage != 0 {
			for key in held.keys[:held.count] {
				if above := int(key) - piano_note(0); above >= 0 && above < PIANO_KEYS {
					played[above] = true
				}
			}
		}
	}
	song := song_heard()
	for &t in g_tracks {
		if t.length == 0 || t.muted {
			continue
		}
		at := song % t.length
		for n in t.notes[:t.count] {
			if above := int(n.key) - piano_note(0); above >= 0 && above < PIANO_KEYS && at >= int(n.start) && at < int(n.start + n.length) {
				looped[above] = true
			}
		}
	}
	draw.fill(c.surface, g_piano, theme.BORDER)
	for of_black in ([2]bool{false, true}) {
		for i in 0 ..< PIANO_KEYS {
			if is_black(i) != of_black {
				continue
			}
			r := piano_rect(i)
			ground := theme.ACCENT if played[i] else theme.OK if looped[i] else black if of_black else white
			if of_black {
				draw.fill(c.surface, {r.x - 1, r.y, r.w + 2, r.h + 1}, theme.BORDER)
			}
			draw.fill(c.surface, r, ground)
			color := theme.ON_ACCENT if played[i] || looped[i] else white if of_black else black
			bottom := draw.Rect{r.x, r.y + r.h - ui.line_height(c), r.w, ui.line_height(c)}
			for letter in g_letters {
				if int(letter.above) == i && letter.text != "" {
					ui.label(c, bottom, letter.text, color, .Center)
				}
			}
			if i % 12 == 0 && r.h > 3 * bottom.h {
				name: ui.Phrase
				octave := piano_note(i) / 12 - 1
				ui.phrase_add(&name, "C", "-" if octave < 0 else "")
				ui.phrase_number(&name, u64(abs(octave)))
				bottom.y -= bottom.h
				ui.label(c, bottom, ui.phrase_text(&name), color, .Center)
			}
		}
	}
}