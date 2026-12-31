/*
What the user can choose for the whole desktop, each change of which is saved and seen at once. It reaches the one
file for that, the names of the pictures for behind the windows, and what it shows. [doc:services/40-settings#40]

  main.odin     keys, and what each row does
  save.odin     the file, and the pictures there are
  machine.odin  sound, network and telemetry
  view.odin     the window
  preview.odin  what a choice looks like
  picture.odin  the wallpaper in that
  about.odin    the system and the machine
  network.odin  how it is connected, and who can drive it from elsewhere
*/
package settings

import "lib:ipc"
import "lib:system/settings"
import "lib:time"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

Section :: enum {
	Appearance,
	Desktop,
	Time,
	Audio,
	Input,
	Files,
	Capture,
	Browse,
	Guide,
	Network,
	About,
}

// A line that can be changed.
Row :: enum {
	None,
	Theme,
	Font,
	Place,
	Floating,
	Wallpaper,
	Volume,
	Mute,
	Chime,
	Repeat_First,
	Repeat_Next,
	Mouse,
	Typing,
	City,
	Offset,
	Hours,
	Seconds,
	Opens,
	Rate,
	Height,
	Quality,
	Replay,
	Pointer,
	Gain,
	Countdown,
	Shelf,
	Raven,
	Tour,
	Remote,
	Key_Show,
	Key_New, // which only g_asks can be
	Key_Type,
	Restart,
	Power_Off,
}

@(rodata)
section_names := [Section]string {
	.Appearance = "Appearance",
	.Desktop    = "Bar & Desktop",
	.Time       = "Time",
	.Audio      = "Audio",
	.Input      = "Input",
	.Files      = "Files",
	.Capture    = "Capture",
	.Browse     = "Browse",
	.Guide      = "Guide",
	.Network    = "Network",
	.About      = "About",
}

SECOND :: u64(1_000_000)

g_settings: settings.Settings
g_sections := ui.List{count = len(Section)}
g_cities := ui.List{count = len(time.CITIES) + 1} // the first is none
g_row: Row // that the keys change. None: they go through the sections
g_typed: ui.Field // to try the keys
g_asks: Row // Restart, Power_Off or Key_New, while the user is asked if they mean it
g_message: string // what is wrong
g_ui: ui.Context

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "settings")
	if !file_find() {
		ipc.exit("Open it from the launcher: there it gets the file with the settings")
	}
	file_load()
	pictures_find()
	machine_open()
	at := 0
	if arg, given := ipc.arg_next(&at); given && arg == ipc.SETTINGS_NETWORK {
		g_sections.picked = int(Section.Network)
	}
	remote_ask(ipc.REMOTE_ASK)
	g_seen = ipc.fs_watch(g_file)
	due := u64(0)
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			if key != 0 {
				key_take(key)
				stale = true
			}
			if event.kind == .Paste && g_row == .Key_Type {
				remote_paste()
				stale = true
			}
			if event.kind == .Paste && g_row == .Typing {
				ui.field_paste(&g_typed, ipc.clip_pasted())
				stale = true
			}
			if event.kind == .Button {
				view_draw()
			}
		}
		now := ipc.now_us()
		stale |= net_look(now)
		stale |= file_look()
		stale |= picture_look(now)
		if now >= due { // for the clock, and what the machine does
			due = (now / SECOND + 1) * SECOND
			ipc.telemetry_request()
			stale = true
		}
		if stale || idle { // waking for nothing may mean a new size
			view_draw()
		}
		app.wait(min(due, picture_due()))
	}
}

section :: proc "contextless" () -> Section {
	return Section(g_sections.picked)
}

rows_of :: proc "contextless" (s: Section) -> []Row {
	@(static, rodata) appearance := [?]Row{.Theme, .Font, .Wallpaper}
	@(static, rodata) desktop := [?]Row{.Place, .Floating}
	@(static, rodata) times := [?]Row{.City, .Offset, .Hours, .Seconds}
	@(static, rodata) audio := [?]Row{.Volume, .Mute, .Chime}
	@(static, rodata) input := [?]Row{.Repeat_First, .Repeat_Next, .Mouse, .Typing}
	@(static, rodata) files := [?]Row{.Opens}
	@(static, rodata) capture := [?]Row{.Rate, .Height, .Quality, .Replay, .Pointer, .Gain, .Countdown}
	@(static, rodata) browse := [?]Row{.Shelf}
	@(static, rodata) guide := [?]Row{.Raven, .Tour}
	@(static, rodata) network := [?]Row{.Remote, .Key_Show, .Key_Type}
	@(static, rodata) about := [?]Row{.Restart, .Power_Off}
	switch s {
	case .Appearance: return appearance[:]
	case .Desktop:    return desktop[:]
	case .Time:       return times[:]
	case .Audio:      return audio[:] if app.g_sound != nil else nil
	case .Input:      return input[:]
	case .Files:      return files[:] if g_settings.opens.count > 0 else nil
	case .Capture:    return capture[:]
	case .Browse:     return browse[:]
	case .Guide:      return guide[:]
	case .Network:    return network[:]
	case .About:      return about[:]
	}
	return nil
}

key_take :: proc "contextless" (key: keys.Key) {
	g_message = ""
	if g_asks != .None {
		answer_take(ui.dialog_key(key))
		return
	}
	if g_row == .Typing && key != keys.ESCAPE && key != keys.TAB && key != keys.UP && key != keys.DOWN {
		ui.field_key(&g_typed, key)
		return
	}
	if g_row == .Key_Type && remote_key(key) {
		return
	}
	switch key {
	case keys.PAGE_DOWN, keys.PAGE_UP, keys.CONTROL | 'd', keys.CONTROL | 'u':
		#partial switch section() {
		case .About: ui.list_key(&g_facts_seen, key)
		case .Appearance:
			ui.list_key(&g_pictures, key)
			picture_choose(g_pictures.picked)
		case .Time:
			ui.list_key(&g_cities, key)
			city_choose(g_cities.picked)
		}
	case keys.TAB: // which is the same key with Shift
		back := app.shift_held()
		g_sections.picked = (g_sections.picked + (len(Section) - 1 if back else 1)) % len(Section)
		g_row = .None
	case keys.ESCAPE:
		if g_row == .None {
			ipc.exit()
		}
		g_row = .None
	case 'q': ipc.exit()
	case 'j', keys.DOWN: row_move(1)
	case 'k', keys.UP:   row_move(-1)
	case 'h', keys.LEFT: row_change(g_row, -1)
	case 'l', keys.RIGHT:
		if g_row != .None {
			row_change(g_row, 1)
		} else {
			row_enter()
		}
	case keys.ENTER, ' ':
		if g_row != .None {
			row_press(g_row)
		} else {
			row_enter()
		}
	}
}

row_enter :: proc "contextless" () {
	if rows := rows_of(section()); len(rows) > 0 {
		g_row = rows[0]
	}
}

row_move :: proc "contextless" (by: int) {
	if g_row == .None {
		ui.list_move(&g_sections, by)
		return
	}
	if g_row == .Opens { // a list of its own
		ui.list_move(&g_opens, by)
		return
	}
	rows := rows_of(section())
	for row, i in rows {
		if row == g_row {
			g_row = rows[clamp(i + by, 0, len(rows) - 1)]
			return
		}
	}
}

// Whose clock it is from now on. 0: the offset stays as it is.
city_choose :: proc "contextless" (index: int) {
	offset := offset_now()
	g_settings.city = clamp(index, 0, len(time.CITIES))
	if g_settings.city == 0 {
		g_settings.utc_offset_min = offset
	}
	file_save()
}

offset_now :: proc "contextless" () -> int {
	return settings.offset_at(&g_settings, ipc.now_unix())
}

// One step up or down.
row_change :: proc "contextless" (row: Row, by: int) {
	s := &g_settings
	#partial switch row {
	case .Theme:        s.theme = type_of(s.theme)((int(s.theme) + by + len(theme_names)) % len(theme_names))
	case .Font:         s.font_percent = step(s.font_percent, by * FONT_STEP, settings.FONT_PERCENT)
	case .Wallpaper:    picture_choose(g_pictures.picked + by)
	case .Repeat_First: s.repeat_first_ms = step(s.repeat_first_ms, by * REPEAT_FIRST_STEP, settings.REPEAT_FIRST)
	case .Repeat_Next:  s.repeat_next_ms = step(s.repeat_next_ms, by * REPEAT_NEXT_STEP, settings.REPEAT_NEXT)
	case .Mouse:        s.mouse_percent = step(s.mouse_percent, by * MOUSE_STEP, settings.MOUSE_PERCENT)
	case .City:         city_choose(g_cities.picked + by)
	case .Offset:
		s.utc_offset_min = step(offset_now(), by * OFFSET_STEP, settings.UTC_OFFSET)
		s.city = 0
	case .Hours:        s.hour_24 = !s.hour_24
	case .Seconds:      s.seconds = !s.seconds
	case .Place:        s.bar_bottom = !s.bar_bottom
	case .Floating:     s.small_float = !s.small_float
	case .Rate:         s.capture.fps = step(s.capture.fps, by * RATE_STEP, settings.FPS)
	case .Height:       s.capture.rows_most = step(s.capture.rows_most, by * HEIGHT_STEP, settings.ROWS_MOST)
	case .Quality:      s.capture.quality = step(s.capture.quality, by * QUALITY_STEP, settings.QUALITY)
	case .Replay:       s.capture.replay_s = step(s.capture.replay_s, by * REPLAY_STEP, settings.REPLAY_S)
	case .Pointer:      s.capture.pointer = !s.capture.pointer
	case .Gain:         s.capture.gain_db = step(s.capture.gain_db, by * GAIN_STEP, settings.GAIN_DB)
	case .Countdown:    s.capture.countdown = !s.capture.countdown
	case .Shelf:        s.bookmarks_bar = !s.bookmarks_bar
	case .Raven:        s.guide.visible = !s.guide.visible
	case .Tour:         s.guide.tour_done = !s.guide.tour_done
	case .Volume:       volume_wish(g_volume + by * VOLUME_STEP)
	case .Mute:         mute_toggle()
	case .Remote:       remote_toggle()
	}
	file_save()
}

FONT_STEP         :: 25 // all of these: our choice
REPEAT_FIRST_STEP :: 50
REPEAT_NEXT_STEP  :: 5
MOUSE_STEP        :: 10
VOLUME_STEP       :: 5
RATE_STEP         :: 1
HEIGHT_STEP       :: 60
QUALITY_STEP      :: 5
REPLAY_STEP       :: 5
GAIN_STEP         :: 1
OFFSET_STEP       :: 15 // minutes: no zone is on anything finer

// To the next multiple of the step that way, if it is in the range.
step :: proc "contextless" (value, by: int, range: [2]int) -> int {
	size := abs(by)
	from := value - range[0]
	at := (from / size + 1) * size if by > 0 else (from + size - 1) / size * size - size
	return clamp(range[0] + at, range[0], range[1])
}

row_press :: proc "contextless" (row: Row) {
	#partial switch row {
	case .Theme, .Place, .Floating, .Hours, .Seconds, .Mute, .Pointer, .Countdown, .Shelf, .Raven, .Tour, .Remote: row_change(row, 1)
	case .Opens:               open_forget(g_opens.picked)
	case .Key_Show:            g_remote.reads = !g_remote.reads
	case .Chime:               chime_play()
	case .Restart, .Power_Off: g_asks = row
	}
}

answer_take :: proc "contextless" (answer: ui.Answer) {
	asked := g_asks
	switch answer {
	case .None: return
	case .No:
	case .Yes:
		if asked == .Key_New {
			remote_make()
		} else {
			ipc.g_start.request.id = 0 if asked == .Restart else 1
			if ipc.request(.Leave) != .None {
				g_message = "The machine refuses that"
			}
		}
	}
	g_asks = .None
}
