package play

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:keys"
import "lib:theme"
import "lib:ui"

/*
The window from the top: the stage, which has what the track is about; the queue; and the bar to control it.
If the track has pictures, the stage has those, and all the room but for a few lines of the queue.
*/

STAGE_LINES :: 5
BAR_LINES   :: 2
QUEUE_LEAST :: 3 // lines: the stage gives way to them, but not the bar
TIME_WIDTH  :: 8 // characters
SIDE_WIDTH  :: 36 // characters: the queue beside a video, if there is room
WIDE        :: 120 // characters: such as there is

g_queue_hidden: bool

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	line := ui.line_height(c)
	area := draw.inset(c.surface.clip, theme.PADDING)
	bar := ui.panel(c, draw.split_bottom(&area, BAR_LINES * line + 2 * theme.PADDING), theme.SURFACE)
	draw.split_bottom(&area, theme.GAP_OUT)
	moving := video_shown()
	if stage := STAGE_LINES * line + 2 * theme.PADDING; !moving && area.h >= stage + theme.GAP_OUT + QUEUE_LEAST * line {
		stage_draw(ui.panel(c, draw.split_top(&area, stage), theme.SURFACE))
		draw.split_top(&area, theme.GAP_OUT)
	}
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
	click := ui.Click.None
	if !moving && !g_queue_hidden {
		click = queue_draw(area)
	} else if moving {
		if g_track_count > 1 && !g_queue_hidden && area.w >= ui.columns(c, WIDE) {
			click = queue_draw(draw.split_right(&area, ui.columns(c, SIDE_WIDTH)))
			draw.split_right(&area, theme.GAP_OUT)
		} else if queue := min(g_track_count, QUEUE_LEAST) * line; g_track_count > 1 && !g_queue_hidden && area.h >= 3 * queue {
			click = queue_draw(draw.split_bottom(&area, queue))
			draw.split_bottom(&area, theme.GAP_OUT)
		}
		video_draw(area)
	}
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

stage_draw :: proc "contextless" (r: draw.Rect) {
	c, r := &g_ui, r
	ui.label(c, ui.line_take(c, &r), track_title() if g_track_count > 0 else "Nothing to play", theme.FG_HI)
	about, format: ui.Phrase
	if g_ready {
		s := &g_source
		if s.format == .Flac {
			d := &s.decoder
			ui.phrase_add(&about, string(d.artist.bytes[:d.artist.count]))
			ui.phrase_add(&about, " - " if d.artist.count > 0 && d.album.count > 0 else "")
			ui.phrase_add(&about, string(d.album.bytes[:d.album.count]))
		}
		ui.phrase_add(&format, "FLAC, " if s.format == .Flac else "Matroska, " if s.format == .Matroska else "WAV, ")
		ui.phrase_number(&format, u64(s.depth))
		ui.phrase_add(&format, " bits, ")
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

queue_draw :: proc "contextless" (r: draw.Rect) -> ui.Click {
	c := &g_ui
	rows, click := ui.list(c, r, &g_list)
	for row, index in ui.list_row(&rows) {
		row, t := row, &g_tracks[index]
		color := theme.ERR if t.damaged else theme.ACCENT if index == g_now else theme.FG
		sign := draw.split_left(&row, ui.columns(c, 2))
		if index == g_now {
			ui.label(c, sign, ">", color)
		}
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
	left, right: ui.Phrase
	before := draw.split_left(&row, ui.columns(c, TIME_WIDTH))
	behind := draw.split_right(&row, ui.columns(c, TIME_WIDTH))
	if to, slide := ui.slider(c, row, place, end); end != 0 && slide != .None {
		place = to
		if slide == .Done {
			place_set(to)
		}
	}
	for mark, side in g_marks { // the part between them stands out
		if mark.set && end != 0 {
			x := row.x + int(min(mark.place, end) * u64(row.w) / end)
			draw.fill(c.surface, {clamp(x, row.x, row.x + row.w - theme.GAP_IN), row.y, theme.GAP_IN, row.h}, theme.OK if side == 0 else theme.ERR)
		}
	}
	time_text(&left, place)
	if end != 0 {
		time_text(&right, end)
	}
	ui.label(c, before, ui.phrase_text(&left))
	ui.label(c, behind, ui.phrase_text(&right), theme.MUTED_HI, .Right)

	@(static, rodata) REPEATS := [Repeat]string{.Off = "l repeat off", .All = "l repeat all", .One = "l repeat one"}
	Button :: struct {
		text: string,
		key:  keys.Key,
	}
	for b in ([?]Button{{"p prev", 'p'}, {"Space pause" if g_playing else "Space play ", ' '}, {"n next", 'n'}, {"z shuffled" if g_shuffled else "z in order", 'z'}, {REPEATS[g_repeat], 'l'}}) {
		if r.w < ui.columns(c, len(b.text) + 2) {
			continue
		}
		if ui.button(c, draw.split_left(&r, ui.columns(c, len(b.text) + 2)), b.text) {
			action = b.key
		}
	}
	draw.split_left(&r, theme.GAP_OUT)
	VOLUME_WIDTH, PERCENT_WIDTH :: 12, 5
	if r.w >= ui.columns(c, VOLUME_WIDTH + PERCENT_WIDTH + 2) {
		percent: ui.Phrase
		ui.phrase_number(&percent, u64(g_volume))
		ui.phrase_add(&percent, "%")
		ui.label(c, draw.split_right(&r, ui.columns(c, PERCENT_WIDTH)), ui.phrase_text(&percent), theme.MUTED_HI, .Right)
		slide := draw.split_right(&r, ui.columns(c, VOLUME_WIDTH))
		if to, moved := ui.slider(c, slide, u64(g_volume), 100); moved != .None {
			volume_set(int(to))
		}
		draw.split_right(&r, theme.GAP_OUT)
	}
	for hint in ([?]string{" [ ] part  x save it " if video_shown() else "", " Left Right 5 s ", " + - volume ", " Tab queue " if g_track_count > 1 else "", " q quit "}) {
		if r.w >= ui.columns(c, len(hint)) {
			ui.label_next(c, &r, hint, theme.MUTED)
		}
	}
	return
}
