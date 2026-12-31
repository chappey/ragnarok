package terminal

import "lib:terminal/vt"
import "lib:ui/theme"

/*
Colors that a utility puts out among its text, if it is registered as one that does and has a window at its other end:
only those of the letters, by [spec:ecma-48#8.3.117]. They stay in the lines as an ink. Anything else that begins with
an escape is left out. [doc:services/09-terminal#9] (9.16)
*/

// Inks behind the named ones are places in g_tints. Once all are used the oldest gets another color, and so do the
// letters that had it.
TINTS :: 255 - int(max(Ink))

g_tints: struct {
	colors:     [TINTS]vt.Color,
	count:      int,
	next:       int, // to be used again
	state:      enum u8 {Text, Escape, Parameters},
	parameters: [8]u32, // our choice: more are left out
	filled:     int, // of them, with the one that is being read
}

colors_show :: proc "contextless" (data: []u8) {
	t := &g_tints
	from := 0
	for c, i in data {
		switch t.state {
		case .Text:
			if c == 0x1B {
				show_text(data[from:i])
				t.state = .Escape
			}
			continue
		case .Escape: // [spec:ecma-48#5.4]: the start of a control sequence
			if c == '[' {
				t.state, t.parameters, t.filled = .Parameters, {}, 1
				continue
			}
			t.state = .Text
		case .Parameters: // [spec:ecma-48#5.4.1] and [spec:ecma-48#5.4.2]
			switch {
			case c >= '0' && c <= '9':
				if t.filled <= len(t.parameters) {
					p := &t.parameters[t.filled - 1]
					p^ = min(p^ * 10 + u32(c - '0'), 0xFFFF)
				}
				continue
			case c == ';':
				t.filled = min(t.filled + 1, len(t.parameters) + 1)
				continue
			case c >= 0x20 && c < 0x40:
				continue
			case c == 'm': tint_set()
			}
			t.state = .Text
		}
		from = i + 1
	}
	if t.state == .Text {
		show_text(data[from:])
	}
}

colors_end :: proc "contextless" () {
	g_tints.state = .Text
	out_color(.Plain)
}

@(private="file")
tint_set :: proc "contextless" () {
	t := &g_tints
	count := min(t.filled, len(t.parameters))
	for i := 0; i < count; i += 1 {
		switch p := t.parameters[i]; p {
		case 0, 39:     out_color(.Plain)
		case 30 ..= 37: out_color(tint_of(vt.INDEXED | vt.Color(p - 30)))
		case 90 ..= 97: out_color(tint_of(vt.INDEXED | vt.Color(p - 90 + 8)))
		case 38, 48:
			color: vt.Color
			switch {
			case i + 2 < count && t.parameters[i + 1] == 5:
				color = vt.INDEXED | vt.Color(t.parameters[i + 2] & 0xFF)
				i += 2
			case i + 4 < count && t.parameters[i + 1] == 2:
				r, g, b := min(t.parameters[i + 2], 255), min(t.parameters[i + 3], 255), min(t.parameters[i + 4], 255)
				color = vt.DIRECT | vt.Color(r << 16 | g << 8 | b)
				i += 4
			case:
				return
			}
			if p == 38 {
				out_color(tint_of(color))
			}
		}
	}
}

@(private="file")
tint_of :: proc "contextless" (color: vt.Color) -> Ink {
	t := &g_tints
	at := t.count
	for have, i in t.colors[:t.count] {
		if have == color {
			at = i
			break
		}
	}
	if at == t.count {
		if t.count < TINTS {
			t.count += 1
		} else {
			at = t.next
			t.next = (t.next + 1) % TINTS
		}
		t.colors[at] = color
	}
	return Ink(int(max(Ink)) + 1 + at)
}

ink_color :: proc "contextless" (ink: Ink) -> u32 {
	switch ink {
	case .Plain:          return theme.FG
	case .Typed:          return theme.FG_HI
	case .Prompt, .Folder: return theme.ACCENT
	case .Mark:           return theme.OK
	case .Error:          return theme.ERR
	case .Match:          return theme.WARN
	case .Quiet:          return theme.MUTED_HI
	}
	return color_of(g_tints.colors[int(ink) - int(max(Ink)) - 1], theme.FG)
}