package synth_app

import "lib:draw"
import "lib:ipc"
import "lib:media/music_ui"
import "lib:media/synth"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

/*
From top to bottom: the sound and what it looks like, the sounds to choose from, how to play them, the loops, all that makes
up the sound, and the piano.
*/

g_piano: draw.Rect // where it was drawn last
g_scroll: music_ui.Scroll // of the middle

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
	g_piano = {}
	if !g_drums_shown {
		g_piano = draw.split_bottom(&area, clamp(area.h / 6, 2 * line, 6 * line))
		draw.split_bottom(&area, theme.GAP_OUT)
	}
	sound_draw(c, draw.split_top(&area, 3 * line + 2 * theme.PADDING))
	draw.split_top(&area, theme.GAP_OUT)
	middle_draw(c, area)
	if !g_drums_shown {
		piano_draw(c)
	}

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
	all := music_ui.scroll_begin(c, &g_scroll, area)
	if g_drums_shown {
		drums_draw(c, &all)
		app.g_meanwhile()
		loops_draw(c, &all)
		music_ui.scroll_end(c, &g_scroll, all)
		return
	}
	patches_draw(c, &all)
	app.g_meanwhile()
	tools_draw(c, &all)
	loops_draw(c, &all)
	app.g_meanwhile()
	g_changed |= music_ui.knobs_draw(c, &all, &g_patches[g_slot])
	app.g_meanwhile()
	music_ui.scroll_end(c, &g_scroll, all)
}

status_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	r := ui.status_bar(c, area)
	switch {
	case g_export.out.runs:
		text: ui.Phrase
		ui.phrase_add(&text, "Writing the file: ")
		ui.phrase_number(&text, u64(min(g_export.out.at * 100 / max(g_export.length, 1), 100)))
		ui.phrase_add(&text, " %")
		ui.label(c, r, ui.phrase_text(&text), theme.ACCENT)
	case g_message.count > 0:
		ui.label(c, r, ui.phrase_text(&g_message), theme.ERR if g_message_wrong else theme.FG)
	case:
		text: ui.Phrase
		ui.phrase_add(&text, "What you play is heard about ")
		waits := music_ui.AHEAD if song_runs() || !synth.is_silent(&g_synth) else 0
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
	if g_drums_shown {
		ui.label(c, ui.line_take(c, &left), "Drums", theme.FG_HI)
		ui.label(c, ui.line_take(c, &left), "Z to , or a game pad", theme.MUTED)
		if ui.button(c, draw.split_left(&left, ui.columns(c, 22)), "F3: to the sounds") {
			drums_page()
		}
		music_ui.scope_draw(c.surface, inner, synth.is_silent(&g_synth))
		return
	}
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

	music_ui.scope_draw(c.surface, inner, synth.is_silent(&g_synth))
}

patches_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	least := ui.columns(c, 16)
	columns := clamp((area.w + theme.GAP_IN) / (least + theme.GAP_IN), 1, 7)
	width := (area.w - (columns - 1) * theme.GAP_IN) / columns
	f: music_ui.Flow
	for &p, i in g_patches {
		if music_ui.key_button(c, music_ui.flow_next(c, &f, area, width), synth.patch_name(&p), on = i == g_slot) {
			slot_set(i)
		}
	}
	draw.split_top(area, theme.GAP_OUT)
}

// How the keys play
tools_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	f: music_ui.Flow
	place :: proc "contextless" (c: ^ui.Context, f: ^music_ui.Flow, area: ^draw.Rect, columns: int) -> draw.Rect {
		return music_ui.flow_next(c, f, area, ui.columns(c, columns))
	}
	record := [Recording]string{.Off = "Space: record a loop", .Waits = "Space: waiting...", .On = "Space: end the loop"}
	if music_ui.key_button(c, place(c, &f, area, 22), record[g_recording], g_recording != .Off) {
		record_toggle()
	}
	if music_ui.key_button(c, place(c, &f, area, 14), "`: metronome", g_metronome) {
		metronome_toggle()
	}
	if music_ui.key_button(c, place(c, &f, area, 19), text_of("Tab: ", g_chord_names[g_chords]), g_chords != .Off) {
		chords_step()
	}
	if music_ui.key_button(c, place(c, &f, area, 23), text_of("Enter: ", g_arpeggio_names[g_arpeggio]), g_arpeggio != .Off) {
		arpeggio_toggle()
	}
	if music_ui.key_button(c, place(c, &f, area, 11), "F3: drums") {
		drums_page()
	}
	if music_ui.key_button(c, place(c, &f, area, 16), "F4: drums stop" if g_drums_play else "F4: drums play", g_drums_play) {
		drums_toggle()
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

	tempo_draw(c, place(c, &f, area, 34))
	files_draw(c, &f, area)
	draw.split_top(area, theme.GAP_OUT)
}

tempo_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	tempo := r
	fixed := g_round != 0 // the loops have their notes already
	text: ui.Phrase
	ui.phrase_number(&text, u64(tempo_get()))
	ui.phrase_add(&text, " a minute")
	ui.label(c, draw.split_left(&tempo, ui.columns(c, 6)), "Tempo", theme.MUTED if fixed else theme.MUTED_HI)
	ui.label(c, draw.split_right(&tempo, ui.columns(c, 13)), ui.phrase_text(&text), theme.MUTED if fixed else theme.FG, .Right)
	value, slide := ui.slider(c, tempo, u64(tempo_get() - TEMPO_LEAST), TEMPO_MOST - TEMPO_LEAST, theme.MUTED if fixed else theme.ACCENT)
	if slide != .None && !fixed {
		tempo_set(int(value) + TEMPO_LEAST)
	}
}

files_draw :: proc "contextless" (c: ^ui.Context, f: ^music_ui.Flow, area: ^draw.Rect) {
	files := music_ui.flow_next(c, f, area, 2 * ui.columns(c, 12) + ui.columns(c, 15) + 2 * theme.GAP_IN) // those stay together
	if music_ui.key_button(c, draw.split_left(&files, ui.columns(c, 12)), "Ctrl+O open") {
		ask(.Open)
	}
	draw.split_left(&files, theme.GAP_IN)
	if music_ui.key_button(c, draw.split_left(&files, ui.columns(c, 12)), "Ctrl+S save") {
		song_save()
	}
	draw.split_left(&files, theme.GAP_IN)
	if music_ui.key_button(c, files, "Ctrl+E export") {
		export_begin()
	}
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
		if music_ui.key_button(c, draw.split_left(&row, ui.columns(c, 4)), string(digit[:]), !t.muted) {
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

// -- The piano --

// White keys on the left of it
@(private="file")
whites_before :: proc "contextless" (above: int) -> (count: int) {
	for i in 0 ..< above {
		count += int(!music_ui.is_black(i))
	}
	return
}

piano_rect :: proc "contextless" (above: int) -> draw.Rect {
	r, all := g_piano, whites_before(PIANO_KEYS)
	before := whites_before(above)
	x := before * r.w / all
	if music_ui.is_black(above) {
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
			if music_ui.is_black(i) != of_black {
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
			for letter in music_ui.g_letters {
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
