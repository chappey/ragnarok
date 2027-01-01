#+vet !unused-procedures
package css

import "lib:web/html"

// Pictures behind a box, and those through which it is seen: where they are and how large.
// https://www.w3.org/TR/css-backgrounds-3/#backgrounds https://www.w3.org/TR/css-masking-1/#positioned-masks
// The values stay texts until something is drawn. Of masks only the first counts.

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
	case .Background_Size, .Mask_Size, .Mask_Position, .Mask_Repeat: // up to the next layer
		r := Reader{c, from, to}
		for {
			t := next(&r)
			if t.kind == .End {
				break
			} else if t.kind == .Comma {
				end = int(t.at)
				break
			} else if t.kind == .Function || t.kind == .Open {
				block_skip(&r)
			}
		}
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

// How large a picture is behind a box of the size `room`. `own` is its own size, or 0 if it has none.
// https://www.w3.org/TR/css-backgrounds-3/#the-background-size
ground_size :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, room, own: [2]f32) -> (size: [2]f32) {
	size = own if own.x > 0 && own.y > 0 else room
	if text.count == 0 {
		return
	}
	ratio := size
	pieces: [PIECES_MOST]Piece
	sizes := sizes_of(c, s)
	count, ok := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces)
	if !ok {
		return
	}
	if word := pieces[0].d.word; pieces[0].d.kind == .Word && (word == .Contain || word == .Cover) {
		x, y := room.x / ratio.x, room.y / ratio.y
		return ratio * (min(x, y) if word == .Contain else max(x, y))
	}
	is_auto := [2]bool{true, true}
	for &piece, i in pieces[:min(count, 2)] {
		if piece.d.kind == .Length || piece.d.kind == .Percent || piece.d.kind == .Number {
			l := length_make(c, &piece.d, &sizes)
			size[i], is_auto[i] = max(l.px + f32(l.part) * room[i] / 10000, 0), false
		}
	}
	if is_auto.x && !is_auto.y {
		size.x = size.y * ratio.x / ratio.y
	} else if is_auto.y && !is_auto.x {
		size.y = size.x * ratio.y / ratio.x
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
