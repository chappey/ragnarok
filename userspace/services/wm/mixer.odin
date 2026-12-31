package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:sys"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

/*
The mixer, below the speaker in the bar: how loud all is, and each program that has played something. The sound service
does it, and lists the streams in ours. A program can say a wrong window there, which only gives it a wrong name.
[doc:services/06-audio#6] (6.2)
*/

MIXER_COLUMNS :: 44 // our choice, as are all of these
MIXER_LOOK_US :: u64(100_000) // how often to look what plays, while it is open
MIXER_SAID_US :: u64(500_000) // so long our own word counts, until the service has taken it
MIXER_STEP    :: 5 // percent

Mixer_Row :: struct {
	id, window: u32,
	place:      int, // in the list of the service
	percent:    int,
	plays:      bool, // right now
}

g_mixer: struct {
	rows:   [ipc.CLIENTS_MOST]Mixer_Row,
	count:  int,
	volume: int, // of all, as last drawn
	picked: int, // by the keys: 0 is all, and then come the rows. -1: none
	// What we know of a stream beyond what the service tells, by its place there
	known:  [ipc.CLIENTS_MOST]struct {
		id:       u32,
		loud:     int, // before it was muted
		said:     int, // what we have asked for
		until_us: u64,
	},
}

mixer_open :: proc "contextless" () {
	g_mixer.picked = -1
	mixer_read(ipc.now_us())
	mixer_place()
}

// Takes what is new, unless a slider is held: the rows must not move away below it.
mixer_look :: proc "contextless" (now: u64) {
	if g_menu != .Sound || g_menu_ui.down {
		return
	}
	m := &g_mixer
	rows, count := m.rows, m.count
	mixer_read(now)
	if count != m.count {
		m.picked = min(m.picked, m.count)
		mixer_place()
	} else if rows == m.rows && m.volume == g_volume {
		return
	}
	menu_draw()
}

@(private = "file")
mixer_read :: proc "contextless" (now: u64) {
	m := &g_mixer
	m.rows, m.count = {}, 0
	most := (area(g_workspace_under).h - mixer_height(0)) / mixer_step()
	for &from, place in g_sound.heard {
		h := intrinsics.volatile_load(&from)
		if h.id == 0 || h.last_us == 0 || m.count >= most {
			continue
		}
		k := &m.known[place]
		if k.id != h.id {
			k^ = {id = h.id, loud = 100}
		}
		percent := k.said if now < k.until_us else int(min(h.percent, 100))
		m.rows[m.count] = {h.id, h.window, place, percent, now < h.last_us + 500_000}
		m.count += 1
	}
}

// From one stream to the next
@(private = "file")
mixer_step :: proc "contextless" () -> int {
	return 2 * (g_text.height + theme.GAP_IN) + theme.GAP_OUT
}

@(private = "file")
mixer_height :: proc "contextless" (streams: int) -> int {
	below := streams * mixer_step() - theme.GAP_OUT if streams > 0 else g_text.height + theme.GAP_IN // or a word about that
	return 4 * theme.PADDING + mixer_step() + theme.GAP_OUT + 1 + below
}

@(private = "file")
mixer_place :: proc "contextless" () {
	popover_place(.Volume, MIXER_COLUMNS * g_text.width, mixer_height(g_mixer.count))
}

// Number 0 is the volume of all.
@(private = "file")
mixer_percent :: proc "contextless" (number: int) -> int {
	return g_volume if number == 0 else g_mixer.rows[number - 1].percent
}

@(private = "file")
mixer_set :: proc "contextless" (number, wish: int) {
	percent := clamp(wish, 0, 100)
	if percent == mixer_percent(number) {
		return
	}
	if number == 0 {
		volume_wish(percent)
		return
	}
	row := &g_mixer.rows[number - 1]
	k := &g_mixer.known[row.place]
	row.percent, k.said, k.until_us = percent, percent, ipc.now_us() + MIXER_SAID_US
	intrinsics.atomic_store(&g_sound.wish, u64(row.id) << 32 | u64(percent + 1))
	sys.event_raise(g_sound_peer)
}

@(private = "file")
mixer_mute :: proc "contextless" (number: int) {
	if number == 0 {
		volume_mute()
		return
	}
	k := &g_mixer.known[g_mixer.rows[number - 1].place]
	if percent := mixer_percent(number); percent > 0 {
		k.loud = percent
		mixer_set(number, 0)
	} else {
		mixer_set(number, k.loud)
	}
}

mixer_key :: proc "contextless" (key: keys.Key) {
	m := &g_mixer
	switch key {
	case keys.ESCAPE, 'q':
		menu_close()
		return
	case keys.DOWN, 'j', '\t': m.picked = min(m.picked + 1, m.count)
	case keys.UP, 'k':         m.picked = max(m.picked - 1, 0)
	case keys.LEFT, 'h':       mixer_set(max(m.picked, 0), mixer_percent(max(m.picked, 0)) - MIXER_STEP)
	case keys.RIGHT, 'l':      mixer_set(max(m.picked, 0), mixer_percent(max(m.picked, 0)) + MIXER_STEP)
	case 'm', ' ':             mixer_mute(max(m.picked, 0))
	case:                      return
	}
	menu_draw()
}

// What was clicked changes what is above it, so it is drawn once more then.
mixer_draw :: proc "contextless" () {
	for mixer_paint() {
	}
}

@(private = "file")
mixer_paint :: proc "contextless" () -> (changed: bool) {
	c, m := &g_menu_ui, &g_mixer
	area := popover_begin(c)
	defer popover_end(c)
	m.volume = g_volume
	changed = mixer_row_draw(c, &area, 0, "Volume", "", true)
	line := draw.split_top(&area, theme.GAP_OUT + 1)
	draw.fill(c.surface, {line.x, line.y, line.w, 1}, theme.LINE)
	if m.count == 0 {
		ui.label(c, ui.line_take(c, &area), "No program has played anything", theme.MUTED_HI)
	}
	for row, i in m.rows[:m.count] {
		name, title := "a program without a window", ""
		if row.window == ipc.AGENDA_SOUND {
			name, title = "clock", "alarms and reminders"
		}
		text: [48]u8
		for &w in g_windows {
			if w.shared != nil && w.id == row.window {
				name = ipc.name_text(&w.name)
				all := intrinsics.volatile_load(&w.shared.title)
				count := copy(text[:], all[:min(intrinsics.volatile_load(&w.shared.title_count), len(all))])
				ascii_keep(text[:count])
				title = string(text[:count])
			}
		}
		changed |= mixer_row_draw(c, &area, i + 1, name, title if title != name else "", row.plays)
	}
	return
}

// Two lines: the name, and below it a button to mute it and the slider.
@(private = "file")
mixer_row_draw :: proc "contextless" (c: ^ui.Context, area: ^Rect, number: int, name, title: string, plays: bool) -> (changed: bool) {
	r := draw.split_top(area, 2 * ui.line_height(c))
	draw.split_top(area, theme.GAP_OUT)
	if number == g_mixer.picked {
		draw.rounded_rect(c.surface, draw.inset(r, -theme.GAP_IN), theme.RADIUS, theme.HOVER)
	}
	before := mixer_percent(number)
	if c.wheel != 0 && draw.contains(r, c.pointer) {
		mixer_set(number, before + MIXER_STEP * c.wheel)
	}
	head := draw.split_top(&r, ui.line_height(c))
	size := icon_size()
	mute := draw.split_left(&r, size + 2 * theme.GAP_IN)
	draw.split_left(&r, theme.GAP_OUT)
	if ui.button(c, mute, "") {
		mixer_mute(number)
	}
	shown := mixer_percent(number)
	if value, slide := ui.slider(c, r, u64(shown), 100, theme.ACCENT if shown > 0 else theme.MUTED); slide != .None {
		mixer_set(number, int(value))
	}
	percent := mixer_percent(number)
	speaker_draw(c.surface, mute.x + theme.GAP_IN, mute.y + (mute.h - size) / 2, size, percent)

	text: ui.Phrase
	ui.phrase_number(&text, u64(percent))
	ui.phrase_add(&text, "%")
	ui.label(c, draw.split_right(&head, ui.columns(c, 6)), ui.phrase_text(&text) if percent > 0 else "muted", theme.MUTED_HI, .Right)
	ui.label_next(c, &head, name, theme.ACCENT if number == 0 else theme.FG_HI if plays else theme.MUTED_HI)
	draw.split_left(&head, 2 * g_text.width)
	draw.split_right(&head, g_text.width)
	ui.label(c, head, title, theme.MUTED)
	return percent != before
}
