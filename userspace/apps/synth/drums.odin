package synth_app

import "lib:draw"
import "lib:ipc"
import "lib:media/drums"
import "lib:media/music_ui"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

// The drum machine: a second page of the window, on the same clock as the loops, which goes on behind the first one.

g_drums: drums.Beat
g_drums_heard: drums.Beat // the same, but with one pattern in its chain if only that is to be heard
g_drums_shown: bool // instead of the piano
g_drums_play: bool
g_drums_chained: bool
g_drums_write: bool // hits go into the pattern that is heard
g_pattern: int // the one that is shown
g_cursor: [2]int // step and drum
g_rows: struct {top, height: int} // of the drums, in all that the middle can show
g_paint: struct { // while the button is down
	on:   bool,
	drum: int,
	hit:  drums.Hit,
}

// Usages of the lower row, from left to right. HID Usage Tables 1.7, 10
@(private="file", rodata)
g_hitters := [drums.DRUMS]struct {usage: u8, text: string} {
	{0x1D, "Z"}, {0x1B, "X"}, {0x06, "C"}, {0x19, "V"}, {0x05, "B"}, {0x11, "N"}, {0x10, "M"}, {0x36, ","},
}

@(private="file", rodata)
g_pads := [drums.DRUMS]ipc.Pad_Button{.South, .West, .East, .North, .Shoulder_Right, .Shoulder_Left, .Trigger_Left, .Trigger_Right}

drums_reset :: proc "contextless" () {
	drums.start(&g_drums)
	drums_opened()
}

// Another one is in its place.
drums_opened :: proc "contextless" () {
	g_drums_play, g_drums_write, g_paint.on = false, false, false
	g_drums_chained = g_drums.chain_count > 1
	g_pattern = int(g_drums.chain[0])
	g_past = {}
	drums_sync()
}

// Before anything is played or asked: what is heard follows what was changed.
drums_sync :: proc "contextless" () {
	g_drums_heard = g_drums
	if !g_drums_chained {
		g_drums_heard.chain_count, g_drums_heard.chain[0] = 1, u8(g_pattern)
	}
	g_player.beat = &g_drums_heard if g_drums_play else nil
	g_player.drums_beat = g_beat
}

drums_toggle :: proc "contextless" () {
	if !g_drums_play {
		if !song_runs() {
			song_begin()
		} else { // with what counts already
			unit := g_round if g_round != 0 else 4 * g_beat
			g_player.drums_from = g_player.song / unit * unit
		}
	}
	g_drums_play = !g_drums_play
	g_drums_write &= g_drums_play
	drums_sync()
}

drums_page :: proc "contextless" () {
	piano_release()
	g_drums_shown = !g_drums_shown
	message_set("Space plays, and the keys Z to , hit the drums" if g_drums_shown else "")
}

drum_of :: proc "contextless" (event: ipc.Event) -> (drum: int, ok: bool) {
	for hitter, i in g_hitters {
		if event.kind == .Key && g_drums_shown && event.code == hitter.usage || event.kind == .Pad && event.code == u8(g_pads[i]) {
			return i, true
		}
	}
	return
}

// By hand. It is written where it was meant, in the step that is nearest to what was heard.
drum_play :: proc "contextless" (drum: int) {
	drums.drum_hit(&g_player.kit, &g_drums, &g_synth, drum)
	heard := song_heard() - g_player.drums_from
	if !g_drums_write || !g_drums_play || heard < 0 {
		return
	}
	at := drums.place_at(&g_drums_heard, heard, g_beat)
	if at.left < at.since {
		at = drums.place_at(&g_drums_heard, heard + at.left, g_beat)
	}
	to := &g_drums.patterns[g_drums_heard.chain[at.link]].hits[drum][at.step]
	if to^ == .None {
		past_keep()
		to^ = .Plain
		drums_sync()
	}
}

// -- Undo: patterns and the chain --

PAST_MOST :: 32 // our choice

@(private="file")
Past :: struct {
	patterns:    [drums.PATTERNS]drums.Pattern,
	chain:       [drums.CHAIN_MOST]u8,
	chain_count: int,
}

@(private="file")
g_past: struct {
	items:     [PAST_MOST + 1]Past,
	at, count: int, // `at` were made and not taken back, of `count`
}

@(private="file")
now_get :: proc "contextless" () -> Past {
	return {g_drums.patterns, g_drums.chain, g_drums.chain_count}
}

// To be called before each change
@(private="file")
past_keep :: proc "contextless" () {
	p := &g_past
	if p.at == PAST_MOST {
		copy(p.items[:], p.items[1:])
		p.at -= 1
	}
	p.items[p.at] = now_get()
	p.at += 1
	p.count = p.at
	g_changed = true
}

@(private="file")
past_go :: proc "contextless" (by: int) {
	p := &g_past
	if p.at + by < 0 || p.at + by > p.count {
		message_set("There is nothing to take back" if by < 0 else "There is nothing to do again")
		return
	}
	if by < 0 && p.at == p.count {
		p.items[p.at] = now_get()
	}
	p.at += by
	item := &p.items[p.at]
	g_drums.patterns, g_drums.chain, g_drums.chain_count = item.patterns, item.chain, item.chain_count
	g_changed = true
	pattern_show(g_pattern)
	message_set("")
}

// -- What the keys and buttons do --

@(private="file")
hit_toggle :: proc "contextless" (drum, step: int, loud: bool) -> drums.Hit {
	to := &g_drums.patterns[g_pattern].hits[drum][step]
	past_keep()
	wanted := drums.Hit.Loud if loud else drums.Hit.Plain
	to^ = .None if to^ == wanted || !loud && to^ != .None else wanted
	return to^
}

@(private="file")
pattern_show :: proc "contextless" (number: int) {
	g_pattern = number
	g_cursor.x = min(g_cursor.x, g_drums.patterns[number].steps - 1)
}

@(private="file")
pattern_clear :: proc "contextless" () {
	if !drums.is_empty(&g_drums.patterns[g_pattern]) {
		past_keep()
		g_drums.patterns[g_pattern].hits = {}
		message_set("Cleared. Ctrl+Z brings it back")
	}
}

@(private="file")
steps_toggle :: proc "contextless" () {
	past_keep()
	p := &g_drums.patterns[g_pattern]
	p.steps = 16 if p.steps == drums.STEPS_MOST else drums.STEPS_MOST
	pattern_show(g_pattern)
}

@(private="file")
chain_add :: proc "contextless" () {
	if g_drums.chain_count == drums.CHAIN_MOST {
		message_set("The chain is full", wrong = true)
		return
	}
	past_keep()
	g_drums.chain[g_drums.chain_count] = u8(g_pattern)
	g_drums.chain_count += 1
	g_drums_chained = true
}

@(private="file")
chain_cut :: proc "contextless" () {
	if g_drums.chain_count > 1 {
		past_keep()
		g_drums.chain_count -= 1
		g_drums.chain[g_drums.chain_count] = 0
	}
}

@(private="file")
write_toggle :: proc "contextless" () {
	g_drums_write = !g_drums_write
	if g_drums_write && !g_drums_play {
		drums_toggle()
	}
	message_set("What you hit is written into the step that you hear" if g_drums_write else "")
}

// A low window shows only some of the drums.
@(private="file")
cursor_reveal :: proc "contextless" () {
	top := g_rows.top + g_cursor.y * g_rows.height
	g_scroll.at = clamp(g_scroll.at, top + g_rows.height - g_scroll.area.h, top)
}

// False if the key means the same as on the other page.
drums_key :: proc "contextless" (key: keys.Key) -> bool {
	p := &g_drums.patterns[g_pattern]
	switch key {
	case ' ':                         drums_toggle()
	case keys.TAB:                    write_toggle()
	case keys.UP:                     g_cursor.y = (g_cursor.y + drums.DRUMS - 1) % drums.DRUMS
	case keys.DOWN:                   g_cursor.y = (g_cursor.y + 1) % drums.DRUMS
	case keys.LEFT:                   g_cursor.x = (g_cursor.x + p.steps - 1) % p.steps
	case keys.RIGHT:                  g_cursor.x = (g_cursor.x + 1) % p.steps
	case keys.ENTER:                  hit_toggle(g_cursor.y, g_cursor.x, app.shift_held())
	case keys.BACKSPACE:              pattern_clear()
	case '1' ..= '0' + drums.PATTERNS: pattern_show(int(key - '1'))
	case '+', '=':                    chain_add()
	case '-':                         chain_cut()
	case keys.F5:                     g_drums_chained = !g_drums_chained
	case keys.F6:                     steps_toggle()
	case keys.CONTROL | 'z':          past_go(-1)
	case keys.CONTROL | 'y':          past_go(1)
	case keys.ESCAPE:                 drums_page()
	case '`', '~', keys.F2: // of the other page
	case:                             return false
	}
	switch key {
	case keys.UP, keys.DOWN, keys.LEFT, keys.RIGHT, keys.ENTER: cursor_reveal()
	}
	drums_sync()
	return true
}

// -- The page --

drums_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	defer drums_sync()
	f: music_ui.Flow
	place :: proc "contextless" (c: ^ui.Context, f: ^music_ui.Flow, area: ^draw.Rect, columns: int) -> draw.Rect {
		return music_ui.flow_next(c, f, area, ui.columns(c, columns))
	}
	if music_ui.key_button(c, place(c, &f, area, 13), "Space: stop" if g_drums_play else "Space: play", g_drums_play) {
		drums_toggle()
	}
	if music_ui.key_button(c, place(c, &f, area, 25), "Tab: write what I play", g_drums_write) {
		write_toggle()
	}
	for i in 0 ..< drums.PATTERNS {
		digit := [1]u8{'1' + u8(i)}
		if music_ui.key_button(c, place(c, &f, area, 4), string(digit[:]), i == g_pattern, theme.MUTED if drums.is_empty(&g_drums.patterns[i]) else theme.FG) {
			pattern_show(i)
		}
	}
	if music_ui.key_button(c, place(c, &f, area, 14), "F6: 32 steps" if g_drums.patterns[g_pattern].steps == 32 else "F6: 16 steps") {
		steps_toggle()
	}
	if music_ui.key_button(c, place(c, &f, area, 18), "Backspace: clear") {
		pattern_clear()
	}
	tempo_draw(c, place(c, &f, area, 34))
	swing := place(c, &f, area, 34)
	ui.label(c, draw.split_left(&swing, ui.columns(c, 6)), "Swing", theme.MUTED_HI)
	text: ui.Phrase
	ui.phrase_number(&text, u64(g_drums.swing))
	ui.phrase_add(&text, " %")
	ui.label(c, draw.split_right(&swing, ui.columns(c, 13)), ui.phrase_text(&text), theme.FG, .Right)
	if value, slide := ui.slider(c, swing, u64(g_drums.swing - drums.SWING_LEAST), drums.SWING_MOST - drums.SWING_LEAST); slide != .None {
		g_drums.swing = int(value) + drums.SWING_LEAST
		g_changed = true
	}
	files_draw(c, &f, area)
	draw.split_top(area, theme.GAP_OUT)

	f = {}
	at := drums.Place{link = -1}
	if heard := song_heard() - g_player.drums_from; g_drums_play && heard >= 0 {
		at = drums.place_at(&g_drums_heard, heard, g_beat)
	}
	if music_ui.key_button(c, place(c, &f, area, 22), "F5: plays the chain" if g_drums_chained else "F5: plays this one", g_drums_chained) {
		g_drums_chained = !g_drums_chained
	}
	for link in 0 ..< g_drums.chain_count {
		digit := [1]u8{'1' + g_drums.chain[link]}
		if music_ui.key_button(c, place(c, &f, area, 3), string(digit[:]), g_drums_chained && link == at.link, theme.FG if g_drums_chained else theme.MUTED) {
			pattern_show(int(g_drums.chain[link]))
		}
	}
	if music_ui.key_button(c, place(c, &f, area, 7), "+ add") {
		chain_add()
	}
	if music_ui.key_button(c, place(c, &f, area, 8), "- less") {
		chain_cut()
	}
	draw.split_top(area, theme.GAP_OUT)

	heard_here := at.link >= 0 && int(g_drums_heard.chain[at.link]) == g_pattern
	g_rows = {area.y - g_scroll.area.y + g_scroll.at, ui.line_height(c) + 3 * theme.GAP_IN}
	for i in 0 ..< drums.DRUMS {
		row := draw.split_top(area, ui.line_height(c) + 2 * theme.GAP_IN)
		draw.split_top(area, theme.GAP_IN)
		drum_draw(c, row, i, at.step if heard_here else -1)
	}
	if !c.down {
		g_paint.on = false
	}
	ui.label(c, ui.line_take(c, area), "A click sets a step, with Shift a loud one. So does Enter where the frame is", theme.MUTED)
	draw.split_top(area, theme.GAP_OUT)
}

// The key that hits it, its name, which turns it off, how loud it is, and its steps
@(private="file")
drum_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, drum, heard: int) {
	row := r
	p := &g_drums.patterns[g_pattern]
	ui.label(c, draw.split_left(&row, ui.columns(c, 2)), g_hitters[drum].text, theme.MUTED_HI)
	muted := drum in g_drums.muted
	if music_ui.key_button(c, draw.split_left(&row, ui.columns(c, 12)), drums.g_drums[drum].name, color = theme.MUTED if muted else theme.FG) {
		g_drums.muted ~= {drum}
		g_changed = true
	}
	draw.split_left(&row, theme.GAP_OUT)
	if row.w > ui.columns(c, 56) {
		level := draw.split_left(&row, ui.columns(c, 10))
		draw.split_left(&row, theme.GAP_OUT)
		if value, slide := ui.slider(c, level, u64(g_drums.levels[drum]), drums.LEVEL_MOST, theme.MUTED if muted else theme.ACCENT); slide != .None {
			g_drums.levels[drum] = int(value)
			g_changed = true
		}
	}
	for step in 0 ..< p.steps {
		left, right := row.x + step * row.w / p.steps, row.x + (step + 1) * row.w / p.steps
		cell := draw.Rect{left, row.y, right - left - (2 if step % 4 != 3 else 4), row.h}
		if c.pressed && draw.contains(cell, c.pressed_at) {
			g_cursor = {step, drum}
			g_paint = {true, drum, hit_toggle(drum, step, app.shift_held())}
		} else if c.down && g_paint.on && g_paint.drum == drum && c.pointer.x >= left && c.pointer.x < right {
			p.hits[drum][step] = g_paint.hit // it belongs to the change that the press began
		}
		hit := p.hits[drum][step]
		ground := theme.SURFACE
		switch {
		case hit == .None:  ground = theme.BORDER if step == heard else theme.SURFACE
		case muted:         ground = theme.MUTED
		case step == heard: ground = theme.OK
		case hit == .Loud:  ground = theme.WARN
		case:               ground = theme.ACCENT
		}
		edge := theme.FG_HI if g_cursor == {step, drum} else theme.MUTED if step % 4 == 0 && hit == .None else theme.BORDER
		draw.rounded_box(c.surface, cell, min(theme.RADIUS, cell.w / 4), 1, ground, edge)
	}
}
