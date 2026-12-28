package play

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

/*
The window from the top: the stage, which has what the track is about; the spectrum; the queue; and the bar to control
it. A wide window has the queue at its side. If the track has pictures, those take the place of the first two.
*/

STAGE_LINES    :: 5
BAR_LINES      :: 2
QUEUE_LEAST    :: 3 // lines: the stage gives way to them, but not the bar
SPECTRUM_LEAST :: 4 // lines
SIDE_WIDTH     :: 36 // characters: the queue at the side, if there is room
WIDE           :: 90 // characters: such as there is

Queue_Shown :: enum {
	Beside, // as far as there is room
	Hidden,
	Alone, // in place of all but the bar
}

g_queue_shown: Queue_Shown

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	line := ui.line_height(c)
	area := draw.inset(c.surface.clip, theme.PADDING)
	bar := ui.panel(c, draw.split_bottom(&area, BAR_LINES * line + 2 * theme.PADDING), theme.SURFACE)
	draw.split_bottom(&area, theme.GAP_OUT)
	if g_clip != nil {
		p: ui.Phrase
		cut := &g_clip.cut
		ui.phrase_add(&p, "Saving ", clip_name(), "  ")
		ui.phrase_number(&p, (cut.at_us - cut.from_us) * 100 / max(cut.to_us - cut.from_us, 1))
		ui.phrase_add(&p, "%  Esc stop")
		ui.label(c, draw.split_bottom(&area, line), ui.phrase_text(&p), theme.ACCENT)
		draw.split_bottom(&area, theme.GAP_OUT)
	} else if g_message != "" || g_note.count > 0 {
		ui.label(c, draw.split_bottom(&area, line), g_message if g_message != "" else ui.phrase_text(&g_note), theme.WARN if g_message != "" else theme.OK)
		draw.split_bottom(&area, theme.GAP_OUT)
	}
	g_spectrum_seen = false
	click := ui.Click.None
	moving := video_shown()
	several := g_track_count > 1 && g_queue_shown == .Beside
	if g_queue_shown == .Alone {
		click = queue_panel(area)
	} else {
		if several && area.w >= ui.columns(c, WIDE) {
			click = queue_panel(draw.split_right(&area, ui.columns(c, SIDE_WIDTH)))
			draw.split_right(&area, theme.GAP_OUT)
			several = false
		}
		if queue := min(g_track_count, QUEUE_LEAST) * line; moving && several && area.h >= 3 * queue {
			click = queue_draw(draw.split_bottom(&area, queue))
			draw.split_bottom(&area, theme.GAP_OUT)
		}
		if moving {
			video_draw(area)
		} else if picked := sound_draw(area, several); picked != .None {
			click = picked
		}
	}
	overlay_draw(area)
	action := bar_draw(bar)
	app.frame_end(c)
	if click == .Again {
		action = '\n'
	}
	if action != 0 {
		key_take(action)
	}
	if click != .None || action != 0 {
		view_draw()
	}
}

// What there is to see of a track without pictures, and the queue below it if it is to be there.
sound_draw :: proc "contextless" (r: draw.Rect, with_queue: bool) -> ui.Click {
	c, area := &g_ui, r
	line := ui.line_height(c)
	below := QUEUE_LEAST * line + theme.GAP_OUT if with_queue else 0
	if stage := STAGE_LINES * line + 2 * theme.PADDING; area.h >= stage + below {
		stage_draw(ui.panel(c, draw.split_top(&area, stage), theme.SURFACE))
		draw.split_top(&area, theme.GAP_OUT)
	} else if !with_queue {
		ui.label(c, ui.line_take(c, &area), track_title() if g_track_count > 0 else "Nothing to play", theme.FG_HI)
	}
	if !g_spectrum_hidden && area.h >= SPECTRUM_LEAST * line + below {
		spectrum := area.h if !with_queue else max(SPECTRUM_LEAST * line, area.h / 3)
		spectrum_draw(draw.inset(ui.panel(c, draw.split_top(&area, spectrum), theme.SURFACE), theme.GAP_IN))
		draw.split_top(&area, theme.GAP_OUT)
	}
	return queue_draw(area) if with_queue else .None
}

stage_draw :: proc "contextless" (r: draw.Rect) {
	c, r := &g_ui, r
	ui.label(c, ui.line_take(c, &r), track_title() if g_track_count > 0 else "Nothing to play", theme.FG_HI)
	about, format: ui.Phrase
	if g_ready {
		s := &g_source
		_, artist, album := track_tags()
		ui.phrase_add(&about, artist)
		ui.phrase_add(&about, " - " if artist != "" && album != "" else "")
		ui.phrase_add(&about, album)
		@(static, rodata) NAMES := [Format]string{.Flac = "FLAC, ", .Mp3 = "MP3, ", .Wave = "WAV, ", .Matroska = "Matroska, ", .Midi = "MIDI, "}
		ui.phrase_add(&format, NAMES[s.format])
		if s.format == .Midi {
			count := g_midi.player.song.track_count
			ui.phrase_number(&format, u64(count))
			ui.phrase_add(&format, " track, " if count == 1 else " tracks, ")
		} else {
			ui.phrase_number(&format, u64(s.mp3.bit_rate if s.format == .Mp3 else s.depth))
			ui.phrase_add(&format, " kbit/s, " if s.format == .Mp3 else " bits, ")
		}
		ui.phrase_number(&format, u64(s.rate / 1000))
		ui.phrase_add(&format, "." if s.rate % 1000 != 0 else "")
		for part := s.rate % 1000; part != 0; part = part * 10 % 1000 {
			ui.phrase_number(&format, u64(part / 100))
		}
		ui.phrase_add(&format, " kHz, ")
		if s.channels > 2 {
			ui.phrase_number(&format, u64(s.channels))
		}
		ui.phrase_add(&format, "mono" if s.channels == 1 else "stereo" if s.channels == 2 else " channels")
	}
	if about.count > 0 {
		ui.label(c, ui.line_take(c, &r), ui.phrase_text(&about), theme.ACCENT)
	}
	ui.label(c, ui.line_take(c, &r), ui.phrase_text(&format), theme.MUTED_HI)
	for level, side in level_now() {
		row := ui.line_take(c, &r)
		ui.label(c, draw.split_left(&row, ui.columns(c, 2)), "L" if side == 0 else "R", theme.MUTED_HI)
		row.y += (row.h - theme.GAP_OUT) / 2
		row.h = theme.GAP_OUT
		shown := loudness(level)
		ui.meter(c, row, u64(shown), LOUDEST, theme.OK if shown < LOUDEST * 9 / 10 else theme.WARN)
	}
}

LOUDEST :: 10 * 64 // ten halvings, or 60 dB, in 64 steps each

// The ear hears each doubling as the same step.
loudness :: proc "contextless" (level: int) -> int {
	halvings := 0
	level := level
	for ; level > 0 && level < 0x4000; level *= 2 {
		halvings += 1
	}
	return max(LOUDEST - halvings * 64 - (0x8000 - level) * 64 / 0x4000, 0) if level > 0 else 0
}

// The queue in a frame of its own, with a line above it that says where in it the track is.
queue_panel :: proc "contextless" (r: draw.Rect) -> ui.Click {
	c := &g_ui
	area := ui.panel(c, r, theme.SURFACE)
	if area.h < 2 * ui.line_height(c) {
		return queue_draw(area)
	}
	p: ui.Phrase
	head := ui.line_take(c, &area)
	if g_track_count > 0 {
		at := 0
		for track, i in g_order[:g_track_count] {
			at = i if int(track) == g_now else at
		}
		ui.phrase_number(&p, u64(at + 1))
		ui.phrase_add(&p, " of ")
		ui.phrase_number(&p, u64(g_track_count))
		ui.phrase_add(&p, ", shuffled" if g_shuffled else "")
	}
	ui.label_next(c, &head, "Queue  ", theme.FG_HI)
	ui.label(c, head, ui.phrase_text(&p), theme.MUTED_HI)
	draw.fill(c.surface, {area.x, area.y, area.w, 1}, theme.BORDER)
	draw.split_top(&area, theme.GAP_IN)
	return queue_draw(area)
}

queue_draw :: proc "contextless" (r: draw.Rect) -> ui.Click {
	c := &g_ui
	digits := 1
	for count := g_track_count; count >= 10; count /= 10 {
		digits += 1
	}
	rows, click := ui.list(c, r, &g_list)
	for row, index in ui.list_row(&rows) {
		row, t := row, &g_tracks[index]
		color := theme.ERR if t.damaged else theme.ACCENT if index == g_now else theme.FG
		sign := draw.split_left(&row, ui.columns(c, digits))
		if index == g_now {
			ui.label(c, sign, ">", color, .Right)
		} else {
			ui.number(c, sign, u64(index + 1), theme.MUTED)
		}
		draw.split_left(&row, ui.columns(c, 1))
		// The folders in front of the name, if there are any
		name := track_name(t)
		if path := path_of(t); len(path) > len(name) {
			ui.label_next(c, &row, path[:len(path) - len(name)], theme.MUTED)
		}
		if t.title.count > 0 {
			ui.label(c, row, path_of(&t.title), color)
			continue
		}
		ui.label(c, row, name, color)
	}
	return click
}

time_text :: proc "contextless" (p: ^ui.Phrase, place: u64) {
	seconds := place / ipc.AUDIO_RATE
	if seconds >= 3600 {
		ui.phrase_number(p, seconds / 3600)
		ui.phrase_add(p, ":")
	}
	ui.phrase_number(p, seconds / 60 % 60, 2 if seconds >= 3600 else 1)
	ui.phrase_add(p, ":")
	ui.phrase_number(p, seconds % 60, 2)
}

// The place in the track and the volume, both to pull, and what the keys do. Returns the key of a button
// that was clicked.
bar_draw :: proc "contextless" (r: draw.Rect) -> (action: keys.Key) {
	c, r := &g_ui, r
	row := ui.line_take(c, &r)
	place, end := place_now(), place_end()
	// Both times are at the left, as something else can stand in the corner at the right. Room for the longest that the
	// first can get keeps the slider where it is.
	left, right: ui.Phrase
	if end != 0 {
		time_text(&right, end)
	}
	digits := max(right.count, 4)
	before := draw.split_left(&row, ui.columns(c, digits + 1))
	behind := draw.split_left(&row, ui.columns(c, digits + 3) if end != 0 else 0)
	if to, slide := ui.slider(c, row, place, end); end != 0 && slide != .None {
		place = to
		if slide == .Done {
			place_set(to)
		}
	}
	if g_looping {
		start, until := loop_part()
		x := int(min(start, end) * u64(row.w) / max(end, 1))
		w := int(min(until, end) * u64(row.w) / max(end, 1)) - x
		draw.fill(c.surface, {row.x + x, row.y + row.h - theme.BORDER_SIZE, w, theme.BORDER_SIZE}, theme.OK)
	}
	for mark, side in g_marks { // the part between them stands out
		if mark.set && end != 0 {
			x := row.x + int(min(mark.place, end) * u64(row.w) / end)
			draw.fill(c.surface, {clamp(x, row.x, row.x + row.w - theme.GAP_IN), row.y, theme.GAP_IN, row.h}, theme.OK if side == 0 else theme.ERR)
		}
	}
	time_text(&left, place)
	ui.label(c, before, ui.phrase_text(&left))
	if end != 0 {
		ui.label_next(c, &behind, "/ ", theme.MUTED)
		ui.label(c, behind, ui.phrase_text(&right), theme.MUTED_HI)
	}

	@(static, rodata) REPEATS := [Repeat]string{.Off = "l repeat off", .All = "l repeat all", .One = "l repeat one"}
	Button :: struct {
		text: string,
		key:  keys.Key,
		on:   bool,
	}
	narrow := r.w < ui.columns(c, 34) // our choice
	speed: ui.Phrase
	speed_text(&speed)
	for b in ([?]Button{
		{"p prev", 'p', false}, {"Pause" if narrow && g_playing else "Play" if narrow else "Space pause" if g_playing else "Space play ", ' ', false}, {"n next", 'n', false},
		{"b loop" if g_marks[0].set || g_marks[1].set else "", 'b', g_looping}, {ui.phrase_text(&speed) if g_speed != SPEED_NORMAL else "", keys.BACKSPACE, true},
		{"z shuffled" if g_shuffled else "z in order", 'z', false}, {REPEATS[g_repeat], 'l', false}, {"O open", 'O', false},
	}) {
		if b.text == "" || r.w < ui.columns(c, len(b.text) + 2) {
			continue
		}
		if ui.button(c, draw.split_left(&r, ui.columns(c, len(b.text) + 2)), b.text, b.on) {
			action = b.key
		}
		draw.split_left(&r, theme.GAP_IN)
	}
	draw.split_left(&r, theme.GAP_OUT)
	VOLUME_WIDTH, PERCENT_WIDTH :: 12, 5
	if r.w >= ui.columns(c, VOLUME_WIDTH + PERCENT_WIDTH + 2) {
		percent: ui.Phrase
		ui.phrase_number(&percent, u64(g_volume))
		ui.phrase_add(&percent, "%")
		ui.label(c, draw.split_left(&r, ui.columns(c, PERCENT_WIDTH)), ui.phrase_text(&percent), theme.MUTED_HI)
		slide := draw.split_left(&r, ui.columns(c, VOLUME_WIDTH))
		if to, moved := ui.slider(c, slide, u64(g_volume), 100); moved != .None {
			volume_set(int(to))
		}
		draw.split_left(&r, theme.GAP_OUT)
	}
	for hint in ([?]string{" [ ] mark ", " x save part " if video_shown() else "", " < > speed ", " , . picture " if video_shown() else "", " + - volume ", " Tab queue " if g_track_count > 1 else "", " v spectrum " if !video_shown() else "", " q quit "}) {
		if r.w >= ui.columns(c, len(hint)) {
			ui.label_next(c, &r, hint, theme.MUTED)
		}
	}
	return
}
