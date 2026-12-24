package settings

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:settings"
import "lib:theme"
import "lib:time"
import "lib:ui"

SIDE_COLUMNS  :: 16 // our choice, as are all of these
NAME_COLUMNS  :: 18
VALUE_COLUMNS :: 12
ROW_COLUMNS   :: 46 // with less, what changes a setting is below its name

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

	side := ui.panel(c, draw.split_left(&area, min(ui.columns(c, SIDE_COLUMNS), area.w / 3)))
	draw.split_left(&area, theme.GAP_OUT)
	rows, click := ui.list(c, side, &g_sections)
	if click != .None {
		g_row = .None
	}
	for r, i in ui.list_row(&rows) {
		ui.label(c, r, section_names[Section(i)], theme.FG_HI if i == g_sections.picked else theme.FG)
	}

	area = ui.panel(c, area, border = theme.ACCENT if g_row != .None else theme.BORDER)
	area = draw.inset(area, theme.PADDING)
	switch section() {
	case .Appearance: appearance_draw(c, &area)
	case .Audio:      audio_draw(c, &area)
	case .Input:      input_draw(c, &area)
	case .Clock:      clock_draw(c, &area)
	case .Display:    display_draw(c, &area)
	case .System:     system_draw(c, &area)
	}
	if g_asks != .None {
		restart := g_asks == .Restart
		answer_take(ui.dialog(c, "Restart the machine?" if restart else "Power the machine off?", "What is not saved in other windows is lost", "Restart (y)" if restart else "Power off (y)"))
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
	r = row_draw(c, area, .Place, "Bar")
	for name, i in ([2]string{"Top", "Bottom"}) {
		if button_draw(c, &r, name, (i == 1) == g_settings.bar_bottom) {
			g_settings.bar_bottom = i == 1
			file_save()
		}
	}
	r = row_draw(c, area, .Floating, "Small apps float")
	if on, chosen := switch_draw(c, &r, g_settings.small_float); chosen {
		g_settings.small_float = on
		file_save()
	}
	row_draw(c, area, .Wallpaper, "Wallpaper", alone = true)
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
	if value, slide := ui.slider(c, r, u64(g_volume), 100); slide != .None && int(value) != g_volume {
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
}

clock_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	s := &g_settings
	offset, now: ui.Phrase
	ui.phrase_add(&offset, "UTC", "-" if s.utc_offset_min < 0 else "+")
	ui.phrase_number(&offset, u64(abs(s.utc_offset_min) / 60), 2)
	ui.phrase_add(&offset, ":")
	ui.phrase_number(&offset, u64(abs(s.utc_offset_min) % 60), 2)
	slider_draw(c, area, .Offset, "Zone", &s.utc_offset_min, settings.UTC_OFFSET, OFFSET_STEP, &offset)
	r := row_draw(c, area, .Hours, "24 hours")
	if on, chosen := switch_draw(c, &r, s.hour_24); chosen {
		s.hour_24 = on
		file_save()
	}
	r = row_draw(c, area, .Seconds, "Seconds in the bar")
	if on, chosen := switch_draw(c, &r, s.seconds); chosen {
		s.seconds = on
		file_save()
	}
	title_draw(c, area, "Now")
	time_add(&now, s.utc_offset_min, s.hour_24)
	fact_draw(c, area, "Here", ui.phrase_text(&now))
	now = {}
	time_add(&now, 0, true)
	fact_draw(c, area, "UTC", ui.phrase_text(&now))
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

display_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	screen := ipc.g_start.screen
	d := ipc.desktop_read(g_desktop)
	size: ui.Phrase
	ui.phrase_number(&size, u64(d.width if d.width > 0 else screen.width))
	ui.phrase_add(&size, " x ")
	ui.phrase_number(&size, u64(d.height if d.height > 0 else screen.height))
	fact_draw(c, area, "Size", ui.phrase_text(&size))
	fact_draw(c, area, "Driver", "the framebuffer of the firmware" if screen.direct else "virtio_gpu")
	title_draw(c, area, "Pictures")
	count_draw(c, area, "Shown", d.frames, "")
	count_draw(c, area, "Pixels", d.pixels_flushed / 1_000_000, " million")
	count_draw(c, area, "Last one took", u64(d.compose_last_us), " us")
	count_draw(c, area, "Longest", u64(d.compose_max_us), " us")
	count_draw(c, area, "Card needed", u64(d.flush_wait_last_us), " us")
}

system_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	buttons := draw.split_bottom(area, (4 if is_narrow(c, area.w) else 2) * row_height(c))
	for row in rows_of(.System) {
		r := row_draw(c, &buttons, row, "Restart" if row == .Restart else "Power off")
		if button_draw(c, &r, "Restart.." if row == .Restart else "Power off..") {
			g_asks = row
		}
	}
	if t := g_telemetry; t != nil {
		memory, cores: ui.Phrase
		ui.phrase_number(&cores, u64(t.cores))
		fact_draw(c, area, "Cores", ui.phrase_text(&cores))
		ui.phrase_number(&memory, (t.pages_all - min(t.pages_free, t.pages_all)) / 256)
		ui.phrase_add(&memory, " of ")
		ui.phrase_number(&memory, t.pages_all / 256)
		ui.phrase_add(&memory, " MiB used")
		fact_draw(c, area, "Memory", ui.phrase_text(&memory))
		title_draw(c, area, "Volumes")
		for &p, i in t.partitions {
			if p.block_size == 0 {
				continue
			}
			name, about: ui.Phrase
			ui.phrase_number(&name, u64(i))
			ui.phrase_add(&name, ":/")
			ui.phrase_number(&about, p.blocks * u64(p.block_size) >> 20)
			ui.phrase_add(&about, " MiB", "" if p.writable else ", only to read")
			fact_draw(c, area, ui.phrase_text(&name), ui.phrase_text(&about))
		}
	}
	title_draw(c, area, "Network")
	if app.g_net == nil {
		fact_draw(c, area, "", "There is no network card")
	}
	at := 0
	for title, text in net_line(&at) {
		if title != "clock" {
			fact_draw(c, area, title, text)
		}
	}
}

// -- Parts --

row_height :: proc "contextless" (c: ^ui.Context) -> int {
	return ui.line_height(c) + theme.GAP_OUT
}

is_narrow :: proc "contextless" (c: ^ui.Context, width: int) -> bool {
	return width < ui.columns(c, ROW_COLUMNS)
}

// The place for what changes a setting, right of its name or below it. `alone`: there is nothing.
row_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, row: Row, name: string, alone := false) -> draw.Rect {
	below := is_narrow(c, area.w) && !alone
	r := draw.split_top(area, row_height(c) * (2 if below else 1))
	if row == g_row {
		draw.rounded_rect(c.surface, {r.x - theme.GAP_IN, r.y, r.w + 2 * theme.GAP_IN, r.h}, theme.GAP_IN, theme.HOVER)
	}
	r = {r.x, r.y + theme.GAP_IN, r.w, r.h - 2 * theme.GAP_IN}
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
	ui.label(c, draw.split_right(&r, ui.columns(c, VALUE_COLUMNS)), ui.phrase_text(text), theme.FG_HI, .Right)
	at, slide := ui.slider(c, r, u64(value^ - range[0]), u64(range[1] - range[0]))
	if slide != .None {
		value^ = clamp(range[0] + (int(at) + by / 2) / by * by, range[0], range[1])
	}
	if slide == .Done {
		file_save()
	}
}

button_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, text: string, on := false) -> bool {
	r := draw.split_left(area, ui.columns(c, len(text) + 2))
	draw.split_left(area, theme.GAP_OUT)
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

count_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, name: string, value: u64, unit: string) {
	text: ui.Phrase
	ui.phrase_number(&text, value)
	ui.phrase_add(&text, unit)
	fact_draw(c, area, name, ui.phrase_text(&text))
}

time_add :: proc "contextless" (p: ^ui.Phrase, offset_min: int, hour_24: bool) {
	d := time.date_with_offset(ipc.now_unix(), offset_min)
	hour := d[3]
	d[3] = hour if hour_24 else (hour + 11) % 12 + 1
	@(static, rodata) before := [6]string{"", "-", "-", " ", ":", ":"}
	for part, i in d {
		ui.phrase_add(p, before[i])
		ui.phrase_number(p, u64(part), 4 if i == 0 else 2)
	}
	if !hour_24 {
		ui.phrase_add(p, " AM" if hour < 12 else " PM")
	}
}

hex_add :: proc "contextless" (p: ^ui.Phrase, value: u16) {
	digits := "0123456789ABCDEF"
	for shift := 12; shift >= 0; shift -= 4 {
		at := int(value >> uint(shift) & 15)
		ui.phrase_add(p, digits[at:at + 1])
	}
}
