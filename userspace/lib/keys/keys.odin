#+vet !unused-procedures
/*
Keys of a US QWERTY keyboard, for whoever wants them as text or to move about: one Key for each press.
A character and the key that does the same in readline are two different Keys here. Drivers 3.3
*/
package keys

// Below 0x80 it is a character of ASCII. Keys that stand for none have a number of their own above that. On
// top come the modifiers: CONTROL | 'd' is Control and D, a small letter with Shift or without. Shift is only
// told of keys that have no character, since the characters show it already. 0 is no key.
Key :: distinct u16

CONTROL :: Key(0x1000)
ALT     :: Key(0x2000)
SHIFT   :: Key(0x4000)

BACKSPACE :: Key('\b')
TAB       :: Key('\t')
ENTER     :: Key('\n')
ESCAPE    :: Key(0x1B)

HOME      :: Key(0x100)
PAGE_UP   :: Key(0x101)
DELETE    :: Key(0x102)
END       :: Key(0x103)
PAGE_DOWN :: Key(0x104)
RIGHT     :: Key(0x105)
LEFT      :: Key(0x106)
DOWN      :: Key(0x107)
UP        :: Key(0x108)

F1  :: Key(0x109)
F2  :: Key(0x10A)
F3  :: Key(0x10B)
F4  :: Key(0x10C)
F5  :: Key(0x10D)
F6  :: Key(0x10E)
F7  :: Key(0x10F)
F8  :: Key(0x110)
F9  :: Key(0x111)
F10 :: Key(0x112)
F11 :: Key(0x113)
F12 :: Key(0x114)

CONTROL_BITS :: 0x11 // both of them in State.modifiers
SHIFT_BITS   :: 0x22
@(private) ALT_BITS     :: 0x44

// HID Usage Tables 1.7, 10
@(private) KEY_CAPS_LOCK :: 0x39
@(private) KEY_F1        :: 0x3A // from here to F12 without a gap
@(private) KEY_F12       :: 0x45
@(private) KEY_HOME      :: 0x4A // from here to the arrow up they come in the order of HOME to UP
@(private) KEY_UP        :: 0x52
@(private) KEY_NUM_LOCK  :: 0x53
@(private) KEY_PAD       :: 0x54 // from here to its dot without a gap
@(private) KEY_PAD_END   :: 0x63
@(private) KEY_EUROPE_1  :: 0x32 // beside Enter
@(private) KEY_EUROPE_2  :: 0x64 // beside the left Shift
@(private) KEY_PAD_EQUAL :: 0x67
@(private) KEY_MODIFIERS :: 0xE0 // eight: control, shift, alt and GUI, first left, then right
#assert(KEY_UP - KEY_HOME == UP - HOME)
#assert(KEY_F12 - KEY_F1 == F12 - F1)

// The number pad, by usage from KEY_PAD, and what its keys do without Num Lock. 5 does nothing then, and 0 is Insert, for
// which there is no Key.
@(private)
PAD :: "/*-+\n1234567890."
@(private, rodata)
PAD_MOVES := [len(PAD)]Key{5 = END, 6 = DOWN, 7 = PAGE_DOWN, 8 = LEFT, 10 = RIGHT, 11 = HOME, 12 = UP, 13 = PAGE_UP, 15 = DELETE}
@(private)
PAD_DIGITS :: 5 // the first of those that change with Num Lock
#assert(len(PAD) == KEY_PAD_END - KEY_PAD + 1 && PAD[PAD_DIGITS] == '1')

// By usage from 0x04, up to the slash at 0x38. HID Usage Tables 1.7, 10. The two keys that only European keyboards have
// type a backslash, as long as there is only this layout.
@(private)
PLAIN :: "abcdefghijklmnopqrstuvwxyz1234567890\n\x1B\x08\t -=[]\\\\;'`,./"
@(private)
SHIFTED :: "ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()\n\x1B\x08\t _+{}||:\"~<>?"
#assert(len(PLAIN) == 0x38 - 0x04 + 1 && len(SHIFTED) == len(PLAIN) && PLAIN[KEY_EUROPE_1 - 0x04] == '\\')

@(private)
REPEAT_FIRST_US :: u64(400_000) // our choice, if the State has no other
@(private)
REPEAT_NEXT_US  :: u64(33_000) // our choice

State :: struct {
	modifiers: u8, // one bit for each key from KEY_MODIFIERS on that is down
	caps_lock: bool,
	pad_moves: bool, // Num Lock is off. It is on at the start, as most press a number there to type it
	held:      u8, // the key that repeats, or 0
	repeat_us: u64, // when it does so next; 0 is never
	repeat_first_us, repeat_next_us: u64, // by the caller, if not 0: until it repeats, and between two of them
}

// Follows the keys, by their HID usage, and returns the one that a press stands for, or 0. Give it all.
take :: proc "contextless" (state: ^State, usage: u8, down: bool, now_us: u64) -> Key {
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
	if usage == KEY_NUM_LOCK {
		state.pad_moves = !state.pad_moves
		return 0
	}
	key := key_of(state^, usage)
	// One that stands for nothing would only wake the program
	state.held, state.repeat_us = usage, now_us + (state.repeat_first_us if state.repeat_first_us != 0 else REPEAT_FIRST_US) if key != 0 else 0
	return key
}

// Takes all keys for up, as when they go to somebody else. Caps Lock and Num Lock stay.
release :: proc "contextless" (state: ^State) {
	state.modifiers, state.held, state.repeat_us = 0, 0, 0
}

// Caps Lock and Num Lock as one number, for a program that gets the keys now and has missed those before. 0 is what a new
// State has.
locks :: proc "contextless" (state: State) -> u8 {
	return (1 if state.caps_lock else 0) | (2 if state.pad_moves else 0)
}

locks_set :: proc "contextless" (state: ^State, locks: u8) {
	state.caps_lock, state.pad_moves = locks & 1 != 0, locks & 2 != 0
}

// The key that is held down, if it is time for it again, or 0.
take_repeat :: proc "contextless" (state: ^State, now_us: u64) -> Key {
	if state.repeat_us == 0 || now_us < state.repeat_us {
		return 0
	}
	state.repeat_us = now_us + (state.repeat_next_us if state.repeat_next_us != 0 else REPEAT_NEXT_US)
	return key_of(state^, state.held)
}

@(private)
key_of :: proc "contextless" (state: State, usage: u8) -> Key {
	control, shift := state.modifiers & CONTROL_BITS != 0, state.modifiers & SHIFT_BITS != 0
	with := (CONTROL if control else 0) | (ALT if state.modifiers & ALT_BITS != 0 else 0)
	if usage >= KEY_HOME && usage <= KEY_UP {
		return with | (SHIFT if shift else 0) | (HOME + Key(usage - KEY_HOME))
	}
	if usage >= KEY_F1 && usage <= KEY_F12 {
		return with | (SHIFT if shift else 0) | (F1 + Key(usage - KEY_F1))
	}
	if usage >= KEY_PAD && usage <= KEY_PAD_END {
		at := int(usage - KEY_PAD)
		if at >= PAD_DIGITS && state.pad_moves != shift { // Shift does the other of the two
			move := PAD_MOVES[at]
			return with | (SHIFT if shift else 0) | move if move != 0 else 0
		}
		pad := PAD
		return with | Key(pad[at])
	}
	if usage == KEY_PAD_EQUAL {
		return with | '='
	}
	index := int(usage if usage != KEY_EUROPE_2 else KEY_EUROPE_1) - 0x04
	if index < 0 || index >= len(PLAIN) {
		return 0
	}
	plain, shifted := PLAIN, SHIFTED
	letter := index < 26
	c := shifted[index] if shift != (letter && state.caps_lock) && !(letter && control) else plain[index]
	return with | Key(c) if c != 0 else 0
}

// The key that types a character, by its HID usage, and whether Shift has to be down. Not ok if there is none.
usage_of :: proc "contextless" (c: u8) -> (usage: u8, shift, ok: bool) {
	plain, shifted := PLAIN, SHIFTED
	for i in 0 ..< len(plain) {
		if c != 0 && (plain[i] == c || shifted[i] == c) {
			return u8(0x04 + i), plain[i] != c, true
		}
	}
	return
}
