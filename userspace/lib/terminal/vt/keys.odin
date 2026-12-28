#+vet !unused-procedures
package vt

import "lib:ui/keys"

// What a key sends. https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h3-PC-Style-Function-Keys
key_bytes :: proc "contextless" (t: ^Terminal, key: keys.Key, into: ^[8]u8) -> []u8 {
	count := 0
	base := key &~ (keys.CONTROL | keys.ALT | keys.SHIFT)
	if base < 0x80 {
		if keys.ALT & key != 0 { // https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h3-Alt-and-Meta-Keys
			into[0] = 0x1B
			count = 1
		}
		c := u8(base)
		switch {
		case c == '\n': c = '\r'
		case c == '\b': c = 0x7F
		case keys.CONTROL & key != 0:
			switch c {
			case '@' ..= '_', 'a' ..= 'z': c &= 0x1F
			case ' ', '2': c = 0
			case '/':      c = 0x1F
			}
		case c == '\t' && keys.SHIFT & key != 0:
			return into[:count + copy(into[count:], "\x1B[Z")]
		}
		into[count] = c
		return into[:count + 1]
	}
	modifier := u8('1')
	modifier += 1 if keys.SHIFT & key != 0 else 0
	modifier += 2 if keys.ALT & key != 0 else 0
	modifier += 4 if keys.CONTROL & key != 0 else 0
	letter, number := u8(0), u8(0)
	switch base {
	case keys.UP:        letter = 'A'
	case keys.DOWN:      letter = 'B'
	case keys.RIGHT:     letter = 'C'
	case keys.LEFT:      letter = 'D'
	case keys.HOME:      letter = 'H'
	case keys.END:       letter = 'F'
	case keys.DELETE:    number = '3'
	case keys.PAGE_UP:   number = '5'
	case keys.PAGE_DOWN: number = '6'
	case:                return nil
	}
	into[0], into[1] = 0x1B, '['
	count = 2
	if modifier > '1' {
		into[2], into[3], into[4] = number if number != 0 else '1', ';', modifier
		count = 5
	} else if number != 0 {
		into[2] = number
		count = 3
	} else if t.keys_as_application {
		into[1] = 'O'
	}
	into[count] = letter if letter != 0 else '~'
	return into[:count + 1]
}

// What goes around text that is pasted, so that the program does not take it for typed.
// https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h2-Bracketed-Paste-Mode
paste_marks :: proc "contextless" (t: ^Terminal) -> (before, after: string) {
	if t.brackets {
		return "\x1B[200~", "\x1B[201~"
	}
	return
}
