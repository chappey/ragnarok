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
TRIM_COLUMNS :: 46 // that a window with buttons beside the videos has
LIMITED_US   :: u64(700_000) // how long the window says that the gain is lower
NUMBERS_US   :: u64(500_000) // between two pictures of what is measured

@(rodata)
g_rates := [?]int{10, 15, 20, 30, 60}
@(rodata)
g_heights := [?]int{720, 1080}
@(rodata)
g_replays := [?]int{15, 30, 45, 60}
@(rodata)
g_hints := [?]string{"r record", "b buffer", "s save it", "a all", "x part", "c pointer", "m mute", "- + gain", "t countdown", "v preview", "Enter play"}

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
		place := draw.split_top(&area, area.h * PICTURE_PART / 100)
		preview_draw(c, place)
		count_draw(c, place)
		draw.split_top(&area, theme.GAP_OUT)
	}

	r := row_take(c, &area, "")
	if button_next(c, &r, &area, "Stop" if g_recording.active else "Cancel" if counting() else "Record", g_recording.active || counting()) {
		recording_ask()
	}
	if button_next(c, &r, &area, "Buffer on" if g_replaying else "Buffer off", g_replaying) {
		replay_set(!g_replaying)
	}
	if button_next(c, &r, &area, "Save replay") {
		replay_save("")
	}
	if button_next(c, &r, &area, "Countdown", g_options.capture.countdown) {
		counts_toggle()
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
		gain_draw(c, r, now)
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
	if r.h == 0 { // no room, and the knob would still be drawn
	} else if value, slide := ui.slider(c, r, u64(max(o.quality, LEAST) - LEAST), MOST - LEAST); slide == .Done {
		option_set(&o.quality, int(value) + LEAST)
	}

	draw.split_top(&area, theme.GAP_OUT)
	inside := ui.panel(c, area)
	if g_clips.count == 0 {
		ui.label(c, ui.line_take(c, &inside), "No videos yet", theme.MUTED_HI)
	}
	// They are beside the list, as in it a press on the row that is picked would open the video as well.
	TRIM :: "Open & Trim"
	trims: draw.Rect
	if g_clips.count > 0 && inside.w >= ui.columns(c, TRIM_COLUMNS) {
		trims = draw.split_right(&inside, ui.columns(c, len(TRIM) + 2))
		draw.split_right(&inside, theme.GAP_OUT)
	}
	trim := -1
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
		if trims.w > 0 && ui.button(c, {trims.x, place.y, trims.w, place.h}, TRIM, color = theme.ACCENT) {
			trim = i
		}
	}
	if trim >= 0 {
		g_clips.picked = trim
	}
	if click == .Again || trim >= 0 {
		clip_open()
	}
	app.frame_end(c)
}

// The level that the file gets, with the gain as a knob on it. The mark in the middle is for sound as it is.
gain_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, now: u64) {
	r, gain := r, gain_db()
	limited := g_limited_us != 0 && now - min(now, g_limited_us) < LIMITED_US && !g_muted
	text: ui.Phrase
	ui.phrase_add(&text, "+" if gain > 0 else "-" if gain < 0 else "")
	ui.phrase_number(&text, u64(abs(gain)))
	ui.phrase_add(&text, " dB")
	ui.label(c, draw.split_right(&r, ui.columns(c, len("-20 dB"))), ui.phrase_text(&text), theme.WARN if limited else theme.FG_HI, .Right)
	draw.split_right(&r, theme.GAP_OUT)
	if r.w < 2 * theme.GAP_OUT {
		return
	}
	if value, slide := ui.slider(c, r, u64(gain + GAIN_MOST), 2 * GAIN_MOST); slide != .None {
		gain = int(value) - GAIN_MOST
		g_options.capture.gain_db = gain
		if slide == .Done {
			options_save()
		}
	}
	draw.fill(c.surface, r, theme.BG) // only what the pointer does is taken from it
	ui.meter(c, {r.x, r.y + r.h / 3, r.w, r.h / 3}, level_part(g_level), 60, theme.MUTED if g_muted else theme.OK if g_level < 1 << 14 else theme.WARN)
	KNOB :: theme.GAP_IN + 2
	draw.fill(c.surface, {r.x + r.w / 2, r.y + r.h - 3, 1, 3}, theme.MUTED_HI)
	draw.rounded_rect(c.surface, {r.x + (r.w - KNOB) * (gain + GAIN_MOST) / (2 * GAIN_MOST), r.y + 2, KNOB, max(r.h - 6, 0)}, KNOB / 2, theme.FG_HI)
}

// What it is doing, and for how long.
state_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, now: u64) {
	r := r
	left := count_left(now)
	if g_recording.active || left > 0 {
		draw.circle(c.surface, {r.x + r.h / 2, r.y + r.h / 2}, r.h / 4, theme.ERR if g_recording.active else theme.WARN)
	}
	draw.split_left(&r, r.h + theme.GAP_IN)
	text: ui.Phrase
	switch {
	case g_recording.active:
		ui.phrase_add(&text, "Recording ")
		seconds_add(&text, now - g_recording.from_us if g_recording.is_placed else 0)
	case left > 0:
		ui.phrase_add(&text, "Recording in ")
		ui.phrase_number(&text, left)
	case: ui.phrase_add(&text, "Not recording")
	}
	ui.label_next(c, &r, ui.phrase_text(&text), theme.FG_HI)
	if g_replaying {
		text = {}
		ui.phrase_add(&text, "   Buffer ")
		seconds_add(&text, buffered_us(now))
		if ui.columns(c, len(ui.phrase_text(&text))) <= r.w {
			ui.label_next(c, &r, ui.phrase_text(&text), theme.MUTED_HI)
		}
	}
	if room, warns := room_text(now); room.count > 0 && ui.columns(c, room.count + 3) <= r.w {
		draw.split_left(&r, ui.columns(c, 3))
		ui.label_next(c, &r, ui.phrase_text(&room), theme.WARN if warns else theme.MUTED_HI)
	}
	if keeping() {
		draw.split_left(&r, theme.GAP_OUT)
		pill_draw(c, r, now)
	}
}

// What is measured while pictures are kept: as much of it as there is room for.
pill_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, now: u64) {
	parts: [3]ui.Phrase
	ui.phrase_number(&parts[0], frames_lately(now))
	ui.phrase_add(&parts[0], " fps")
	tenths := kept_bytes() * 10 / (1 << 20)
	ui.phrase_number(&parts[1], tenths / 10)
	ui.phrase_add(&parts[1], ".")
	ui.phrase_number(&parts[1], tenths % 10)
	ui.phrase_add(&parts[1], " of ")
	ui.phrase_number(&parts[1], RING_BYTES >> 20)
	ui.phrase_add(&parts[1], " MiB")
	if g_lost > 0 {
		ui.phrase_number(&parts[2], g_lost)
		ui.phrase_add(&parts[2], " lost")
	}
	GAP :: 2
	count := 0
	fits: [3]bool
	for i in ([3]int{2, 0, 1}) { // what is wrong comes first
		more := len(ui.phrase_text(&parts[i]))
		if more > 0 && ui.columns(c, count + more + GAP) <= r.w {
			fits[i] = true
			count += more + GAP
		}
	}
	if count == 0 {
		return
	}
	pill := draw.Rect{r.x + r.w - ui.columns(c, count), r.y, ui.columns(c, count), r.h}
	draw.rounded_rect(c.surface, pill, pill.h / 2, theme.SURFACE)
	for &part, i in parts {
		if fits[i] {
			text := ui.phrase_text(&part)
			ui.label(c, draw.split_left(&pill, ui.columns(c, len(text) + GAP)), text, theme.WARN if i == 2 else theme.FG, .Center)
		}
	}
}

// True now and then while there is something to measure.
numbers_step :: proc "contextless" (now: u64) -> bool {
	@(static) next_us: u64
	if !keeping() || now < next_us {
		return false
	}
	next_us = now + NUMBERS_US
	return true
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