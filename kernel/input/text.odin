package input

// Keys as US QWERTY characters, for whoever wants text. Drivers 3.3

@(private) KEY_CAPS_LOCK :: 0x39
@(private) KEY_PAD_ENTER :: 0x58
@(private) KEY_MODIFIERS :: 0xE0 // eight: control, shift, alt and GUI, first left, then right

// By usage from 0x04, up to the slash at 0x38. HID Usage Tables 1.7, 10
@(private)
PLAIN :: "abcdefghijklmnopqrstuvwxyz1234567890\n\x1B\x08\t -=[]\\\x00;'`,./"
@(private)
SHIFTED :: "ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()\n\x1B\x08\t _+{}|\x00:\"~<>?"
#assert(len(PLAIN) == 0x38 - 0x04 + 1 && len(SHIFTED) == len(PLAIN))

Text_State :: struct {
	modifiers: u8, // one bit for each key from KEY_MODIFIERS on that is down
	caps_lock: bool,
}

// Follows the modifiers, and returns the character a key press stands for, or 0.
text :: proc "contextless" (state: ^Text_State, event: Event) -> u8 {
	key := event.(Key) or_else {}
	if key.usage >= KEY_MODIFIERS && key.usage < KEY_MODIFIERS + 8 {
		bit := u8(1) << (key.usage - KEY_MODIFIERS)
		state.modifiers = state.modifiers | bit if key.down else state.modifiers &~ bit
		return 0
	}
	if !key.down {
		return 0
	}
	if key.usage == KEY_CAPS_LOCK {
		state.caps_lock = !state.caps_lock
		return 0
	}
	if key.usage == KEY_PAD_ENTER {
		return '\n'
	}
	index := int(key.usage) - 0x04
	if index < 0 || index >= len(PLAIN) {
		return 0
	}
	control, shift := state.modifiers & 0x11 != 0, state.modifiers & 0x22 != 0
	plain, shifted := PLAIN, SHIFTED
	letter := index < 26
	if letter && control {
		return plain[index] & 0x1F
	}
	return shifted[index] if shift != (letter && state.caps_lock) else plain[index]
}
