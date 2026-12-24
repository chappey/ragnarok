package record

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:theme"
import "lib:ui"

NAME_COLUMNS :: 9 // our choice, as is all below
PICTURE_PART :: 45 // percent of the height
SIZE_COLUMNS :: 10
LINES_LEAST  :: 14 // that a window with a preview has

@(rodata)
g_rates := [?]int{10, 15, 20, 30, 60}
@(rodata)
g_heights := [?]int{720, 1080}
@(rodata)
g_replays := [?]int{15, 30, 45, 60}
@(rodata)
g_hints := [?]string{"r record", "b buffer", "s save it", "a all", "x part", "c pointer", "m mute", "v preview", "Enter play"}

view_draw :: proc "contextless" () {
	c := &g_ui
	if !app.frame_begin(c) {
		return
	}
	now := ipc.now_us()
	area := draw.inset(c.surface.clip, theme.PADDING)
	bar := ui.status_bar(c, &area)
	switch {
	case g_message != "":  ui.label(c, bar, g_message, theme.WARN)
	case g_note.count > 0: ui.label(c, bar, ui.phrase_text(&g_note), theme.OK)
	case:
		for hint in g_hints {
			if ui.columns(c, len(hint)) > bar.w {
				break
			}
			ui.label_next(c, &bar, hint, theme.MUTED_HI)
			draw.split_left(&bar, ui.columns(c, 2))
		}
	}
	state_draw(c, ui.line_take(c, &area), now)
	draw.split_top(&area, theme.GAP_OUT)
	if g_preview && area.h >= LINES_LEAST * ui.line_height(c) {
		preview_draw(c, draw.split_top(&area, area.h * PICTURE_PART / 100))
		draw.split_top(&area, theme.GAP_OUT)
	}

	r := row_take(c, &area, "")
	if button_next(c, &r, &area, "Stop" if g_recording.active else "Record", g_recording.active) {
		recording_toggle()
	}
	if button_next(c, &r, &area, "Buffer on" if g_replaying else "Buffer off", g_replaying) {
		replay_set(!g_replaying)
	}
	if button_next(c, &r, &area, "Save replay") {
		replay_save("")
	}
	r = row_take(c, &area, "Sound")
	if g_tap == nil {
		ui.label(c, r, "There is no sound card", theme.MUTED_HI)
	} else {
		mute := draw.split_right(&r, ui.columns(c, len("Muted") + 2))
		if ui.button(c, mute, "Muted" if g_muted else "Mute", g_muted) {
			g_muted = !g_muted
		}
		draw.split_right(&r, theme.GAP_OUT)
		ui.meter(c, {r.x, r.y + r.h / 3, r.w, r.h / 3}, level_part(g_level), 60, theme.MUTED if g_muted else theme.OK if g_level < 1 << 14 else theme.WARN)
	}
	r = row_take(c, &area, "Source")
	all := g_capture.part == {}
	if button_next(c, &r, &area, "All", all) {
		part_set({})
	}
	if button_next(c, &r, &area, "Part", !all) {
		part_pick()
	}
	if button_next(c, &r, &area, "Pointer", g_options.capture.pointer) {
		pointer_toggle()
	}
	if button_next(c, &r, &area, "Preview", g_preview) {
		g_preview = !g_preview
	}
	o := &g_options.capture
	choice_draw(c, &area, "Pictures", &o.fps, g_rates[:], " a second")
	choice_draw(c, &area, "Height", &o.rows_most, g_heights[:], " at most")
	choice_draw(c, &area, "Buffer", &o.replay_s, g_replays[:], " seconds")
	r = row_take(c, &area, "Quality")
	percent: ui.Phrase
	ui.phrase_number(&percent, u64(o.quality))
	ui.label(c, draw.split_right(&r, ui.columns(c, 4)), ui.phrase_text(&percent), theme.FG_HI, .Right)
	LEAST, MOST :: 40, 95
	if value, slide := ui.slider(c, r, u64(max(o.quality, LEAST) - LEAST), MOST - LEAST); slide == .Done {
		option_set(&o.quality, int(value) + LEAST)
	}

	draw.split_top(&area, theme.GAP_OUT)
	inside := ui.panel(c, area)
	if g_clips.count == 0 {
		ui.label(c, ui.line_take(c, &inside), "No videos yet", theme.MUTED_HI)
	}
	rows, click := ui.list(c, inside, &g_clips)
	for place, i in ui.list_row(&rows) {
		row, size := place, ui.Phrase{}
		tenths := g_clip[i].size * 10 / (1 << 20)
		ui.phrase_number(&size, tenths / 10)
		ui.phrase_add(&size, ".")
		ui.phrase_number(&size, tenths % 10)
		ui.phrase_add(&size, " MiB")
		ui.label(c, draw.split_right(&row, ui.columns(c, SIZE_COLUMNS)), ui.phrase_text(&size), theme.MUTED_HI, .Right)
		ui.label(c, row, name_text(&g_clip[i].name), theme.FG_HI if i == g_clips.picked else theme.FG)
	}
	if click == .Again {
		clip_open()
	}
	app.frame_end(c)
}

// What it is doing, and for how long.
state_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, now: u64) {
	r := r
	if g_recording.active {
		draw.circle(c.surface, {r.x + r.h / 2, r.y + r.h / 2}, r.h / 4, theme.ERR)
	}
	draw.split_left(&r, r.h + theme.GAP_IN)
	text: ui.Phrase
	if g_recording.active {
		ui.phrase_add(&text, "Recording ")
		seconds_add(&text, now - g_recording.from_us if g_recording.is_placed else 0)
	} else {
		ui.phrase_add(&text, "Not recording")
	}
	ui.label_next(c, &r, ui.phrase_text(&text), theme.FG_HI)
	text = {}
	if g_replaying {
		ui.phrase_add(&text, "   Buffer ")
		seconds_add(&text, buffered_us(now))
		ui.phrase_add(&text, ", ")
		ui.phrase_number(&text, kept_bytes() / (1 << 20))
		ui.phrase_add(&text, " MiB")
	}
	if g_lost > 0 && keeping() {
		ui.phrase_add(&text, "   ")
		ui.phrase_number(&text, g_lost)
		ui.phrase_add(&text, " pictures lost")
	}
	ui.label(c, r, ui.phrase_text(&text), theme.MUTED_HI)
}

seconds_add :: proc "contextless" (p: ^ui.Phrase, us: u64) {
	ui.phrase_number(p, us / 60_000_000)
	ui.phrase_add(p, ":")
	ui.phrase_number(p, us / 1_000_000 % 60, 2)
}

// The last picture as large as it fits.
preview_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	draw.rounded_rect(c.surface, r, theme.RADIUS, theme.SURFACE)
	w, h := g_shown_size.x, g_shown_size.y
	if w == 0 || draw.is_empty(r) {
		return
	}
	to := draw.Rect{w = r.w, h = max(h * r.w / w, 1)}
	if to.h > r.h {
		to = {w = max(w * r.h / h, 1), h = r.h}
	}
	to.x, to.y = r.x + (r.w - to.w) / 2, r.y + (r.h - to.h) / 2
	draw.stretch(c.surface, to, draw.surface(g_shown.pixels, w, w, h), {0, 0, w, h})
}

row_take :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, name: string) -> draw.Rect {
	if area.h < ui.line_height(c) { // a low window has only the first rows
		area^ = {}
	}
	r := ui.line_take(c, area)
	draw.split_top(area, theme.GAP_IN)
	if name != "" {
		ui.label(c, draw.split_left(&r, ui.columns(c, NAME_COLUMNS)), name, theme.MUTED_HI)
	}
	return r
}

// Goes on in the next row if there is no more room in this one.
button_next :: proc "contextless" (c: ^ui.Context, r, area: ^draw.Rect, text: string, on := false) -> bool {
	if ui.columns(c, len(text) + 2) > r.w {
		r^ = row_take(c, area, " ")
	}
	place := draw.split_left(r, ui.columns(c, len(text) + 2))
	draw.split_left(r, theme.GAP_OUT)
	if !on {
		draw.rounded_rect(c.surface, place, theme.RADIUS, theme.SURFACE)
	}
	return ui.button(c, place, text, on)
}

choice_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, name: string, option: ^int, values: []int, unit: string) {
	r := row_take(c, area, name)
	for value in values {
		buffer: [20]u8
		if button_next(c, &r, area, fmt.format_u64(&buffer, u64(value)), option^ == value) {
			option_set(option, value)
		}
	}
	if ui.columns(c, len(unit)) <= r.w {
		ui.label(c, r, unit, theme.MUTED_HI)
	}
}

// Of 60 dB below the loudest there is, in steps of 6 dB and evenly between them.
level_part :: proc "contextless" (level: int) -> u64 {
	part := 60
	at := 1 << 15
	for at > level && part > 0 {
		at >>= 1
		part -= 6
	}
	if level > at && at > 0 {
		part += 6 * (level - at) / at
	}
	return u64(clamp(part, 0, 60))
}