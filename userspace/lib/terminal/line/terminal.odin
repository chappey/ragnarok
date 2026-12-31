package line

import "lib:ui/keys"

// Keys from a terminal, which sends the special ones as sequences. [spec:ecma-48#5.4]

Terminal :: struct {
	state:    enum u8 {
		Plain,
		Escape,
		Sequence,
	},
	number:   u8, // the first one in the sequence
	modifier: u8, // the last one, if there are several
	several:  bool,
	unknown:  bool, // it has a byte that is in none of ours
}

// Takes the next byte and returns the key it completes, or 0.
terminal_key :: proc "contextless" (t: ^Terminal, byte: u8) -> keys.Key {
	if byte == 0x1B { // begins anew, also in the middle of another one
		t.state = .Escape
		return 0
	}
	switch t.state {
	case .Plain:
		return byte_key(byte)
	case .Escape:
		if byte == '[' || byte == 'O' {
			t^ = {state = .Sequence}
			return 0
		}
		t.state = .Plain
		key := byte_key(byte)
		return keys.ALT | key if key != 0 else 0
	case .Sequence:
		switch byte {
		case '0' ..= '9':
			value := &t.modifier if t.several else &t.number
			value^ = u8(min(int(value^) * 10 + int(byte - '0'), 255)) // more than any that we know
			return 0
		case ';':
			t.several = true
			t.modifier = 0
			return 0
		case ' ' ..= '/', ':', '<' ..= '?':
			t.unknown = true
			return 0
		}
		t.state = .Plain
		if byte < '@' || byte > '~' { // none that ends a sequence, so this one was cut off
			return byte_key(byte)
		}
		if t.unknown {
			return 0
		}
		// 5 is xterm's number for Control. Shift and Alt are left out, so with them an arrow is just the arrow.
		control := keys.CONTROL if t.modifier == 5 else 0
		switch byte {
		case 'A': return control | keys.UP
		case 'B': return control | keys.DOWN
		case 'C': return control | keys.RIGHT
		case 'D': return control | keys.LEFT
		case 'H': return control | keys.HOME
		case 'F': return control | keys.END
		case '~':
			switch t.number {
			case 1, 7: return control | keys.HOME
			case 3:    return control | keys.DELETE
			case 4, 8: return control | keys.END
			}
		}
	}
	return 0
}

// A terminal has one byte for Control and a letter, and for some keys the same. There is no key for the bytes
// from 0x80 on, which are parts of characters that are not ASCII.
@(private)
byte_key :: proc "contextless" (byte: u8) -> keys.Key {
	switch byte {
	case '\r', '\n':  return keys.ENTER
	case '\b', 0x7F:  return keys.BACKSPACE
	case '\t':        return keys.TAB
	case 1 ..= 26:    return keys.CONTROL | keys.Key('a' + byte - 1)
	case ' ' ..= '~': return keys.Key(byte)
	}
	return 0
}
