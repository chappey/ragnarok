package tracker

import "lib:draw"
import "lib:media/song"
import "lib:media/studio"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

// The page with all that makes up the sound that is picked. The letters only play here, and a change is heard in the song at once.

g_shows_sound: bool
g_scroll: studio.Scroll

sound_page_toggle :: proc "contextless" () {
	heard_end_all()
	g_naming = false
	g_shows_sound = !g_shows_sound
	message_set("")
}

// All but its name as it was made. Undo brings it back.
sound_reset :: proc "contextless" () {
	original := song.patch_start(g_instrument)
	sound_set(original.values, together = false)
}

sound_page_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	all := studio.scroll_begin(c, &g_scroll, area)
	defer studio.scroll_end(c, &g_scroll, all)
	f: studio.Flow
	if studio.key_button(c, studio.flow_next(c, &f, &all, ui.columns(c, 10)), "F3 notes") {
		sound_page_toggle()
	}
	if studio.key_button(c, studio.flow_next(c, &f, &all, ui.columns(c, 13)), "Space: stop" if g_plays else "Space: play", g_plays) {
		play_toggle(stays = false)
	}
	if by := arrows_draw(c, studio.flow_next(c, &f, &all, ui.columns(c, 14)), "Octave ", number_of(g_octave)); by != 0 {
		octave_set(g_octave + by)
	}
	if by := arrows_draw(c, studio.flow_next(c, &f, &all, ui.columns(c, 14)), "Sound ", number_of(g_instrument + 1)); by != 0 {
		instrument_set(g_instrument + by)
	}
	original := song.patch_start(g_instrument) // always there, as nothing below may move while a point is pulled
	is_changed := original.values != g_song.patches[g_instrument].values
	if studio.key_button(c, studio.flow_next(c, &f, &all, ui.columns(c, 22)), "Back to the original", color = theme.WARN if is_changed else theme.MUTED) && is_changed {
		sound_reset()
	}
	if studio.key_button(c, studio.flow_next(c, &f, &all, ui.columns(c, 18)), "Ctrl+R recording") {
		app.choose_open(RECORDING_ENDINGS)
	}
	draw.split_top(&all, theme.GAP_OUT)

	recording_draw(c, &all)
	app.g_meanwhile()
	p := g_song.patches[g_instrument]
	changed := studio.envelopes_draw(c, &all, &p)
	app.g_meanwhile()
	changed |= studio.knobs_draw(c, &all, &p)
	app.g_meanwhile()
	if changed {
		sound_set(p.values, together = true)
	}
}
