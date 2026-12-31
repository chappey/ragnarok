package wm

import "base:intrinsics"
import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:strings"
import "lib:sys"
import "lib:system/settings"
import "lib:time"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

/*
The lock: a dark screen with the time, over everything and also in pictures of the screen. Until it opens no key and no
button goes anywhere else. It opens at a key, or with the passphrase that `settings.ini` has under [lock]. That is for
somebody who comes by: the file is plain text on a disk that is plain text. [doc:services/05-wm#5] (5.27),
[doc:security#5] (5.2)

It has to come up without any memory left. So the card is drawn into the pixels of the menus, which are there from the
start and which no menu needs meanwhile, and without memory for the time that is left out.
*/

// Our choices
LOCK_MOST     :: len(settings.Lock{}.passphrase) // characters that count
LOCK_AGAIN_US :: u64(1_000_000) // after a wrong one, until the next can be tried
LOCK_FONT_US  :: u64(1_000_000) // init has that long to give us the font
LOCK_COLUMNS  :: 40

g_lock: struct {
	on:         bool,
	typed:      [LOCK_MOST]u8,
	count:      int,
	wrong:      bool,
	next_us:    u64, // nothing is tried before
	begun_us:   u64,
	minute:     i64, // that the face shows; 0: it has to be drawn
	face, card: Rect, // the time and the date, and below them what opens it
	cover:      ipc.Buffer, // how much of each pixel of the face, up to 255
	ui:         ui.Context,
}

@(private = "file")
g_sans: struct {
	font:                 font.Font,
	wanted, asked, there: bool,
}

// The run before us may have ended while the screen was locked. Then it is, before anything is drawn.
lock_return :: proc "contextless" () {
	if ipc.g_start.lock != .Open {
		g_lock.on, g_lock.begun_us = true, ipc.now_us()
		font_want()
	}
}

// Leaves word for the run after us.
lock_tell :: proc "contextless" () {
	value := ipc.Lock.Open
	if g_lock.on {
		value = .Passphrase if g_settings.lock.count > 0 else .Without_Key
	}
	intrinsics.volatile_store(&ipc.g_start.lock, value)
}

// Whether we know what opens it. After a failure the settings have to be read again first.
@(private = "file")
lock_knows :: proc "contextless" () -> bool {
	return g_settings_there || ipc.g_start.lock == .Without_Key
}

// Whether only a passphrase opens it, or that cannot be ruled out.
lock_needs_key :: proc "contextless" () -> bool {
	return g_lock.on && ipc.g_start.lock != .Without_Key
}

lock_begin :: proc "contextless" () {
	l := &g_lock
	if l.on {
		return
	}
	menu_close()
	snip_end()
	hold_end(spent = false)
	if g_carry.from != 0 {
		carry_end(false)
	}
	drag_end(drops = false)
	focus_leave()
	g_corner_press, g_repeat_us, g_typing.repeat_us = false, 0, 0
	l.on, l.begun_us, l.wrong, l.next_us = true, ipc.now_us(), false, 0
	l.typed, l.count = {}, 0
	lock_tell()
	font_want()
	lock_fit()
	dirty_add(g_screen)
}

@(private = "file")
lock_end :: proc "contextless" () {
	g_lock.on = false
	lock_tell()
	g_lock.typed, g_lock.count = {}, 0
	g_typing.repeat_us = 0
	dirty_add(g_screen)
	focus_enter()
}

@(private = "file")
lock_try :: proc "contextless" () {
	l, now := &g_lock, ipc.now_us()
	if now < l.next_us || !lock_knows() {
		return
	}
	// The settings have no spaces around it, also where a long one was cut
	if strings.trim(string(l.typed[:l.count])) == string(g_settings.lock.passphrase[:g_settings.lock.count]) {
		lock_end()
		return
	}
	l.wrong, l.next_us = true, now + LOCK_AGAIN_US
	l.typed, l.count = {}, 0
	card_paint()
}

lock_key :: proc "contextless" (key: keys.Key) {
	l := &g_lock
	if key != 0 {
		agenda_hush()
	}
	switch {
	case key == 0 || !lock_knows() || g_typing.modifiers & SUPER != 0: return
	case key == '\n' || key == ' ' && g_settings.lock.count == 0:
		lock_try()
		return
	case key == keys.BACKSPACE:
		l.count = max(l.count - 1, 0)
		l.typed[l.count] = 0
	case key == keys.ESCAPE: l.typed, l.count = {}, 0
	case key >= ' ' && key <= '~' && g_settings.lock.count > 0:
		if l.count < LOCK_MOST {
			l.typed[l.count] = u8(key)
			l.count += 1
		}
		l.wrong = false
	}
	card_paint()
}

// Something begins or ceases to ring.
lock_rings :: proc "contextless" () {
	if g_lock.on {
		card_paint()
	}
}

// The mouse, which can only click on what opens it.
lock_pointer :: proc "contextless" (event: ipc.Event) {
	if event.kind == .Button && event.down {
		agenda_hush()
	}
	event := event
	event.x, event.y = i16(g_pointer.x - g_lock.card.x), i16(g_pointer.y - g_lock.card.y)
	if ui.event(&g_lock.ui, event) && card_paint() {
		lock_try()
	}
}

// Draws the time anew when it is another one.
lock_look :: proc "contextless" (now: u64) {
	font_know()
	if g_lock.on && !lock_knows() && now >= g_settings_next_us + LOCK_AGAIN_US {
		g_settings_wish = true
	}
	if g_lock.on && ipc.now_unix() / 60 != g_lock.minute {
		face_paint(now)
	}
}

// -- Its font, which init reads from the disk when it is first needed --

@(private = "file")
font_want :: proc "contextless" () {
	if !g_sans.wanted {
		g_sans.wanted = true
		request_add({op = .Font, id = u32(ipc.Font_Name.Sans)})
	}
}

font_sent :: proc "contextless" () {
	g_sans.asked = true
}

// Another request goes first.
font_cancelled :: proc "contextless" () {
	g_sans.asked = false
}

// The handle is in the response to the request, which the next one takes away.
font_know :: proc "contextless" () {
	if !g_sans.asked || ipc.request_busy() {
		return
	}
	g_sans.asked = false
	r := &ipc.g_start.request
	if r.error != .None {
		return
	}
	at, error := sys.region_map(sys.Handle(r.id), {.Read})
	sys.handle_close(sys.Handle(r.id)) // the mapping keeps it
	if error == .None {
		g_sans.font, g_sans.there = font.open(([^]u8)(at)[:r.text_count])
		g_lock.minute = 0
	}
}

// -- Drawing --

// Works out where all is, for a lock that comes up or a screen that changes.
lock_fit :: proc "contextless" () {
	if g_lock.on {
		g_lock.minute = 0
		face_paint(ipc.now_us())
		card_paint()
	}
}

// Puts text into the picture of the face, or only tells how wide it is.
@(private = "file")
text_cover :: proc "contextless" (f: ^font.Font, size: int, text: string, x, baseline: int, paints: bool) -> int {
	@(static) glyph_pixels: [256 * 1024]u8
	l, pen := &g_lock, i32(0)
	for i in 0 ..< len(text) {
		glyph := font.glyph_find(f, rune(text[i]))
		if p, ok := font.glyph_draw(f, glyph, i32(size), nil, &g_text.scratch, glyph_pixels[:]); ok && paints {
			left, top := x + int(pen >> 6) + p.left, baseline + p.top
			for row in max(-top, 0) ..< min(p.height, l.face.h - top) {
				for column in max(-left, 0) ..< min(p.width, l.face.w - left) {
					cover := &l.cover.pixels[(top + row) * l.face.w + left + column]
					cover^ = max(cover^, u32(p.pixels[row * p.width + column]))
				}
			}
		}
		pen += font.advance(f, glyph, i32(size))
	}
	return int(pen + 63) >> 6
}

@(private = "file")
face_paint :: proc "contextless" (now: u64) {
	l, on := &g_lock, monitor_rect()
	dirty_add(l.face)
	l.face = {}
	f := &g_sans.font
	if !g_sans.there {
		if now < l.begun_us + LOCK_FONT_US { // it is on its way. We wake once a second
			return
		}
		f = &g_text.font
	}
	l.minute = ipc.now_unix() / 60
	date := time.date_with_offset(l.minute * 60, g_settings.utc_offset_min)
	digits, words: [time.TEXT_BYTES]u8
	clock := time.digits_text(digits[:], date, g_settings.hour_24)
	half := time.half_of_day(date[3], g_settings.hour_24)
	day := time.day_text(words[:], date)

	large, small := min(on.h / 6, font.SIZE_MOST), min(on.h / 26, font.SIZE_MOST) // our choice
	wide := text_cover(f, large, clock, 0, 0, false)
	wide_half := text_cover(f, small, half, 0, 0, false)
	wide_day := text_cover(f, small, day, 0, 0, false)
	margin := small / 2
	w := min(max(wide + 2 * wide_half, wide_day) + 2 * margin, on.w)
	h := large + 2 * small + margin
	if !ipc.buffer_try(&l.cover, w * h) {
		return
	}
	l.face = {on.x + (on.w - w) / 2, on.y + on.h * 2 / 5 - h / 2, w, h}
	for &pixel in l.cover.pixels[:w * h] {
		pixel = 0
	}
	x := (w - wide) / 2 // the digits are in the middle, whatever stands beside them
	text_cover(f, large, clock, x, large, true)
	text_cover(f, small, half, x + wide, large, true)
	text_cover(f, small, day, (w - wide_day) / 2, large + small + margin, true)
	dirty_add(l.face)
}

// Returns whether the button was clicked.
@(private = "file")
card_paint :: proc "contextless" () -> (opens: bool) {
	l, on := &g_lock, monitor_rect()
	card_dirty(l.card)
	line := g_text.height + theme.GAP_IN
	w := min(LOCK_COLUMNS * g_text.width, on.w - 4 * theme.GAP_OUT)
	h := 2 * line + 2 * theme.GAP_IN + theme.GAP_OUT + 4 * theme.PADDING
	l.card = {}
	if !ipc.buffer_try(&g_menu_buffer, w * h) { // it opens all the same
		return
	}
	l.card = {on.x + (on.w - w) / 2, on.y + on.h * 13 / 20, w, h}
	card_dirty(l.card)
	c := &l.ui
	ui.begin(c, draw.surface(g_menu_buffer.pixels, w, w, h), &g_text)
	defer ui.end(c)
	card_draw(c.surface, c.surface.clip)
	if !lock_knows() {
		ui.label(c, draw.inset(c.surface.clip, 2 * theme.PADDING), "Reading the settings..", theme.MUTED_HI, .Center)
		return
	}
	area := draw.inset(c.surface.clip, 2 * theme.PADDING)
	row := draw.split_top(&area, line + 2 * theme.GAP_IN)
	draw.split_top(&area, theme.GAP_OUT)
	button := draw.split_right(&row, ui.columns(c, 10)) if g_settings.lock.count > 0 else row
	text := "Enter or Space opens it as well"
	if g_settings.lock.count > 0 {
		draw.split_right(&row, theme.GAP_OUT)
		draw.rounded_box(c.surface, row, theme.RADIUS, 1, theme.BG, theme.ERR if l.wrong else theme.ACCENT)
		field, dot := draw.inset(row, theme.PADDING), max(g_text.width * 3 / 4, 4)
		for i in 0 ..< min(l.count, field.w / (2 * dot)) {
			icon_draw(c.surface, .Disc, field.x + i * 2 * dot, row.y + (row.h - dot) / 2, dot, theme.FG_HI, filled = true)
		}
		if l.count == 0 {
			ui.label(c, field, "Passphrase", theme.MUTED)
		}
		text = "Wrong passphrase" if l.wrong else "Caps Lock is on" if g_typing.caps_lock else "Enter opens it"
	}
	if g_agenda.rings { // but not which one: whoever comes by reads it too
		text = "An alarm rings: any key stops it"
	}
	draw.rounded_rect(c.surface, button, theme.RADIUS, theme.ACCENT)
	opens = ui.clicked(c, button)
	ui.label(c, button, "Unlock", theme.ON_ACCENT, .Center)
	ui.label(c, area, text, theme.ERR if l.wrong else theme.MUTED_HI, .Center)
	return
}

lock_draw :: proc "contextless" (to: draw.Surface) {
	l := &g_lock
	wallpaper_draw(to)
	keeps := u32(0 if theme.g_name == .Contrast else 0x3F3F3F)
	for y in to.clip.y ..< to.clip.y + to.clip.h {
		for &pixel in to.pixels[y * to.pitch + to.clip.x:][:to.clip.w] {
			pixel = pixel >> 2 & keeps
		}
	}
	part := draw.intersect(l.face, to.clip)
	for y in part.y ..< part.y + part.h {
		cover := l.cover.pixels[(y - l.face.y) * l.face.w + part.x - l.face.x:]
		for &pixel, i in to.pixels[y * to.pitch + part.x:][:part.w] {
			if cover[i] != 0 {
				pixel = draw.blend(pixel, theme.WHITE, cover[i])
			}
		}
	}
	shadow_draw(to, l.card)
	draw.blit(to, l.card.x, l.card.y, draw.surface(g_menu_buffer.pixels, l.card.w, l.card.w, l.card.h), {0, 0, l.card.w, l.card.h}, theme.RADIUS_HIGH)
}
