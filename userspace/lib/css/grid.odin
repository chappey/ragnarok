#+vet !unused-procedures
package css

import "lib:html"

/*
Grids: what a sheet says about their tracks and lines. It stays text until the layout knows how much room there is.
https://www.w3.org/TR/css-grid-1/#track-sizing https://www.w3.org/TR/css-grid-1/#placement
Left out: subgrids, and lines of a name that are counted from the end.
*/

Track_Kind :: enum u8 {
	Length,
	Fr, // a part of what is left. https://www.w3.org/TR/css-grid-1/#fr-unit
	Auto,
	Min_Content,
	Max_Content,
	Fit_Content, // up to a length
}

Track_Size :: struct {
	len:  Len,
	fr:   f32,
	kind: Track_Kind,
}

Track :: struct {
	least, most: Track_Size,
	// For the layout:
	base, limit: f32,
	at:   f32,
	fits: bool, // of auto-fit: it goes if nothing is in it
	gone: bool,
	done: bool,
}

// A line that an item begins or ends at. https://www.w3.org/TR/css-grid-1/#line-placement
Line :: struct {
	number: int, // or how many tracks, or 0
	spans:  bool,
	name:   Span,
}

@(private)
Track_Reader :: struct {
	c:       ^Sheets,
	sizes:   Sizes,
	tracks:  []Track,
	count:   int,
	want:    string, // the name of a line to find
	nth:     int,
	found:   int, // or -1
	times:   int, // of the repeat() that fills the room
	repeated: int, // tracks in it, once
	again:   f32, // what they take, and
	used:    f32, // what the others do
	filling, fits: bool,
	room:    f32,
}

@(private)
track_sizes_of :: proc "contextless" (c: ^Sheets, s: ^Style) -> Sizes {
	return {s.size, c.root_size, line_of(s), s.near}
}

// Reads a list of tracks, and where its `nth` line with a name is, from 0 on, or -1. `room` is -1 if that is not known.
tracks_read :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, room, gap: f32, into: []Track, want := "", nth := 1) -> (count, line: int) {
	t := Track_Reader{c = c, sizes = track_sizes_of(c, s), tracks = into, want = want, nth = max(nth, 1), found = -1, times = 1, room = room}
	if text.count == 0 {
		return 0, -1
	}
	used := c.used
	defer c.used = used
	r := Reader{c, int(text.at), int(text.at + text.count)}
	tracks_take(&t, &r, 0)
	if t.repeated > 0 && room >= 0 { // https://www.w3.org/TR/css-grid-1/#auto-repeat
		each := t.again + gap * f32(t.repeated)
		left := room - t.used - gap * f32(t.count - t.repeated - 1)
		times := clamp(int(left / max(each, 1)), 1, TRACKS_MOST)
		if times > 1 {
			t.times, t.count, t.found, t.nth, t.repeated = times, 0, -1, max(nth, 1), 0
			r = Reader{c, int(text.at), int(text.at + text.count)}
			tracks_take(&t, &r, 0)
		}
	}
	return min(t.count, len(into)), t.found
}

TRACKS_MOST :: 1000 // our choice: in one direction

@(private)
tracks_take :: proc "contextless" (t: ^Track_Reader, r: ^Reader, depth: int) -> bool {
	bare := false // a row of names came without its height yet
	auto := Track_Size{kind = .Auto}
	for t.count < TRACKS_MOST {
		k := next_solid(r)
		#partial switch k.kind {
		case .End, .Close:
			if bare {
				track_add(t, {least = auto, most = auto})
			}
			return true
		case .String: // in grid-template. https://www.w3.org/TR/css-grid-1/#explicit-grid-shorthand
			if bare {
				track_add(t, {least = auto, most = auto})
			}
			bare = true
			continue
		case .Open:
			if k.char != '[' {
				return false
			}
			for {
				k = next_solid(r)
				if k.kind != .Ident {
					break
				}
				if t.want != "" && text_of(t.c, k.text) == t.want && t.nth > 0 {
					t.nth -= 1
					if t.nth == 0 {
						t.found = t.count
					}
				}
			}
			if k.kind != .Close {
				return false
			}
			continue
		case .Function:
			if !html.same(text_of(t.c, k.text), "repeat") {
				break
			}
			// https://www.w3.org/TR/css-grid-1/#repeat-notation
			first := next_solid(r)
			if depth > 0 || next_solid(r).kind != .Comma {
				return false
			}
			times := int(first.number)
			fills := first.kind == .Ident
			if fills {
				word := text_of(t.c, first.text)
				t.fits = html.same(word, "auto-fit")
				if !t.fits && !html.same(word, "auto-fill") || t.repeated > 0 {
					return false
				}
				times = t.times
				t.again = 0
			} else if first.kind != .Number || times < 1 {
				return false
			}
			from := r.at
			block_skip(r)
			to := max(r.at - 1, from)
			before := t.count
			t.filling = fills
			for _ in 0 ..< times {
				if t.count >= TRACKS_MOST {
					break
				}
				inner := Reader{t.c, from, to}
				had := t.count
				if !tracks_take(t, &inner, depth + 1) || t.count == had {
					return false
				}
			}
			if fills {
				t.repeated = (t.count - before) / times
			}
			t.filling, t.fits = false, false
			continue
		}
		track, ok := track_read(t, r, k)
		if !ok {
			return false
		}
		bare = false
		track_add(t, track)
	}
	return true
}

@(private)
track_add :: proc "contextless" (t: ^Track_Reader, track: Track) {
	track := track
	track.fits = t.filling && t.fits
	if t.count < len(t.tracks) {
		t.tracks[t.count] = track
	}
	t.count += 1
	known := track.most if track.most.kind == .Length else track.least
	if known.kind == .Length {
		wide := known.len.px + f32(known.len.part) * max(t.room, 0) / 10000
		if t.filling {
			t.again += wide
		} else {
			t.used += wide
		}
	}
}

// https://www.w3.org/TR/css-grid-1/#track-sizing
@(private)
track_read :: proc "contextless" (t: ^Track_Reader, r: ^Reader, k: Token) -> (track: Track, ok: bool) {
	if k.kind == .Function {
		name := text_of(t.c, k.text)
		if html.same(name, "minmax") {
			track.least = track_size(t, r, next_solid(r)) or_return
			if next_solid(r).kind != .Comma || track.least.kind == .Fr {
				return
			}
			track.most = track_size(t, r, next_solid(r)) or_return
			return track, next_solid(r).kind == .Close
		}
		if html.same(name, "fit-content") {
			track.most = track_size(t, r, next_solid(r)) or_return
			if track.most.kind != .Length || next_solid(r).kind != .Close {
				return
			}
			track.least.kind, track.most.kind = .Auto, .Fit_Content
			return track, true
		}
	}
	track.most = track_size(t, r, k) or_return
	track.least = track.most
	if track.most.kind == .Fr {
		track.least = {kind = .Auto}
	}
	return track, true
}

@(private)
track_size :: proc "contextless" (t: ^Track_Reader, r: ^Reader, k: Token) -> (size: Track_Size, ok: bool) {
	#partial switch k.kind {
	case .Number: return {}, k.number == 0
	case .Percent: size.len.part = i16(clamp(k.number * 100, 0, 32000))
	case .Dimension:
		name := text_of(t.c, k.text)
		if html.same(name, "fr") {
			return {kind = .Fr, fr = k.number}, k.number >= 0
		}
		unit := unit_find(name) or_return
		size.len.px = in_pixels(t.c, k.number, unit, &t.sizes)
	case .Function:
		name := text_of(t.c, k.text)
		if !math_is(name) {
			return
		}
		sum := function_read(r, &t.sizes, name, 0)
		if !sum.ok || sum.type != .Length {
			return
		}
		size.len = {px = sum.px, part = i16(clamp(sum.percent * 100, -32000, 32000))}
	case .Ident:
		word := text_of(t.c, k.text)
		switch {
		case html.same(word, "auto"): size.kind = .Auto
		case html.same(word, "min-content"): size.kind = .Min_Content
		case html.same(word, "max-content"): size.kind = .Max_Content
		case: return
		}
	case: return
	}
	return size, true
}

// How large the areas are together, and where the one of that name is, in tracks from 0 on.
// https://www.w3.org/TR/css-grid-1/#grid-template-areas-property
areas_read :: proc "contextless" (c: ^Sheets, text: Span, want := "") -> (columns, rows: int, x0, y0, x1, y1: int, found, ok: bool) {
	used := c.used
	defer c.used = used
	r := Reader{c, int(text.at), int(text.at + text.count)}
	for {
		t := next_solid(&r)
		if t.kind == .End {
			return columns, rows, x0, y0, x1, y1, found, rows > 0
		}
		if t.kind != .String {
			if t.kind == .Open || t.kind == .Function {
				block_skip(&r)
			}
			continue
		}
		line := text_of(c, t.text)
		count := 0
		for at := 0; at < len(line); {
			if html.is_space(line[at]) {
				at += 1
				continue
			}
			from := at
			for at < len(line) && !html.is_space(line[at]) && (line[at] == '.') == (line[from] == '.') {
				at += 1
			}
			if want != "" && line[from:at] == want {
				if !found {
					x0, y0, x1, y1, found = count, rows, count + 1, rows + 1, true
				}
				x0, x1, y1 = min(x0, count), max(x1, count + 1), rows + 1
			}
			count += 1
		}
		if count == 0 || (rows > 0 && count != columns) {
			return
		}
		columns = count
		rows += 1
	}
}

line_read :: proc "contextless" (c: ^Sheets, text: Span) -> (line: Line, ok: bool) {
	if text.count == 0 {
		return {}, true
	}
	used := c.used
	defer c.used = used
	r := Reader{c, int(text.at), int(text.at + text.count)}
	any := false
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End: return line, any && (!line.spans || line.number >= 0)
		case .Number:
			if !t.whole || t.number == 0 || line.number != 0 {
				return
			}
			line.number = int(clamp(t.number, -TRACKS_MOST, TRACKS_MOST))
		case .Function:
			name := text_of(c, t.text)
			if !math_is(name) {
				return
			}
			sizes := Sizes{16, 16, 16, {}}
			sum := function_read(&r, &sizes, name, 0)
			if !sum.ok || sum.type != .Number {
				return
			}
			line.number = int(clamp(sum.px, -TRACKS_MOST, TRACKS_MOST))
		case .Ident:
			if html.same(text_of(c, t.text), "span") {
				line.spans = true
			} else if html.same(text_of(c, t.text), "auto") {
				return {}, !any
			} else if line.name.count > 0 {
				return
			} else {
				line.name = t.text
			}
		case: return
		}
		any = true
	}
}

// -- Reading the properties --

@(private)
grid_is :: proc "contextless" (property: Property, short: Short) -> bool {
	#partial switch short {
	case .None: return (property >= of_other(.Grid_Columns) && property <= of_other(.Row_End)) || property == of_word(.Grid_Flow)
	case .Grid, .Grid_Template, .Grid_Column, .Grid_Row, .Grid_Area: return true
	}
	return false
}

@(private)
trimmed :: proc "contextless" (c: ^Sheets, from, to: int) -> Span {
	from, to := from, to
	for from < to && html.is_space(c.bytes[from]) {
		from += 1
	}
	for to > from && html.is_space(c.bytes[to - 1]) {
		to -= 1
	}
	return span(from, to)
}

@(private)
grid_read :: proc "contextless" (c: ^Sheets, property: Property, short: Short, from, to: int, s: ^Sizes) -> bool {
	parts: [4]Span // between the /
	count := 0
	{
		r := Reader{c, from, to}
		start := from
		for {
			t := next(&r)
			if t.kind == .Open || t.kind == .Function {
				block_skip(&r)
			} else if t.kind == .End || (t.kind == .Delim && t.char == '/') {
				if count == len(parts) {
					return false
				}
				parts[count] = trimmed(c, start, int(t.at))
				if parts[count].count == 0 {
					return false
				}
				count += 1
				start = r.at
				if t.kind == .End {
					break
				}
			}
		}
	}
	#partial switch short {
	case .None: return count == 1 && grid_put(c, property, parts[0], s)
	case .Grid_Column, .Grid_Row, .Grid_Area: // https://www.w3.org/TR/css-grid-1/#placement-shorthands
		first := of_other(.Column_Start if short == .Grid_Column else .Row_Start)
		if count > (4 if short == .Grid_Area else 2) {
			return false
		}
		order := [4]Property{first, first + 1, 0, 0}
		if short == .Grid_Area {
			order = {of_other(.Row_Start), of_other(.Column_Start), of_other(.Row_End), of_other(.Column_End)}
		}
		for i in 0 ..< (4 if short == .Grid_Area else 2) {
			value := Span{}
			if i < count {
				value = parts[i]
			} else { // a name goes on to the side that is not given
				from_ := 0 if i < 3 || count < 2 else 1
				if line, ok := line_read(c, parts[from_]); ok && line.name.count > 0 && line.number == 0 && !line.spans {
					value = parts[from_]
				}
			}
			grid_put(c, order[i], value, s) or_return
		}
		return true
	}
	// https://www.w3.org/TR/css-grid-1/#explicit-grid-shorthand https://www.w3.org/TR/css-grid-1/#grid-shorthand
	values: [5]Span // columns, rows, those of themselves, and areas, in the order of the properties
	flow := Word.Row
	if count > 2 {
		return false
	}
	for part, i in parts[:count] {
		one := part
		if short == .Grid {
			r := Reader{c, int(part.at), int(part.at + part.count)}
			flows, dense := false, false
			at := r.at
			for {
				t := next_solid(&r)
				if t.kind != .Ident {
					break
				}
				if html.same(text_of(c, t.text), "auto-flow") {
					flows = true
				} else if html.same(text_of(c, t.text), "dense") {
					dense = true
				} else {
					break
				}
				at = r.at
			}
			if flows {
				if count != 2 {
					return false
				}
				flow = (.Dense if dense else .Row) if i == 0 else .Column_Dense if dense else .Column
				values[3 if i == 0 else 2] = trimmed(c, at, int(part.at + part.count))
				continue
			}
		}
		if i == 0 {
			if _, _, _, _, _, _, _, ok := areas_read(c, one); ok {
				values[4] = one
			}
			if count == 1 && values[4].count == 0 && !html.same(text_of(c, one), "none") {
				return false
			}
		}
		values[1 if i == 0 else 0] = one
	}
	for value, i in values {
		if (i == 2 || i == 3) && short != .Grid {
			continue
		}
		grid_put(c, of_other(.Grid_Columns) + Property(i), value, s) or_return
	}
	if short == .Grid {
		put(c, of_word(.Grid_Flow), {kind = .Word, word = flow})
	}
	return true
}

@(private)
grid_put :: proc "contextless" (c: ^Sheets, property: Property, value: Span, s: ^Sizes) -> bool {
	value := value
	text := text_of(c, value)
	if property == of_word(.Grid_Flow) { // https://www.w3.org/TR/css-grid-1/#grid-auto-flow-property
		word := word_find(text)
		switch {
		case word == .Row, word == .Column, word == .Dense:
		case html.same(text, "row dense"), html.same(text, "dense row"): word = .Dense
		case html.same(text, "column dense"), html.same(text, "dense column"): word = .Column_Dense
		case: return false
		}
		put(c, property, {kind = .Word, word = word})
		return true
	}
	other := Others(int(property) - P_OTHERS)
	#partial switch other {
	case .Grid_Columns, .Grid_Rows, .Grid_Auto_Columns, .Grid_Auto_Rows:
		if html.same(text, "none") || html.same(text, "auto") {
			value = {}
		} else if value.count > 0 {
			t := Track_Reader{c = c, sizes = s^ if s != nil else {16, 16, 18, {}}, times = 1, found = -1}
			r := Reader{c, int(value.at), int(value.at + value.count)}
			used := c.used
			ok := tracks_take(&t, &r, 0) && t.count > 0
			c.used = used
			if !ok {
				return false
			}
		}
	case .Grid_Areas:
		if html.same(text, "none") {
			value = {}
		} else if value.count > 0 {
			_, _, _, _, _, _, _, ok := areas_read(c, value)
			if !ok {
				return false
			}
		}
	case:
		if _, ok := line_read(c, value); !ok {
			return false
		}
		if html.same(text, "auto") {
			value = {}
		}
	}
	put(c, property, {kind = .Text, span = value})
	return true
}
