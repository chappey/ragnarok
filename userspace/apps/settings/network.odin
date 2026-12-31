package settings

import "lib:crypto/random"
import "lib:crypto/secret"
import "lib:draw"
import "lib:encoding/hex"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

// How this machine is connected, and who can drive it from elsewhere. `init` has the key and does what is said here.
// [doc:services/24-bridge#24] (24.12), [doc:services/40-settings#40] (40.8), [doc:security#3] (3.24)

KEY_BYTES :: 32

g_remote: struct {
	key:     [KEY_BYTES]u8,
	has_key: bool,
	runs:    bool,
	reads:   bool, // the key is on show
	typed:   ui.Field, // another one, in hexadecimal digits
}

remote_ask :: proc "contextless" (what: u32) {
	r, request := &g_remote, &ipc.g_start.request
	request.id = what
	error := ipc.request(.Remote)
	if error != .None {
		if what != ipc.REMOTE_ASK {
			g_message = "There is no disk to keep the key on" if error == .No_Volume else ipc.fs_error_text(error)
		}
		return
	}
	r.runs, r.has_key = request.id == 1, request.text_count == KEY_BYTES
	r.key = {}
	if r.has_key {
		copy(r.key[:], request.text[:KEY_BYTES])
	}
	secret.wipe((^[KEY_BYTES]u8)(&request.text))
}

remote_turn_on :: proc "contextless" (key: ^[KEY_BYTES]u8) {
	request := &ipc.g_start.request
	request.text_count = u32(copy(request.text[:], key[:]))
	secret.wipe(key)
	remote_ask(ipc.REMOTE_ON)
	g_remote.reads = g_message == ""
}

// With a new key, which is what the other computer needs next, so it is on show.
remote_make :: proc "contextless" () {
	key: [KEY_BYTES]u8
	if !random.fill(key[:]) {
		g_message = "The processor gives no random numbers to make a key of"
		return
	}
	remote_turn_on(&key)
}

remote_toggle :: proc "contextless" () {
	if g_remote.runs {
		remote_ask(ipc.REMOTE_OFF)
		g_remote.reads = false
	} else {
		remote_make()
	}
}

// Takes the key that was typed, with spaces wherever the user likes them.
remote_type :: proc "contextless" () {
	key: [KEY_BYTES]u8
	count, good := 0, true
	for c in transmute([]u8)ui.field_text(&g_remote.typed) {
		if c == ' ' {
			continue
		}
		digit := hex.digit_value(c)
		if digit > 15 || count == 2 * KEY_BYTES {
			good = false
			break
		}
		key[count / 2] = key[count / 2] << 4 | digit
		count += 1
	}
	if !good || count != 2 * KEY_BYTES {
		g_message = "A key has 64 digits, of 0 to 9 and a to f"
		return
	}
	secret.wipe(&g_remote.typed)
	remote_turn_on(&key)
	g_row = .Remote
}

// True if the key was for the line where a key is typed.
remote_key :: proc "contextless" (key: keys.Key) -> bool {
	switch key {
	case keys.ESCAPE, keys.TAB, keys.UP, keys.DOWN: return false
	case keys.ENTER:                                remote_type()
	case:                                           ui.field_key(&g_remote.typed, key)
	}
	return true
}

remote_paste :: proc "contextless" () {
	for c in ipc.clip_pasted() {
		if hex.digit_value(c) <= 15 {
			one := [1]u8{c}
			ui.field_put(&g_remote.typed, string(one[:]))
		}
	}
}

@(private = "file")
key_text :: proc "contextless" (p: ^ui.Phrase, bytes: []u8) {
	for b, i in bytes {
		digits: [2]u8
		ui.phrase_add(p, " " if i > 0 && i % 4 == 0 else "", hex.format(digits[:], u64(b)))
	}
}

remote_copy :: proc "contextless" () {
	if g_remote.has_key {
		text: ui.Phrase
		key_text(&text, g_remote.key[:])
		ipc.clip_copy(text.bytes[:text.count])
	}
}

network_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	r := &g_remote
	line := row_draw(c, area, .Remote, "Remote control")
	if on, chosen := switch_draw(c, &line, r.runs); chosen && on != r.runs {
		remote_toggle()
	}
	line = row_draw(c, area, .Key_Show, "Key")
	if r.has_key {
		if button_draw(c, &line, "Hide" if r.reads else "Show") {
			r.reads = !r.reads
		}
		if button_draw(c, &line, "Copy") {
			remote_copy()
		}
		if button_draw(c, &line, "New..") {
			g_asks = .Key_New
		}
	} else {
		ui.label(c, line, "there is none", theme.MUTED_HI)
	}
	line = row_draw(c, area, .Key_Type, "Take another key")
	draw.rounded_rect(c.surface, line, theme.RADIUS, theme.SURFACE)
	if ui.clicked(c, line) {
		g_row = .Key_Type
	}
	line = {line.x + theme.PADDING, line.y, max(line.w - 2 * theme.PADDING, 0), line.h}
	if g_row == .Key_Type {
		ui.text_input(c, line, "", &r.typed)
	} else {
		ui.label(c, line, "Click here and type its 64 digits", theme.MUTED_HI, .Tail)
	}

	address := ipc.name_text(&ipc.g_start.net_status)
	draw.split_top(area, theme.GAP_OUT)
	fact_draw(c, area, "Status", "Off" if !r.runs else "Listening on :47110" if address != "" else "On, but there is no network yet")
	if r.has_key && r.reads {
		for half in 0 ..< 2 {
			text: ui.Phrase
			key_text(&text, r.key[half * KEY_BYTES / 2:][:KEY_BYTES / 2])
			fact_draw(c, area, "Key" if half == 0 else "", ui.phrase_text(&text))
		}
	}
	if r.runs {
		note_draw(c, area, "Whoever has the key can do all that you can here")
		note_draw(c, area, "On the other computer: odin run meta/ota -- pair")
	}

	title_draw(c, area, "This machine")
	if app.g_net == nil {
		fact_draw(c, area, "Network", "There is no network card")
		return
	}
	fact_draw(c, area, "Network", "Wi-Fi" if g_telemetry != nil && bool(g_telemetry.card.is_radio) else "Cable")
	at, shown := 0, false
	for name, text in net_line(&at) {
		shown = name == "wifi" || name == "ipv4" || name == "ipv6" || (shown && name == "")
		if shown {
			fact_draw(c, area, "" if name == "" else "In" if name == "wifi" else "IPv4" if name == "ipv4" else "IPv6", text)
		}
	}
	if g_telemetry != nil && bool(g_telemetry.card.is_radio) {
		note_draw(c, area, "Super+I has the wireless networks")
	}
}
