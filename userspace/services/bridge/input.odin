package bridge

import "base:intrinsics"
import "lib:encoding/json"
import "lib:ipc"
import "lib:strconv"
import "lib:sys"
import "lib:system/hardware"
import "lib:ui/keys"

// Keys and the mouse, as if somebody sat there, and what the machine says about itself.
// [doc:services/24-bridge#24] (24.11)

TAKE_US      :: u64(5_000_000) // our choice: for the window manager to take what there is
HOLD_MS_MOST :: 10_000 // our choice
TYPE_US      :: u64(20_000_000) // our choice: for all of a text, if the program takes it slowly
INPUT_BYTES  :: 4096 // our choice: text of one request

g_input_text: [INPUT_BYTES]u8
g_remote: ^ipc.Remote // nil: there is no window manager
g_remote_peer: sys.Handle
g_down: [2][4]u64 // keys and buttons that a request has left down, by their codes

Named_Key :: struct {
	name:  string,
	usage: u8,
}

// HID Usage Tables 1.7, 10. Those with a character are found by that.
@(rodata)
g_named_keys := [?]Named_Key {
	{"enter", 0x28}, {"escape", 0x29}, {"backspace", 0x2A}, {"tab", 0x2B}, {"space", 0x2C}, {"caps_lock", 0x39},
	{"f1", 0x3A}, {"f2", 0x3B}, {"f3", 0x3C}, {"f4", 0x3D}, {"f5", 0x3E}, {"f6", 0x3F},
	{"f7", 0x40}, {"f8", 0x41}, {"f9", 0x42}, {"f10", 0x43}, {"f11", 0x44}, {"f12", 0x45},
	{"insert", 0x49}, {"home", 0x4A}, {"page_up", 0x4B}, {"delete", 0x4C}, {"end", 0x4D}, {"page_down", 0x4E},
	{"right", 0x4F}, {"left", 0x50}, {"down", 0x51}, {"up", 0x52},
	{"num_lock", 0x53}, {"pad_/", 0x54}, {"pad_*", 0x55}, {"pad_-", 0x56}, {"pad_plus", 0x57}, {"pad_enter", 0x58},
	{"pad_1", 0x59}, {"pad_2", 0x5A}, {"pad_3", 0x5B}, {"pad_4", 0x5C}, {"pad_5", 0x5D}, {"pad_6", 0x5E},
	{"pad_7", 0x5F}, {"pad_8", 0x60}, {"pad_9", 0x61}, {"pad_0", 0x62}, {"pad_.", 0x63}, {"pad_\\", 0x64},
	{"control", 0xE0}, {"shift", 0xE1}, {"alt", 0xE2}, {"super", 0xE3},
}

SHIFT_USAGE :: 0xE1
SUPER_USAGE :: 0xE3

// One step: the pointer first, then a button, a key or the wheel with modifiers around it, and then text.
input :: proc "contextless" (params: []json.Value) -> bool {
	key, modifiers, text, place, button, scroll, hold, down := params[0], params[1], params[2], params[3], params[4], params[5], params[6], params[7]
	if g_remote == nil {
		return refuse("There is no screen")
	}
	// All of it is read before any of it happens.
	name: [16]u8
	usage: u8
	shifted := false
	if key.kind != .None {
		word, _ := json.text_read(key, name[:])
		if usage, shifted = key_usage(word) or_return; usage == 0 {
			return false
		}
	}
	held: [4]u8
	held_count := 0
	if modifiers.kind != .None {
		if modifiers.kind != .Array {
			return refuse(MODIFIERS)
		}
		each := json.iterator(modifiers)
		for _, value in json.next(&each) {
			word, _ := json.text_read(value, name[:])
			code, _ := key_usage(word) or_return
			if code < 0xE0 || held_count == len(held) {
				return refuse(MODIFIERS)
			}
			held[held_count] = code
			held_count += 1
		}
	}
	if shifted {
		if held_count == len(held) {
			return refuse(MODIFIERS)
		}
		held[held_count] = SHIFT_USAGE
		held_count += 1
	}
	typed := ""
	if text.kind != .None {
		ok: bool
		if typed, ok = json.text_read(text, g_input_text[:]); !ok {
			return refuse("text is a string of at most 4 KiB")
		}
		for c in transmute([]u8)typed {
			if _, _, there := keys.usage_of(c); !there {
				return refuse("text can only have what a US keyboard has keys for")
			}
		}
	}
	x, y: i16
	if place.kind != .None {
		sides: [2]i16
		count := 0
		if place.kind != .Array {
			return refuse(PLACE)
		}
		each := json.iterator(place)
		for _, value in json.next(&each) {
			side, ok := json.number_read(value)
			if !ok || count == 2 || side > 32767 {
				return refuse(PLACE)
			}
			sides[count] = i16(side)
			count += 1
		}
		if count != 2 {
			return refuse(PLACE)
		}
		x, y = sides[0], sides[1]
	}
	button_code := u8(0) // from 1, as the kernel tells them: the Button page of HID Usage Tables 1.7
	if button.kind != .None {
		switch {
		case json.text_is(button, "left"):   button_code = 1
		case json.text_is(button, "right"):  button_code = 2
		case json.text_is(button, "middle"): button_code = 3
		case: return refuse("mouse_button is left, right or middle")
		}
	}
	lines := 0
	if scroll.kind != .None {
		number := string(scroll.text)
		up := number == "" || number[0] != '-'
		value, ok := strconv.parse_u64(number if up else number[1:])
		if scroll.kind != .Number || !ok || value > 100 {
			return refuse("scroll is a number of lines up from -100 to 100")
		}
		lines = int(value) if up else -int(value)
	}
	hold_ms := u64(0)
	if hold.kind != .None {
		ok: bool
		if hold_ms, ok = json.number_read(hold); !ok || hold_ms > HOLD_MS_MOST {
			return refuse("hold_ms goes up to 10000")
		}
	}
	if down.kind != .None && down.kind != .True && down.kind != .False {
		return refuse("down is true or false, for only one half of a press")
	}

	// A window that hangs can still be closed: keys with Super are for the window manager.
	super := usage == SUPER_USAGE || g_down[0][SUPER_USAGE / 64] >> (SUPER_USAGE % 64) & 1 != 0
	for code in held[:held_count] {
		super ||= code == SUPER_USAGE
	}
	if key.kind != .None && down.kind != .False && !super {
		if why := room_wait(u64(2 + 2 * held_count), ipc.now_us() + TAKE_US); why != "" {
			return refuse(why)
		}
	}

	good := true
	if place.kind != .None {
		good &&= event_give({kind = .Point, x = x, y = y})
	}
	if down.kind != .False {
		for code in held[:held_count] {
			good &&= event_give({kind = .Key, code = code, down = true})
		}
	}
	pressed := [2]ipc.Event{{kind = .Button, code = button_code}, {kind = .Key, code = usage}}
	for half in ([2]bool{true, false}) {
		if half && down.kind == .False || !half && down.kind == .True {
			continue
		}
		if !half && hold_ms != 0 {
			for end := ipc.now_us() + hold_ms * 1000; ipc.now_us() < end; {
				wait(end)
			}
		}
		for event, i in pressed {
			event := event
			event.down = half
			if button.kind != .None if i == 0 else key.kind != .None {
				good &&= event_give(event)
			}
		}
	}
	if lines != 0 {
		good &&= event_give({kind = .Wheel, y = i16(lines)})
	}
	if down.kind != .True {
		for i := held_count - 1; i >= 0; i -= 1 {
			good &&= event_give({kind = .Key, code = held[i]})
		}
	}
	count, why := 0, ""
	end := ipc.now_us() + TYPE_US
	for c in transmute([]u8)typed {
		if !good {
			break
		}
		code, shift, _ := keys.usage_of(c)
		if why = room_wait(4 if shift else 2, min(end, ipc.now_us() + TAKE_US)); why != "" {
			break
		}
		if shift {
			good &&= event_give({kind = .Key, code = SHIFT_USAGE, down = true})
		}
		good &&= event_give({kind = .Key, code = code, down = true})
		good &&= event_give({kind = .Key, code = code})
		if shift {
			good &&= event_give({kind = .Key, code = SHIFT_USAGE})
		}
		count += int(good)
	}
	good &&= events_wait()
	if !good {
		why = "The window manager does not take it"
	}
	result_begin()
	bool_put("ok", why == "")
	if text.kind != .None {
		number_put("typed", u64(count))
	}
	text_put("stderr", why)
	return true
}

MODIFIERS :: "modifiers is a list of up to 4 of super, control, alt and shift"
PLACE     :: "mouse_move is [x, y] on the screen"

key_usage :: proc "contextless" (name: string) -> (usage: u8, shift, ok: bool) {
	if len(name) == 1 {
		if usage, shift, ok = keys.usage_of(name[0]); ok {
			return
		}
	}
	for k in g_named_keys {
		if k.name == name {
			return k.usage, false, true
		}
	}
	return 0, false, refuse("There is no such key. One is a character, or a name such as enter, escape, page_up, left, f5, pad_7 or super")
}

// Until the window that gets the keys has room for that many events, as what does not fit is lost. Returns why it has
// none, or "".
room_wait :: proc "contextless" (events, end: u64) -> string {
	for g_remote != nil {
		told := intrinsics.atomic_load(&g_remote.room)
		room := told & ipc.ROOM_NEVER
		if room == ipc.ROOM_NEVER {
			return "What was typed was dropped, as the window that it was for did not come"
		}
		if room >= g_remote.events.pushed - told >> ipc.ROOM_BITS + events {
			return ""
		}
		if ipc.now_us() >= end {
			return "The window does not read its keys, or not fast enough"
		}
		sys.event_raise(g_remote_peer)
		wait(ipc.now_us() + 5000)
	}
	return "There is no screen"
}

// False if the window manager takes nothing any more.
event_give :: proc "contextless" (event: ipc.Event) -> bool {
	for end := ipc.now_us() + TAKE_US; !ipc.event_push(&g_remote.events, event); {
		if ipc.now_us() >= end {
			return false
		}
		sys.event_raise(g_remote_peer)
		wait(ipc.now_us() + 5000)
	}
	sys.event_raise(g_remote_peer)
	if event.kind == .Key || event.kind == .Button {
		row, bit := &g_down[int(event.kind == .Button)][event.code / 64], u64(1) << (event.code % 64)
		row^ = row^ | bit if event.down else row^ &~ bit
	}
	return true
}

// Until all of it is taken, so that a picture that is asked for next has what it did.
events_wait :: proc "contextless" () -> bool {
	e := &g_remote.events
	for end := ipc.now_us() + TAKE_US; intrinsics.atomic_load(&e.popped) != e.pushed; {
		if ipc.now_us() >= end {
			return false
		}
		wait(ipc.now_us() + 2000)
	}
	return true
}

// Lets go of all that whoever was there has left down.
down_release :: proc "contextless" () {
	if g_remote == nil {
		return
	}
	for &rows, kind in g_down {
		for &row, i in rows {
			for bit in 0 ..< 64 {
				if row >> uint(bit) & 1 != 0 {
					event_give({kind = .Key if kind == 0 else .Button, code = u8(i * 64 + bit)})
				}
			}
			row = 0
		}
	}
}

log :: proc "contextless" (_: []json.Value) -> bool {
	@(static) text: [hardware.REPORT_BYTES]u8
	ipc.telemetry_refresh(g_telemetry)
	said, end := log_read(), g_telemetry.log_end
	hardware := hardware.report(g_telemetry, text[:])
	result_begin()
	bool_put("ok", true)
	text_put("log", said)
	number_put("log_end", end)
	text_put("hardware", hardware)
	return true
}