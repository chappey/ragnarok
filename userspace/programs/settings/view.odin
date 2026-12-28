package settings

import "lib:draw"
import "lib:ipc"
import "lib:system/settings"
import "lib:time"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

SIDE_COLUMNS  :: 17 // our choice, as are all of these
NAME_COLUMNS  :: 20
VALUE_COLUMNS :: 14
ROW_COLUMNS   :: 46 // with less, what changes a setting is below its name
AREA_COLUMNS  :: 44 // with less, the sections are one line above it

g_rows_above: int // rows of the section that are out of sight, so that the one the keys change is in sight

@(rodata)
theme_names := [theme.Name]string{.Dark = "Dark", .Light = "Light", .Contrast = "High contrast"}

view_draw :: proc "contextless" () {
	volume_look()
	c := &g_ui
	if !app.frame_begin(c) {
		return
	}
	if g_asks != .None {
		ui.dialog_begin(c)
	}
	area := draw.inset(c.surface.clip, theme.PADDING)
	bar := ui.status_bar(c, &area)
	if g_message != "" {
		ui.label(c, bar, g_message, theme.ERR)
	} else {
		ui.label(c, bar, "Tab section  Enter change it  j k row  h l value  Escape back" if g_row == .None else "j k row  h l value  Enter press  Escape back", theme.MUTED_HI)
	}

	if area.w < ui.columns(c, AREA_COLUMNS) {
		top := draw.split_top(&area, ui.line_height(c))
		draw.split_top(&area, theme.GAP_IN)
		for sign, i in ([2]string{"<", ">"}) {
			r := draw.split_right(&top, ui.columns(c, 3)) if i == 1 else draw.split_left(&top, ui.columns(c, 3))
			if ui.button(c, r, sign) {
				g_sections.picked = (g_sections.picked + len(Section) + 2 * i - 1) % len(Section)
				g_row = .None
			}
		}
		ui.label(c, top, section_names[section()], theme.FG_HI, .Center)
	} else {
		side := ui.panel(c, draw.split_left(&area, ui.columns(c, SIDE_COLUMNS)))
		draw.split_left(&area, theme.GAP_OUT)
		rows, click := ui.list(c, side, &g_sections)
		if click != .None {
			g_row = .None
		}
		for r, i in ui.list_row(&rows) {
			ui.label(c, r, section_names[Section(i)], theme.FG_HI if i == g_sections.picked else theme.FG)
		}
	}

	area = ui.panel(c, area, border = theme.ACCENT if g_row != .None else theme.BORDER)
	if area.h > 8 * row_height(c) {
		area = draw.inset(area, theme.PADDING)
	}
	g_desk_shown = false
	rows_follow(c, area)
	switch section() {
	case .Appearance: appearance_draw(c, &area)
	case .Desktop:    desktop_draw(c, &area)
	case .Time:       time_section_draw(c, &area)
	case .Audio:      audio_draw(c, &area)
	case .Input:      input_draw(c, &area)
	case .Files:      files_draw(c, &area)
	case .Capture:    capture_rows_draw(c, &area)
	case .Browse:     browse_draw(c, &area)
	case .Guide:      guide_draw(c, &area)
	case .Network:    network_draw(c, &area)
	case .About:      about_draw(c, &area)
	}
	if g_asks != .None {
		restart := g_asks == .Restart
		if g_asks == .Key_New {
			answer_take(ui.dialog(c, "Make a new key?", "Computers with the one of now have to be told", "New key (y)"))
		} else {
			answer_take(ui.dialog(c, "Restart the machine?" if restart else "Power the machine off?", "All windows are closed first", "Restart (y)" if restart else "Power off (y)"))
		}
	}
	app.frame_end(c)
}

appearance_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	r := row_draw(c, area, .Theme, "Theme")
	if name, chosen := choice_draw(c, &r, theme_names, g_settings.theme); chosen {
		g_settings.theme = name
		file_save()
	}
	text: ui.Phrase
	ui.phrase_number(&text, u64(g_settings.font_percent))
	ui.phrase_add(&text, "%")
	slider_draw(c, area, .Font, "Size of text", &g_settings.font_percent, settings.FONT_PERCENT, FONT_STEP, &text)
	row_draw(c, area, .Wallpaper, "Wallpaper", alone = true)
	desk: draw.Rect
	if low := 4 * ui.line_height(c) + theme.GAP_OUT; area.h >= low + DESK_LEAST.y && area.w >= DESK_LEAST.x {
		screen := screen_size()
		height := min(area.h - low, area.w * screen.y / screen.x, area.h * 2 / 3)
		desk = draw.split_bottom(area, max(height, DESK_LEAST.y))
		draw.split_bottom(area, theme.GAP_OUT)
	}
	rows, click := ui.list(c, area^, &g_pictures)
	for place, i in ui.list_row(&rows) {
		p := &g_picture[i]
		row := place
		if i > 0 {
			ui.label(c, draw.split_right(&row, ui.columns(c, 16)), string(p.path[:p.name]), theme.MUTED_HI, .Right)
		}
		ui.label(c, row, picture_path(i)[p.name:] if i > 0 else "That of the system", theme.FG_HI if i == g_pictures.picked else theme.FG)
	}
	if click != .None {
		picture_choose(g_pictures.picked)
	}
	desk_draw(c, desk)
}

audio_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	if app.g_sound == nil {
		ui.label(c, ui.line_take(c, area), "There is no sound card", theme.MUTED_HI)
		return
	}
	r := row_draw(c, area, .Volume, "Volume of all")
	text: ui.Phrase
	ui.phrase_number(&text, u64(g_volume))
	ui.phrase_add(&text, "%")
	ui.label(c, draw.split_right(&r, ui.columns(c, VALUE_COLUMNS)), ui.phrase_text(&text) if g_volume > 0 else "muted", theme.FG_HI, .Right)
	if r.h < 3 * theme.GAP_IN {
		// as in slider_draw
	} else if value, slide := ui.slider(c, r, u64(g_volume), 100); slide != .None && int(value) != g_volume {
		volume_wish(int(value))
	}
	r = row_draw(c, area, .Mute, "Mute")
	if on, chosen := switch_draw(c, &r, g_volume == 0); chosen && on != (g_volume == 0) {
		mute_toggle()
	}
	r = row_draw(c, area, .Chime, "Test")
	if button_draw(c, &r, "Play a tone") {
		chime_play()
	}
	title_draw(c, area, "Output")
	fact_draw(c, area, "Format", "48000 Hz, 16 bit, stereo")
	if t := g_telemetry; t != nil {
		for d in t.devices {
			if d.class == 0x04 && d.subclass == 0x03 { // PCI Code and ID Assignment 1.18, 1.5
				id: ui.Phrase
				hex_add(&id, d.vendor)
				ui.phrase_add(&id, ":")
				hex_add(&id, d.device)
				ui.phrase_add(&id, ", High Definition Audio")
				fact_draw(c, area, "Controller", ui.phrase_text(&id))
			}
		}
	}
}

input_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	s := &g_settings
	first, next, mouse: ui.Phrase
	ui.phrase_number(&first, u64(s.repeat_first_ms))
	ui.phrase_add(&first, " ms")
	slider_draw(c, area, .Repeat_First, "Repeat after", &s.repeat_first_ms, settings.REPEAT_FIRST, REPEAT_FIRST_STEP, &first)
	ui.phrase_number(&next, u64(s.repeat_next_ms))
	ui.phrase_add(&next, " ms")
	slider_draw(c, area, .Repeat_Next, "Then every", &s.repeat_next_ms, settings.REPEAT_NEXT, REPEAT_NEXT_STEP, &next)
	ui.phrase_number(&mouse, u64(s.mouse_percent))
	ui.phrase_add(&mouse, "%")
	slider_draw(c, area, .Mouse, "Mouse speed", &s.mouse_percent, settings.MOUSE_PERCENT, MOUSE_STEP, &mouse)
	r := row_draw(c, area, .Typing, "Try it here")
	draw.rounded_rect(c.surface, r, theme.RADIUS, theme.SURFACE)
	if ui.clicked(c, r) {
		g_row = .Typing
	}
	r = {r.x + theme.PADDING, r.y, max(r.w - 2 * theme.PADDING, 0), r.h}
	if g_row == .Typing {
		ui.text_input(c, r, "", &g_typed)
	} else {
		ui.label(c, r, ui.field_text(&g_typed) if g_typed.count > 0 else "Click here and hold a key", theme.MUTED_HI, .Tail)
	}
	repeat_draw(c, area)
	mouse_draw(c, area)
}

desktop_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	s := &g_settings
	r := row_draw(c, area, .Place, "Bar")
	for name, i in ([2]string{"Top", "Bottom"}) {
		if button_draw(c, &r, name, (i == 1) == s.bar_bottom) {
			s.bar_bottom = i == 1
			file_save()
		}
	}
	flag_draw(c, area, .Floating, "Small apps float", &s.small_float)
	desk_draw(c, area^)
}

time_section_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	s := &g_settings
	row_draw(c, area, .City, "City", alone = true)
	low := (6 if is_narrow(c, area.w) else 3) * row_height(c) + 4 * ui.line_height(c) + theme.GAP_OUT // for what is below the list
	r := draw.split_top(area, max(area.h - low, min(3 * ui.line_height(c), area.h)))
	draw.split_top(area, theme.GAP_OUT)
	rows, click := ui.list(c, r, &g_cities)
	now := ipc.now_unix()
	zone: [time.TEXT_BYTES]u8
	for place, i in ui.list_row(&rows) {
		row := place
		color := theme.FG_HI if i == g_cities.picked else theme.FG
		if i == 0 {
			ui.label(c, row, "None: always the same offset", color)
			continue
		}
		city := time.CITIES[i - 1]
		ui.label(c, draw.split_right(&row, ui.columns(c, 8)), time.offset_text(zone[:], time.city_offset(city, now)), theme.MUTED_HI, .Right)
		ui.label(c, row, city.name, color)
	}
	if click != .None {
		city_choose(g_cities.picked)
	}
	before := offset_now()
	offset, about := before, ui.Phrase{}
	ui.phrase_add(&about, "UTC", time.offset_text(zone[:], offset))
	slider_draw(c, area, .Offset, "Offset", &offset, settings.UTC_OFFSET, OFFSET_STEP, &about)
	if offset != before { // whoever pulls it wants no city
		s.utc_offset_min, s.city = offset, 0
		if !c.down {
			file_save()
		}
	}
	flag_draw(c, area, .Hours, "24 hours", &s.hour_24)
	flag_draw(c, area, .Seconds, "Seconds in the bar", &s.seconds)
	here, utc: ui.Phrase
	time_add(&here, offset_now(), s.hour_24)
	fact_draw(c, area, "Here", ui.phrase_text(&here))
	time_add(&utc, 0, true)
	fact_draw(c, area, "UTC", ui.phrase_text(&utc))
	at, shown := 0, false
	for title, text in net_line(&at) { // what follows without a title belongs to the clock as well
		shown = title == "clock" || (shown && title == "")
		if shown {
			fact_draw(c, area, "Set" if title != "" else "", text)
		}
	}
	if g_net.count == 0 {
		fact_draw(c, area, "Set", "by the clock of the machine" if app.g_net == nil else "..")
	}
}

capture_rows_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	o := &g_settings.capture
	number_draw(c, area, .Rate, "Pictures", &o.fps, settings.FPS, RATE_STEP, " a second")
	number_draw(c, area, .Height, "Height", &o.rows_most, settings.ROWS_MOST, HEIGHT_STEP, " at most")
	number_draw(c, area, .Quality, "Quality", &o.quality, settings.QUALITY, QUALITY_STEP, "")
	number_draw(c, area, .Replay, "Replay keeps", &o.replay_s, settings.REPLAY_S, REPLAY_STEP, " s")
	flag_draw(c, area, .Pointer, "Show the pointer", &o.pointer)
	gain: ui.Phrase
	ui.phrase_add(&gain, "+" if o.gain_db > 0 else "-" if o.gain_db < 0 else "")
	ui.phrase_number(&gain, u64(abs(o.gain_db)))
	ui.phrase_add(&gain, " dB")
	slider_draw(c, area, .Gain, "Gain of the sound", &o.gain_db, settings.GAIN_DB, GAIN_STEP, &gain)
	flag_draw(c, area, .Countdown, "Countdown", &o.countdown)
	note_draw(c, area, "record takes these when it is opened next")
	capture_draw(c, area)
}

files_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	opens := &g_settings.opens
	g_opens.count = opens.count
	if opens.count == 0 {
		note_draw(c, area, "Every file opens with its usual app")
		note_draw(c, area, "o in files chooses another one")
		return
	}
	row_draw(c, area, .Opens, "Opens with", alone = true)
	foot := draw.split_bottom(area, row_height(c))
	draw.split_bottom(area, theme.GAP_OUT)
	rows, click := ui.list(c, area^, &g_opens)
	for place, i in ui.list_row(&rows) {
		row, o := place, &opens.items[i]
		ending: ui.Phrase
		ui.phrase_add(&ending, ".", settings.open_text(o.ending[:]))
		ui.label(c, draw.split_left(&row, ui.columns(c, 14)), ui.phrase_text(&ending), theme.FG_HI if i == g_opens.picked else theme.FG)
		ui.label(c, row, settings.open_text(o.app[:]), theme.ACCENT)
	}
	if click != .None {
		g_row = .Opens
	}
	if button_draw(c, &foot, "Forget it (Enter)") {
		open_forget(g_opens.picked)
	}
}

browse_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	flag_draw(c, area, .Shelf, "Bookmarks bar", &g_settings.bookmarks_bar)
	note_draw(c, area, "browse takes it when it is opened next")
	draw.split_top(area, theme.GAP_OUT)
	page_draw(c, area^)
}

guide_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	flag_draw(c, area, .Raven, "Comes at the start", &g_settings.guide.visible)
	offers := !g_settings.guide.tour_done
	flag_draw(c, area, .Tour, "Offers its tour", &offers)
	if offers == g_settings.guide.tour_done {
		g_settings.guide.tour_done = !offers
		file_save()
	}
	note_draw(c, area, "Super+Shift+/ calls the guide or sends it away")
	draw.split_top(area, theme.GAP_OUT)
	desk_draw(c, area^)
}
// -- Parts --

row_height :: proc "contextless" (c: ^ui.Context) -> int {
	return ui.line_height(c) + theme.GAP_OUT
}

is_narrow :: proc "contextless" (c: ^ui.Context, width: int) -> bool {
	return width < ui.columns(c, ROW_COLUMNS)
}

// Goes to the next row by the wheel, and finds how many have to be left out above, where not all have room.
rows_follow :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	g_rows_above = 0
	rows := rows_of(section())
	room := area.h / (row_height(c) * (2 if is_narrow(c, area.w) else 1))
	if len(rows) <= room || section() == .About {
		return
	}
	if c.wheel != 0 && draw.contains(area, c.pointer) && !(section() == .Appearance && g_row == .Wallpaper) {
		if g_row == .None {
			row_enter()
		}
		row_move(-clamp(c.wheel, -1, 1))
	}
	for row, i in rows {
		if row == g_row {
			g_rows_above = max(i + 1 - max(room, 1), 0)
		}
	}
}

// The place for what changes a setting, right of its name or below it. `alone`: there is nothing.
row_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, row: Row, name: string, alone := false) -> draw.Rect {
	for other, i in rows_of(section()) {
		if other == row && i < g_rows_above {
			return {}
		}
	}
	below := is_narrow(c, area.w) && !alone
	r := draw.split_top(area, row_height(c) * (2 if below else 1))
	if row == g_row {
		draw.rounded_rect(c.surface, {r.x - theme.GAP_IN, r.y, r.w + 2 * theme.GAP_IN, r.h}, theme.GAP_IN, theme.HOVER)
	}
	r = {r.x, r.y + theme.GAP_IN, r.w, max(r.h - 2 * theme.GAP_IN, 0)}
	color := theme.FG_HI if row == g_row else theme.FG
	if below {
		ui.label(c, draw.split_top(&r, r.h / 2), name, color)
		return r
	}
	ui.label(c, draw.split_left(&r, min(ui.columns(c, NAME_COLUMNS), r.w)), name, color)
	return r
}

// It shows the value that it would have, and saves it once the button is let go.
slider_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, row: Row, name: string, value: ^int, range: [2]int, by: int, text: ^ui.Phrase) {
	r := row_draw(c, area, row, name)
	if r.h < 3 * theme.GAP_IN { // no room for its knob, as in a very low window
		return
	}
	ui.label(c, draw.split_right(&r, ui.columns(c, VALUE_COLUMNS)), ui.phrase_text(text), theme.FG_HI, .Right)
	at, slide := ui.slider(c, r, u64(value^ - range[0]), u64(range[1] - range[0]))
	if slide != .None {
		value^ = clamp(range[0] + (int(at) + by / 2) / by * by, range[0], range[1])
	}
	if slide == .Done {
		file_save()
	}
}

// A number with its unit
number_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, row: Row, name: string, value: ^int, range: [2]int, by: int, unit: string) {
	text: ui.Phrase
	ui.phrase_number(&text, u64(value^))
	ui.phrase_add(&text, unit)
	slider_draw(c, area, row, name, value, range, by, &text)
}

// On or off, which is saved at once
flag_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, row: Row, name: string, value: ^bool) {
	r := row_draw(c, area, row, name)
	if on, chosen := switch_draw(c, &r, value^); chosen {
		value^ = on
		file_save()
	}
}

note_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, text: string) {
	if area.h >= ui.line_height(c) {
		ui.label(c, ui.line_take(c, area), text, theme.MUTED_HI)
	}
}

button_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, text: string, on := false) -> bool {
	r := draw.split_left(area, ui.columns(c, len(text) + 2))
	draw.split_left(area, theme.GAP_OUT)
	if draw.is_empty(r) {
		return false
	}
	draw.rounded_rect(c.surface, r, theme.RADIUS, theme.SURFACE)
	return ui.button(c, r, text, on)
}

choice_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, names: [$E]string, now: E) -> (choice: E, chosen: bool) {
	for name, i in names {
		if button_draw(c, area, name, i == now) {
			choice, chosen = i, true
		}
	}
	return
}

switch_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, now: bool) -> (on, chosen: bool) {
	for name, i in ([2]string{"Off", "On"}) {
		if button_draw(c, area, name, (i == 1) == now) {
			on, chosen = i == 1, true
		}
	}
	return
}

title_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, text: string) {
	draw.split_top(area, theme.GAP_OUT)
	ui.label(c, ui.line_take(c, area), text, theme.ACCENT)
}

fact_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, name, text: string) {
	r := ui.line_take(c, area)
	if is_narrow(c, r.w) {
		ui.label(c, r, name, theme.MUTED_HI)
		if name != "" && ui.text_columns(name) + 2 + ui.text_columns(text) > r.w / c.text.width { // no room beside it
			r = ui.line_take(c, area)
		}
		ui.label(c, r, text, align = .Right)
		return
	}
	ui.label(c, draw.split_left(&r, min(ui.columns(c, NAME_COLUMNS), r.w)), name, theme.MUTED_HI)
	ui.label(c, r, text)
}

clock_add :: proc "contextless" (p: ^ui.Phrase) { // as the bar has it
	s := &g_settings
	text: [time.TEXT_BYTES]u8
	ui.phrase_add(p, time.clock_text(text[:], time.date_with_offset(ipc.now_unix(), offset_now()), s.hour_24, s.seconds))
}

time_add :: proc "contextless" (p: ^ui.Phrase, offset_min: int, hour_24: bool) {
	text: [time.TEXT_BYTES]u8
	ui.phrase_add(p, time.moment_text(text[:], time.date_with_offset(ipc.now_unix(), offset_min), hour_24, seconds = true))
}

hex_add :: proc "contextless" (p: ^ui.Phrase, value: u16) {
	digits := "0123456789ABCDEF"
	for shift := 12; shift >= 0; shift -= 4 {
		at := int(value >> uint(shift) & 15)
		ui.phrase_add(p, digits[at:at + 1])
	}
}
