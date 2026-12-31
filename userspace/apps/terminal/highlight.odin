package terminal

import "lib:ipc"
import "lib:strconv"
import "lib:system/registry"
import "lib:text/regex"

/*
Colors for what grep prints into a window. The utility says nothing about them, so that what goes through a
pipe or into a file is always plain text: the terminal looks for the same pattern once more.
[doc:services/09-terminal#9] (9.12)
*/

HIGHLIGHT_BYTES :: 4096 // our choice: a longer line is colored in parts

Highlight :: struct {
	on:             bool,
	names, numbers: bool, // that stand in front of each line
	volumes:        bool, // and those names can begin with that of a volume, such as 1:
	compiled:       regex.Pattern,
	machine:        regex.Machine,
	bytes:          [HIGHLIGHT_BYTES]u8, // of the line that is not complete yet
	count:          int,
	within:         bool, // the start of the line was shown already
}

g_highlight: ^Highlight // nil until the first grep in a window

// Looks at the last program of a line, before it starts.
highlight_begin :: proc "contextless" (id: registry.Id, words: []string, names: bool) {
	h := g_highlight
	if h != nil {
		h.on, h.count, h.within = false, 0, false
	}
	if id != .Grep || ipc.g_window == nil {
		return
	}
	if h == nil {
		at, error := ipc.memory_try(size_of(Highlight))
		if error != .None {
			return // the text is worth more than its colors
		}
		h = (^Highlight)(at)
		g_highlight = h
	}
	h.names, h.numbers, h.volumes = names, false, false
	reader := registry.Reader{entry = &registry.utilities[id]}
	text := ""
	any_case, plain := false, false
	for word in words[1:] {
		kind, type := registry.word_read(&reader, word)
		if kind == .Operand && type == .Text {
			text = word
		} else if kind == .Operand {
			h.volumes |= volume_prefix(word) > 0
		} else if kind == .Option && word != "--" {
			for i in 1 ..< len(word) {
				switch word[i] {
				case 'i':           any_case = true
				case 'F':           plain = true
				case 'n':           h.numbers = true
				case 'v', 'c', 'l': return // there is nothing to point at
				}
			}
		}
	}
	h.on = text != "" && regex.compile(&h.compiled, text, any_case, plain) == .None
}

// What the last program of a line has put out.
highlight_show :: proc "contextless" (data: []u8) {
	h := g_highlight
	if h == nil || !h.on {
		show_text(data)
		return
	}
	for c in data {
		h.bytes[h.count] = c
		h.count += 1
		if c == '\n' || h.count == len(h.bytes) {
			highlight_end()
			h.within = c != '\n'
		}
	}
}

// Shows what there is of a line.
highlight_end :: proc "contextless" () {
	h := g_highlight
	if h == nil {
		return
	}
	text := h.bytes[:h.count]
	h.count = 0
	if len(text) == 0 {
		return
	}
	ending := text[len(text) - 1:] if text[len(text) - 1] == '\n' else nil
	text = text[:len(text) - len(ending)]
	if start := 0 if h.within else prefix_bytes(string(text)); start > 0 {
		out_color(.Quiet)
		show_text(text[:start])
		out_color(.Plain)
		text = text[start:]
	}
	shown := 0
	for from := 0; from <= len(text); {
		match := regex.find(&h.compiled, &h.machine, text, from) or_break
		start, end := int(match[0]), int(match[1])
		show_text(text[shown:start])
		out_color(.Match)
		show_text(text[start:end])
		out_color(.Plain)
		shown = end
		from = regex.after(text, match)
	}
	show_text(text[shown:])
	show_text(ending)
}

// The name and the number in front of a line, with the colons behind them.
@(private="file")
prefix_bytes :: proc "contextless" (text: string) -> (at: int) {
	h := g_highlight
	colon :: proc "contextless" (text: string, from: int) -> int {
		for i in from ..< len(text) {
			if text[i] == ':' {
				return i + 1
			}
		}
		return from
	}
	if h.names {
		at = colon(text, volume_prefix(text) if h.volumes else 0)
	}
	return colon(text, at) if h.numbers else at
}

// The bytes of "1:" at the start of a path, or 0.
@(private="file")
volume_prefix :: proc "contextless" (text: string) -> int {
	_, digits := strconv.read_u64(text)
	return digits + 1 if digits > 0 && digits < len(text) && text[digits] == ':' else 0
}
