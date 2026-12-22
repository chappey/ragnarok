package line

// Keys from a terminal, which sends the special ones as sequences. ECMA-48, 5.4

Terminal :: struct {
	state:    enum u8 {
		Plain,
		Escape,
		Sequence,
	},
	number:   u8, // the first one in the sequence
	modifier: u8, // the last one, if there are several
	several:  bool,
}

// Takes the next byte and returns the key it completes, or 0.
terminal_key :: proc "contextless" (t: ^Terminal, byte: u8) -> u8 {
	switch t.state {
	case .Plain:
		if byte == 0x1B {
			t.state = .Escape
			return 0
		}
		return byte & 0x7F
	case .Escape:
		if byte == '[' || byte == 'O' {
			t^ = {state = .Sequence}
			return 0
		}
		t.state = .Plain
		return ALT | byte if byte != 0x1B else 0
	case .Sequence:
		switch byte {
		case '0' ..= '9':
			value := &t.modifier if t.several else &t.number
			value^ = value^ * 10 + (byte - '0')
			return 0
		case ';':
			t.several = true
			t.modifier = 0
			return 0
		}
		t.state = .Plain
		switch byte {
		case 'A': return CONTROL & 'P'
		case 'B': return CONTROL & 'N'
		case 'C': return ALT | 'f' if t.modifier == 5 else CONTROL & 'F' // 5 is Control
		case 'D': return ALT | 'b' if t.modifier == 5 else CONTROL & 'B'
		case 'H': return CONTROL & 'A'
		case 'F': return CONTROL & 'E'
		case '~':
			switch t.number {
			case 1, 7: return CONTROL & 'A'
			case 3:    return CONTROL & 'D'
			case 4, 8: return CONTROL & 'E'
			}
		}
	}
	return 0
}
