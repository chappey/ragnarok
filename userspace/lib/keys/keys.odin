#+vet !unused-procedures
/*
Keys as US QWERTY text, for whoever wants that: one byte for each press. Alt sets the top bit. Keys
that move through text give the control code that does the same in readline, as an arrow to the left
gives Control-B. The kernel and programs use it alike. Drivers 3.3
*/
package keys

// What keys give besides characters, as in readline
HOME      :: 0x01 // Control-A
LEFT      :: 0x02 // Control-B
DELETE    :: 0x04 // Control-D
END       :: 0x05 // Control-E
RIGHT     :: 0x06 // Control-F
BACKSPACE :: 0x08
DOWN      :: 0x0E // Control-N
UP        :: 0x10 // Control-P
CONTROL_U :: 0x15
ESCAPE    :: 0x1B

// Two that give no text. HID Usage Tables 1.7, 10
KEY_PAGE_UP   :: 0x4B
KEY_PAGE_DOWN :: 0x4E

SHIFT :: u8(0x22) // the bits of both in State.modifiers

@(private) KEY_CAPS_LOCK :: 0x39
@(private) KEY_HOME      :: 0x4A
@(private) KEY_PAD_ENTER :: 0x58
@(private) KEY_MODIFIERS :: 0xE0 // eight: control, shift, alt and GUI, first left, then right

// By usage from 0x04, up to the slash at 0x38. HID Usage Tables 1.7, 10
@(private)
PLAIN :: "abcdefghijklmnopqrstuvwxyz1234567890\n\x1B\x08\t -=[]\\\x00;'`,./"
@(private)
SHIFTED :: "ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()\n\x1B\x08\t _+{}|\x00:\"~<>?"
#assert(len(PLAIN) == 0x38 - 0x04 + 1 && len(SHIFTED) == len(PLAIN))

// By usage from KEY_HOME, up to the arrow up: Home, Page Up, Delete, End, Page Down,
// then the arrows right, left, down and up.
@(private)
MOVES :: "\x01\x00\x04\x05\x00\x06\x02\x0E\x10"

@(private)
REPEAT_FIRST_US :: u64(400_000) // our choice
@(private)
REPEAT_NEXT_US  :: u64(33_000) // our choice

State :: struct {
	modifiers: u8, // one bit for each key from KEY_MODIFIERS on that is down
	caps_lock: bool,
	held:      u8, // the key that repeats, or 0
	repeat_us: u64, // when it does so next; 0 is never
}

// Follows the keys, by their HID usage, and returns the text a press stands for, or 0. Give it all.
text :: proc "contextless" (state: ^State, usage: u8, down: bool, now_us: u64) -> u8 {
	if usage >= KEY_MODIFIERS && usage < KEY_MODIFIERS + 8 {
		bit := u8(1) << (usage - KEY_MODIFIERS)
		state.modifiers = state.modifiers | bit if down else state.modifiers &~ bit
		return 0
	}
	if !down {
		if usage == state.held {
			state.held, state.repeat_us = 0, 0
		}
		return 0
	}
	if usage == KEY_CAPS_LOCK {
		state.caps_lock = !state.caps_lock
		return 0
	}
	state.held, state.repeat_us = usage, now_us + REPEAT_FIRST_US
	return key_text(state^, usage)
}

// Takes all keys for up, as when they go to somebody else. Caps Lock stays.
release :: proc "contextless" (state: ^State) {
	state.modifiers, state.held, state.repeat_us = 0, 0, 0
}

// The text of the key that is held down, if it is time for it again, or 0.
text_repeat :: proc "contextless" (state: ^State, now_us: u64) -> u8 {
	if state.repeat_us == 0 || now_us < state.repeat_us {
		return 0
	}
	state.repeat_us = now_us + REPEAT_NEXT_US
	return key_text(state^, state.held)
}

@(private)
key_text :: proc "contextless" (state: State, usage: u8) -> u8 {
	control, shift := state.modifiers & 0x11 != 0, state.modifiers & SHIFT != 0
	alt := u8(0x80) if state.modifiers & 0x44 != 0 else 0
	if usage == KEY_PAD_ENTER {
		return '\n'
	}
	moves := MOVES
	if move := int(usage) - KEY_HOME; move >= 0 && move < len(moves) {
		if control && moves[move] == RIGHT {
			return 0x80 | 'f'
		}
		if control && moves[move] == LEFT {
			return 0x80 | 'b'
		}
		return moves[move]
	}
	index := int(usage) - 0x04
	if index < 0 || index >= len(PLAIN) {
		return 0
	}
	plain, shifted := PLAIN, SHIFTED
	letter := index < 26
	if letter && control {
		return alt | plain[index] & 0x1F
	}
	c := shifted[index] if shift != (letter && state.caps_lock) else plain[index]
	return alt | c if c != 0 else 0
}
