package tracker

import "lib:draw"
import "lib:encoding/hex"
import "lib:ipc"
import "lib:media/music_ui"
import "lib:media/song"
import "lib:media/synth"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

// From top to bottom: the song and what it sounds like, the order of its patterns, how to write, the pattern, and at its side
// the sounds.

CELL_COLUMNS   :: 14 // "C-4 05 64 F06", and one free
SOUNDS_COLUMNS :: 20
LOW_LINES      :: 20 // our choice

// Where the digits of each field stand in a cell, and how many
@(private="file", rodata)
g_columns := [Field][2]int {
	.Note = {0, 3}, .Instrument_10 = {4, 1}, .Instrument_1 = {5, 1}, .Volume_10 = {7, 1}, .Volume_1 = {8, 1},
	.Effect = {10, 1}, .Value_16 = {11, 1}, .Value_1 = {12, 1},
}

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
	is_low := area.h < LOW_LINES * ui.line_height(c) // then the pattern is worth more than what has keys as well
	song_draw(c, draw.split_top(&area, (1 if is_low else 3) * ui.line_height(c) + 2 * theme.PADDING))
	draw.split_top(&area, theme.GAP_OUT)
	if !g_shows_sound {
		order_draw(c, &area)
		if !is_low {
			tools_draw(c, &area)
		}
	}
	app.g_meanwhile()
	if area.w >= ui.columns(c, 4 * CELL_COLUMNS + SOUNDS_COLUMNS) {
		sounds_draw(c, draw.split_right(&area, ui.columns(c, SOUNDS_COLUMNS)))
		draw.split_right(&area, theme.GAP_OUT)
	}
	if g_shows_sound {
		sound_page_draw(c, area)
	} else {
		pattern_draw(c, area)
	}

	if g_question != .None {
		answer_take(ui.dialog(c, "Lose what is not saved?", file_name(), "Lose it (y)"))
	}
	title: ui.Phrase
	if g_file_is_there || g_changed {
		ui.phrase_add(&title, file_name(), " [+]" if g_changed else "")
	} else {
		ui.phrase_add(&title, "tracker")
	}
	ipc.window_title(ui.phrase_text(&title))
}

@(private="file")
status_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	r := ui.status_bar(c, area)
	if g_export.out.runs {
		text: ui.Phrase
		ui.phrase_add(&text, "Writing the file: ")
		ui.phrase_number(&text, u64(export_percent()))
		ui.phrase_add(&text, " %. Ctrl+E gives it up")
		ui.label(c, r, ui.phrase_text(&text), theme.ACCENT)
		return
	}
	if g_message.count > 0 {
		ui.label(c, r, ui.phrase_text(&g_message), theme.ERR if g_message_wrong else theme.FG)
		return
	}
	if g_shows_sound {
		ui.label(c, r, "Letters play it. Pull the points of the curves and the sliders", theme.MUTED)
		return
	}
	text := ""
	cell := cell_here()
	switch g_field {
	case .Note:                         text = "Letters are notes, 1 ends one, Space plays, F3 makes sounds. Right goes to the sound, volume and effect"
	case .Instrument_10, .Instrument_1: text = "The number of the sound"
	case .Volume_10, .Volume_1:         text = "The volume, up to 64"
	case .Effect, .Value_16, .Value_1:  text = effect_text(cell)
	}
	ui.label(c, r, text, theme.MUTED)
}

@(private="file")
effect_text :: proc "contextless" (cell: song.Cell) -> string {
	if cell.effect == 0 && cell.value == 0 {
		return "0 arpeggio, 1 up, 2 down, 3 to the note, 4 vibrato, 7 tremolo, 9 offset, A volume, B place, D next, E more, F speed"
	}
	#partial switch song.Effect(cell.effect) {
	case .Arpeggio:     return "0: two more notes, so many half tones above"
	case .Slide_Up:     return "1: slides up, in sixteenths of a half tone each tick"
	case .Slide_Down:   return "2: slides down, in sixteenths of a half tone each tick"
	case .Slide_To:     return "3: slides to the note beside it, in sixteenths of a half tone each tick"
	case .Vibrato:      return "4: vibrato, how fast and how far"
	case .Slide_To_And_Volume: return "5: goes on sliding to the note, with the volume as A"
	case .Vibrato_And_Volume:  return "6: goes on with the vibrato, with the volume as A"
	case .Tremolo:      return "7: the volume swings, how fast and how far"
	case .Offset:       return "9: the recording begins so many times 256 frames later"
	case .Extended:     return "E1 E2 a bit up or down, E9 again and again, EA EB volume, EC cut, ED later, in ticks"
	case .Volume_Slide: return "A: louder by the first digit each tick, or softer by the second one"
	case .Order_Jump:   return "B: goes on at that place of the order, from 00"
	case .Break:        return "D: goes on with the next pattern, at that row"
	case .Speed:        return "F: ticks in a row up to 1F, and above that the tempo"
	}
	return "There is no such effect"
}

number_of :: proc "contextless" (value: int, least := 1) -> string {
	@(static) text: ui.Phrase
	text = {}
	ui.phrase_number(&text, u64(value), least)
	return ui.phrase_text(&text)
}

// What the song is called, and the wave that is heard now
@(private="file")
song_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	inner := ui.panel(c, r, theme.SURFACE)
	left := draw.split_left(&inner, min(ui.columns(c, 34), inner.w / 2))
	draw.split_left(&inner, theme.PADDING)
	name := ui.line_take(c, &left)
	if g_naming {
		ui.text_input(c, name, "Name: ", &g_name)
	} else {
		title := synth.patch_name(&g_song.patches[g_instrument]) if g_shows_sound else song.title_text(&g_song)
		ui.label(c, name, title if title != "" else "No name yet", theme.FG_HI if title != "" else theme.MUTED)
	}
	ui.label(c, ui.line_take(c, &left), "Enter keeps it" if g_naming else "F2 gives it another name", theme.MUTED)
	text: ui.Phrase
	ui.phrase_add(&text, "Pattern ")
	ui.phrase_number(&text, u64(pattern_here() + 1))
	ui.phrase_add(&text, ", place ")
	ui.phrase_number(&text, u64(g_place + 1))
	ui.phrase_add(&text, " of ")
	ui.phrase_number(&text, u64(g_song.order_count))
	ui.label(c, left, ui.phrase_text(&text))
	music_ui.scope_draw(c.surface, inner, synth.is_silent(&g_voices))
}

// The patterns in their order. What does not fit is left out so that the one with the cursor is seen.
@(private="file")
order_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	row := draw.split_top(area, ui.line_height(c) + theme.GAP_IN)
	draw.split_top(area, theme.GAP_IN)
	ui.label(c, draw.split_left(&row, ui.columns(c, 7)), "Order", theme.MUTED_HI)
	width := ui.columns(c, 4)
	fits := max((row.w + theme.GAP_IN) / (width + theme.GAP_IN), 1)
	first := clamp(g_place - fits / 2, 0, max(g_song.order_count - fits, 0))
	for place in first ..< min(first + fits, g_song.order_count) {
		r := draw.split_left(&row, width)
		draw.split_left(&row, theme.GAP_IN)
		if music_ui.key_button(c, r, number_of(int(g_song.order[place]) + 1), place == g_place) {
			place_set(place)
		}
	}
}

@(private="file")
tools_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	f: music_ui.Flow
	place :: proc "contextless" (c: ^ui.Context, f: ^music_ui.Flow, area: ^draw.Rect, columns: int) -> draw.Rect {
		return music_ui.flow_next(c, f, area, ui.columns(c, columns))
	}
	if music_ui.key_button(c, place(c, &f, area, 13), "Space: stop" if g_plays else "Space: play", g_plays && !g_player.stays) {
		play_toggle(stays = false)
	}
	if music_ui.key_button(c, place(c, &f, area, 16), "Enter: pattern", g_plays && g_player.stays) {
		play_toggle(stays = true)
	}
	if music_ui.key_button(c, place(c, &f, area, 10), "F3 sound") {
		sound_page_toggle()
	}
	if music_ui.key_button(c, place(c, &f, area, 8), "F6 new") {
		pattern_new()
	}
	if music_ui.key_button(c, place(c, &f, area, 10), "F7 again") {
		pattern_again()
	}
	if music_ui.key_button(c, place(c, &f, area, 9), "F8 copy") {
		pattern_copy()
	}
	if music_ui.key_button(c, place(c, &f, area, 11), "F9 remove") {
		place_remove()
	}
	text: ui.Phrase
	ui.phrase_add(&text, "F4 step ", number_of(g_step))
	if music_ui.key_button(c, place(c, &f, area, 11), ui.phrase_text(&text)) {
		step_next()
	}
	if by := arrows_draw(c, place(c, &f, area, 14), "Octave ", number_of(g_octave)); by != 0 {
		octave_set(g_octave + by)
	}
	if by := arrows_draw(c, place(c, &f, area, 13), "Speed ", number_of(g_song.speed)); by != 0 {
		speeds_set(g_song.tempo, clamp(g_song.speed + by, 1, song.SPEED_MOST))
	}
	tempo := place(c, &f, area, 21)
	ui.label(c, draw.split_left(&tempo, ui.columns(c, 6)), "Tempo", theme.MUTED_HI)
	ui.label(c, draw.split_right(&tempo, ui.columns(c, 4)), number_of(g_song.tempo), align = .Right)
	value, slide := ui.slider(c, tempo, u64(g_song.tempo - song.TEMPO_LEAST), song.TEMPO_MOST - song.TEMPO_LEAST)
	if now := int(value) + song.TEMPO_LEAST; slide != .None && now != g_song.tempo {
		speeds_set(now, g_song.speed)
	}
	if music_ui.key_button(c, place(c, &f, area, 12), "Ctrl+O open") {
		ask(.Open)
	}
	if music_ui.key_button(c, place(c, &f, area, 12), "Ctrl+S save") {
		song_save()
	}
	if music_ui.key_button(c, place(c, &f, area, 15), "Ctrl+E export", g_export.out.runs) {
		export_begin()
	}
	if music_ui.key_button(c, place(c, &f, area, 18), "Ctrl+R recording") {
		app.choose_open(RECORDING_ENDINGS)
	}
	draw.split_top(area, theme.GAP_OUT)
}

// -1 or 1 if one of the arrows is pressed
arrows_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, name, value: string) -> (by: int) {
	r := r
	draw.rounded_box(c.surface, r, theme.RADIUS, 1, theme.SURFACE, theme.BORDER)
	text: ui.Phrase
	ui.phrase_add(&text, name, value)
	if ui.button(c, draw.split_left(&r, ui.columns(c, 3)), "←") {
		by = -1
	}
	if ui.button(c, draw.split_right(&r, ui.columns(c, 3)), "→") {
		by = 1
	}
	ui.label(c, r, ui.phrase_text(&text), align = .Center)
	return
}

@(private="file")
sounds_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	rest := r
	ui.label(c, ui.line_take(c, &rest), "Ctrl+Up, Ctrl+Down", theme.MUTED_HI)
	rows := clamp(rest.h / ui.line_height(c), 1, song.INSTRUMENTS)
	first := clamp(g_instrument - rows / 2, 0, song.INSTRUMENTS - rows)
	for &p, n in g_song.patches[first:][:rows] {
		i := first + n
		row := ui.line_take(c, &rest)
		text: ui.Phrase
		ui.phrase_number(&text, u64(i + 1), 2)
		ui.phrase_add(&text, " ", synth.patch_name(&p))
		is_picked := i == g_instrument
		if ui.button(c, row, "", is_picked) {
			instrument_set(i)
		}
		draw.split_left(&row, ui.columns(c, 1) / 2)
		is_untouched := i >= synth.PRESETS && p == song.patch_start(i) && len(g_song.samples[i].frames) == 0
		ui.label(c, row, ui.phrase_text(&text), theme.ON_ACCENT if is_picked else theme.MUTED if is_untouched else theme.FG)
	}
}

@(private="file")
pattern_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	line, width := ui.line_height(c), ui.columns(c, CELL_COLUMNS)
	rest := r
	head := ui.line_take(c, &rest)
	numbers := ui.columns(c, 3)
	draw.split_left(&head, numbers)
	tracks := clamp((r.w - numbers) / width, 1, song.TRACKS)
	first := clamp(g_track - tracks / 2, 0, song.TRACKS - tracks)
	rows := clamp(rest.h / line, 1, song.ROWS)
	if draw.contains(r, c.pointer) && c.wheel != 0 {
		row_move(clamp(g_row - 3 * c.wheel, 0, song.ROWS - 1) - g_row)
	}
	top := clamp(g_row - rows / 2, 0, song.ROWS - rows)

	for track in first ..< first + tracks {
		text: ui.Phrase
		muted := track in g_player.muted
		ui.phrase_add(&text, "Track ")
		ui.phrase_number(&text, u64(track + 1))
		ui.phrase_add(&text, " off" if muted else "")
		if ui.button(c, draw.split_left(&head, width), ui.phrase_text(&text), color = theme.MUTED if muted else theme.MUTED_HI) {
			song.mute(&g_player, track)
		}
	}
	pattern := &g_song.patterns[pattern_here()]
	for row in top ..< top + rows {
		at := ui.line_take(c, &rest)
		ground := theme.SELECTED if row == g_row else theme.HOVER if g_plays && g_shown.place == g_place && g_shown.row == row else theme.SURFACE if row % 4 == 0 else theme.BG
		if ground != theme.BG {
			draw.fill(c.surface, {at.x, at.y, numbers + tracks * width, at.h}, ground)
		}
		ui.label(c, draw.split_left(&at, numbers), number_of(row, 2), theme.FG if row % 16 == 0 else theme.MUTED)
		for track in first ..< first + tracks {
			place := draw.split_left(&at, width)
			if ui.clicked(c, place) {
				g_row, g_track = row, track
				column := (c.pointer.x - place.x) * CELL_COLUMNS / width
				for field in Field {
					if column >= g_columns[field][0] {
						g_field = field
					}
				}
			}
			cell_draw(c, place, pattern[row][track], row == g_row && track == g_track, track in g_player.muted)
		}
	}
}

@(private="file")
cell_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, cell: song.Cell, here, muted: bool) {
	text := [CELL_COLUMNS - 1]u8{0 ..< CELL_COLUMNS - 1 = '.'}
	text[3], text[6], text[9] = ' ', ' ', ' '
	if cell.key != 0 {
		name: [3]u8
		copy(text[:], song.key_text(cell.key, &name))
	}
	two :: proc "contextless" (into: []u8, value: u8) {
		into[0], into[1] = '0' + value / 10, '0' + value % 10
	}
	if cell.instrument != 0 {
		two(text[4:], cell.instrument)
	}
	if cell.volume != 0 {
		two(text[7:], cell.volume - 1)
	}
	if cell.effect != 0 || cell.value != 0 {
		text[10], text[11], text[12] = hex.digit(cell.effect, true), hex.digit(cell.value >> 4, true), hex.digit(cell.value, true)
	}
	column := ui.columns(c, 1)
	if cell == {} {
		ui.label(c, r, string(text[:]), theme.BORDER_HI)
	} else {
		ui.label(c, r, string(text[:3]), theme.MUTED if muted || cell.key == 0 else theme.FG_HI)
		ui.label(c, {r.x + 4 * column, r.y, r.w - 4 * column, r.h}, string(text[4:]), theme.MUTED if muted else theme.MUTED_HI)
	}
	if here {
		place := g_columns[g_field]
		box := draw.Rect{r.x + place[0] * column, r.y, place[1] * column, r.h}
		draw.fill(c.surface, box, theme.ACCENT)
		ui.label(c, box, string(text[place[0]:][:place[1]]), theme.ON_ACCENT)
	}
}
