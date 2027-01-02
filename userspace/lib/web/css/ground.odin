#+vet !unused-procedures
package css

import "lib:web/html"

// Pictures behind a box, and those through which it is seen: where they are and how large.
// https://www.w3.org/TR/css-backgrounds-3/#backgrounds https://www.w3.org/TR/css-masking-1/#positioned-masks
// The values stay texts until something is drawn. Of masks only the first counts, and so does that of background-origin and
// background-clip.

// One of several, of `background` or `mask`
@(private)
Ground_Layer :: struct {
	using pick: Pick,
	at, size, repeat, origin, clip: Span,
}

@(private)
ground_is :: proc "contextless" (property: Property, short: Short) -> bool {
	if short != .None {
		return short == .Mask
	}
	return property == of_other(.Mask) || property == of_other(.Text_Shadow) || property >= of_other(.Box_Shadow) && property <= of_other(.Background_Clip) || property >= of_other(.Background_Size) && property <= of_other(.Stroke_Width)
}

@(private)
ground_layer :: proc "contextless" (c: ^Sheets, from, to: int) -> (layer: Ground_Layer) {
	r := Reader{c, from, to}
	sized := false
	widen :: proc "contextless" (s: ^Span, from, to: int) {
		s^ = span(from, to) if s.count == 0 else span(int(s.at), to)
	}
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End, .Comma: return
		case .Url: layer.pick, _ = pick_read(&r, &t)
		case .Delim: sized |= t.char == '/'
		case .Ident:
			#partial switch word_find(text_of(c, t.text)) {
			case .Repeat, .Repeat_X, .Repeat_Y, .No_Repeat, .Space, .Round: layer.repeat = t.text
			case .Contain, .Cover, .Auto: layer.size = t.text if layer.size.count == 0 else span(int(layer.size.at), r.at)
			case .Left, .Right, .Top, .Bottom, .Center: widen(&layer.at, int(t.at), r.at)
			case .Border_Box, .Padding_Box, .Content_Box: // one is for both
				layer.origin = t.text if layer.origin.count == 0 else layer.origin
				layer.clip = t.text
			}
		case .Number, .Percent, .Dimension: widen(&layer.size if sized else &layer.at, int(t.at), r.at)
		case .Function:
			name := text_of(c, t.text)
			inside := r.at
			if pick, is_picture := pick_read(&r, &t); is_picture {
				layer.pick = pick
				continue
			}
			r.at = inside
			block_skip(&r)
			if math_is(name) {
				widen(&layer.size if sized else &layer.at, int(t.at), r.at)
			}
		}
	}
}

@(private)
ground_read :: proc "contextless" (c: ^Sheets, property: Property, short: Short, from, to: int) -> bool {
	text :: proc "contextless" (c: ^Sheets, p: Others, s: Span) {
		put(c, of_other(p), {kind = .Text, span = s})
	}
	if short == .Mask || property == of_other(.Mask) {
		layer := ground_layer(c, from, to)
		text(c, .Mask, layer.url if layer.url.count > 0 else layer.paint)
		if short == .Mask {
			text(c, .Mask_Size, layer.size)
			text(c, .Mask_Position, layer.at)
			text(c, .Mask_Repeat, layer.repeat)
			border_image_set(c, .Mask_Border, {}) // https://www.w3.org/TR/css-masking-1/#the-mask
		}
		return true
	}
	p := Others(int(property) - P_OTHERS)
	end := to
	#partial switch p {
	case .Background_Origin, .Background_Clip: // of the first picture. https://www.w3.org/TR/css-backgrounds-3/#the-background-clip
		r := Reader{c, from, to}
		for t := next_solid(&r); t.kind != .End; t = next_solid(&r) {
			if t.kind == .Comma {
				continue
			}
			name := text_of(c, t.text)
			if word := word_find(name); t.kind != .Ident || word != .Border_Box && word != .Padding_Box && word != .Content_Box && (p == .Background_Origin || !html.same(name, "text")) {
				return false
			}
			end = r.at if end == to else end
		}
		r = {c, from, end}
		text(c, p, next_solid(&r).text)
		return true
	case .Box_Shadow, .Text_Shadow, .Object_Fit, .Object_Position:
		pieces: [PIECES_MOST]Piece
		sizes := Sizes{font = 16, root = 16, line = 18}
		count, ok := pieces_read(c, from, to, &sizes, &pieces)
		if !ok || (count != 1 && p == .Object_Fit) {
			return false
		}
		if word := word_find(text_of(c, span(from, to))); word == .None && (p == .Box_Shadow || p == .Text_Shadow) {
			end = from
		}
	case .Background_Size: // one for each picture
		for at := from; at <= to; {
			next_at := comma_find(c, at, to)
			pieces: [PIECES_MOST]Piece
			sizes := Sizes{font = 16, root = 16, line = 18}
			if count, ok := pieces_read(c, at, next_at, &sizes, &pieces); !ok || count > 2 {
				return false
			}
			at = next_at + 1
		}
	case .Mask_Size, .Mask_Position, .Mask_Repeat: // up to the next layer
		end = comma_find(c, from, to)
		pieces: [PIECES_MOST]Piece
		sizes := Sizes{font = 16, root = 16, line = 18}
		count, ok := pieces_read(c, from, end, &sizes, &pieces)
		if !ok || count > (4 if p == .Mask_Position else 2) {
			return false
		}
	}
	text(c, p, span(from, end))
	return true
}

// Where the next comma is that is in no function, or else `to`
@(private)
comma_find :: proc "contextless" (c: ^Sheets, from, to: int) -> int {
	r := Reader{c, from, to}
	for {
		t := next(&r)
		#partial switch t.kind {
		case .End: return to
		case .Comma: return int(t.at)
		case .Function, .Open: block_skip(&r)
		}
	}
}

// How many values there are, at least one
@(private)
ground_list_count :: proc "contextless" (c: ^Sheets, list: Span) -> (count: int) {
	to := int(list.at + list.count)
	for at := int(list.at); at <= to; at = comma_find(c, at, to) + 1 {
		count += 1
	}
	return
}

// The value for one of the pictures. If there are fewer values than pictures, they begin again.
// https://www.w3.org/TR/css-backgrounds-3/#layering
@(private)
ground_list_at :: proc "contextless" (c: ^Sheets, list: Span, index: int) -> Span {
	from, to := int(list.at), int(list.at + list.count)
	at, left := from, index
	for {
		end := comma_find(c, at, to)
		if left == 0 {
			return span(at, end)
		}
		left -= 1
		at = end + 1
		if end >= to { // that was the last one
			at, left = from, left % (index - left)
		}
	}
}

// Keeps the values for all pictures, if `p` is a property that can have several. Of a position, what is down comes after what
// is across, and there is a list only if both are from the same one.
@(private)
ground_list_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Property, list: Span) {
	is_across, is_down := p == of_length(.Background_X), p == of_length(.Background_Y)
	if !is_across && !is_down && p != of_word(.Background_Repeat) || list.count == 0 && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		switch {
		case is_across: r.ground_places = list
		case is_down:   r.ground_places = list if list == r.ground_places else {}
		case:           r.ground_repeats = list
		}
	}
}

@(private)
sizes_of :: proc "contextless" (c: ^Sheets, s: ^Style) -> Sizes {
	return {
		font = s.size, root = root_for(c, s, c.root_font.size), line = line_for(s), of_root = root_font_for(c, s),
		zoom = s.zoom, near = s.near, color = s.color[.Color], tint = s.tint[.Color], family = s.family, own = s.own,
	}
}

// The boxes that the pictures behind an element begin at, and that they and its color end at: Border_Box, Padding_Box or
// Content_Box. https://www.w3.org/TR/css-backgrounds-3/#the-background-origin
ground_boxes :: proc "contextless" (c: ^Sheets, s: ^Style) -> (origin, clip: Word) {
	if s.rare == 0 {
		return .Padding_Box, .Border_Box
	}
	r := rare_of(c, s)
	return word_find(text_of(c, r.ground_origin)) if r.ground_origin.count > 0 else .Padding_Box, word_find(text_of(c, r.ground_clip)) if r.ground_clip.count > 0 else .Border_Box
}

// How large a picture is behind a box of the size `room`. `own` is its own size, where 0 is a side that it does not have, and
// `ratio` how wide it is for its height, or 0. https://www.w3.org/TR/css-backgrounds-3/#the-background-size
ground_size :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, room, own: [2]f32, ratio: f32) -> (size: [2]f32) {
	fitted :: proc "contextless" (room: [2]f32, ratio: f32, covers: bool) -> [2]f32 {
		if ratio <= 0 {
			return room
		}
		tall := room.x / ratio
		return {room.x, tall} if (tall >= room.y) == covers else {room.y * ratio, room.y}
	}
	is_auto := [2]bool{true, true}
	pieces: [PIECES_MOST]Piece
	sizes := sizes_of(c, s)
	if text.count > 0 {
		if count, ok := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces); ok {
			if word := pieces[0].d.word; pieces[0].d.kind == .Word && (word == .Contain || word == .Cover) {
				return fitted(room, ratio, word == .Cover)
			}
			for &piece, i in pieces[:min(count, 2)] {
				if piece.d.kind == .Length || piece.d.kind == .Percent || piece.d.kind == .Number {
					l := length_make(c, &piece.d, &sizes)
					size[i], is_auto[i] = max(l.px + f32(l.part) * room[i] / 10000, 0), false
				}
			}
		}
	}
	if is_auto.x && is_auto.y { // https://www.w3.org/TR/css-images-3/#default-sizing
		if own == {} {
			return fitted(room, ratio, false)
		}
		for i in 0 ..< 2 {
			if own[i] > 0 {
				size[i], is_auto[i] = own[i], false
			}
		}
	}
	if is_auto.x {
		size.x = size.y * ratio if ratio > 0 else own.x if own.x > 0 else room.x
	} else if is_auto.y {
		size.y = size.x / ratio if ratio > 0 else own.y if own.y > 0 else room.y
	}
	return
}

// Where a mask is, as Background_X and Background_Y say it for a background
mask_place :: proc "contextless" (c: ^Sheets, s: ^Style) -> (place: [2]Len) {
	text := rare_of(c, s).mask_at
	pieces: [PIECES_MOST]Piece
	sizes := sizes_of(c, s)
	if text.count > 0 {
		if count, ok := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces); ok {
			if both, fits := position_take(c, pieces[:count], &sizes, true); fits {
				return {length_make(c, &both[0], &sizes), length_make(c, &both[1], &sizes)}
			}
		}
	}
	return
}

// The picture of a mask: the text of a gradient, or else an address
mask_pick :: proc "contextless" (c: ^Sheets, s: ^Style) -> Pick {
	text := rare_of(c, s).mask
	r := Reader{c, int(text.at), int(text.at + text.count)}
	if t := next_solid(&r); t.kind == .Function && picture_is(text_of(c, t.text)) {
		return {paint = text, density = 1}
	}
	return {url = text, density = 1}
}

mask_repeat :: proc "contextless" (c: ^Sheets, s: ^Style) -> Word {
	word := word_find(text_of(c, rare_of(c, s).mask_repeat))
	return word if word_fits(.Background_Repeat, word) else .Repeat
}
