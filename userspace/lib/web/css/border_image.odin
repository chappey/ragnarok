#+vet !unused-procedures
package css

import "lib:web/html"

/*
The picture that a border can be made of. https://www.w3.org/TR/css-backgrounds-3/#border-images

The values stay texts until something is drawn, and an empty one is what the property begins with. Where a picture cannot be had
a border looks as its style says. Left out: a cross-fade(), which counts as such a picture, and what a filter() does.
*/

@(private)
BORDER_IMAGE_PARTS :: 5

// In the order of Others
@(private, rodata)
BORDER_IMAGE_INITIAL := [BORDER_IMAGE_PARTS]string{"none", "100%", "1", "0", "stretch"}

@(private)
is_border_image :: proc "contextless" (p: Property) -> bool {
	return p >= of_other(.Border_Image_Source) && p <= of_other(.Border_Image_Repeat)
}

// How many of the pieces are a value for that property, from the first one on. 0: there is none.
@(private)
border_image_take :: proc "contextless" (c: ^Sheets, p: Others, pieces: []Piece) -> (count: int) {
	numbers := 0
	filled := false
	for piece, i in pieces {
		d := piece.d
		if i > 0 && (piece.comma || piece.slash) {
			break
		}
		is_good := !(d.number < 0) || d.computed
		#partial switch p {
		case .Border_Image_Source:
			is_picture := d.kind == .Text && d.unit != .Q || d.kind == .Nothing && d.span.count > 0
			return int(is_picture || d.kind == .Word && d.word == .None)
		case .Border_Image_Repeat:
			if i == 2 || d.kind != .Word || d.word != .Stretch && d.word != .Repeat && d.word != .Round && d.word != .Space {
				return i
			}
			count += 1
			continue
		case .Border_Image_Slice: // `fill` stands in front of the numbers or behind them
			if d.kind == .Word && !filled && html.same(text_of(c, piece.name), "fill") {
				filled = true
				count += 1
				if i > 0 {
					return
				}
				continue
			}
			is_good &&= d.kind == .Number || d.kind == .Percent && d.color == 0
		case .Border_Image_Width: is_good &&= d.kind == .Number || d.kind == .Percent || d.kind == .Length || d.kind == .Word && d.word == .Auto
		case: is_good &&= d.kind == .Number || d.kind == .Length
		}
		if !is_good || numbers == 4 {
			break
		}
		numbers += 1
		count += 1
	}
	return count if numbers > 0 || p == .Border_Image_Repeat else 0
}

@(private)
border_image_read :: proc "contextless" (c: ^Sheets, property: Property, short: Short, from, to: int, s: ^Sizes) -> bool {
	pieces: [PIECES_MOST]Piece
	usual := Sizes{font = 16, root = 16, line = 18}
	n := pieces_read(c, from, to, s if s != nil else &usual, &pieces) or_return
	if pieces[0].comma || pieces[0].slash {
		return false
	}
	text :: proc "contextless" (pieces: []Piece) -> Span {
		return {} if pieces[0].d.word == .None && pieces[0].d.kind == .Word else pieces_text(pieces)
	}
	if short == .None {
		if border_image_take(c, Others(int(property) - P_OTHERS), pieces[:n]) != n {
			return false
		}
		put(c, property, {kind = .Text, span = text(pieces[:n])})
		return true
	}
	texts: [BORDER_IMAGE_PARTS]Span
	has: [BORDER_IMAGE_PARTS]bool
	take :: proc "contextless" (c: ^Sheets, part: Others, pieces: []Piece, at: ^int, texts: ^[BORDER_IMAGE_PARTS]Span, has: ^[BORDER_IMAGE_PARTS]bool) -> bool {
		i := int(part) - int(Others.Border_Image_Source)
		if at^ >= len(pieces) || has[i] {
			return false
		}
		count := border_image_take(c, part, pieces[at^:])
		if count == 0 {
			return false
		}
		texts[i], has[i] = text(pieces[at^:][:count]), true
		at^ += count
		return true
	}
	// How many / are in front of a piece. One that stands alone leaves out the width.
	slashes :: proc "contextless" (c: ^Sheets, pieces: []Piece, at: int) -> (count: int) {
		if at >= len(pieces) || !pieces[at].slash {
			return
		}
		before := pieces[at - 1].text
		r := Reader{c, int(before.at + before.count), int(pieces[at].text.at)}
		for t := next_solid(&r); t.kind != .End; t = next_solid(&r) {
			count += 1
		}
		return
	}
	for at := 0; at < n; {
		if pieces[at].comma || pieces[at].slash {
			return false
		}
		if take(c, .Border_Image_Source, pieces[:n], &at, &texts, &has) || take(c, .Border_Image_Repeat, pieces[:n], &at, &texts, &has) {
			continue
		}
		take(c, .Border_Image_Slice, pieces[:n], &at, &texts, &has) or_return
		behind := slashes(c, pieces[:n], at)
		if behind == 1 {
			take(c, .Border_Image_Width, pieces[:n], &at, &texts, &has) or_return
			behind = slashes(c, pieces[:n], at) + 1
		}
		switch behind {
		case 0, 1:
		case 2: take(c, .Border_Image_Outset, pieces[:n], &at, &texts, &has) or_return
		case: return false
		}
	}
	border_image_set(c, texts)
	return true
}

@(private)
border_image_set :: proc "contextless" (c: ^Sheets, texts: [BORDER_IMAGE_PARTS]Span) {
	for one, i in texts {
		put(c, of_other(.Border_Image_Source) + Property(i), {kind = .Text, span = one})
	}
}

// How many of the values for the four sides have to be said
@(private)
sides_needed :: proc "contextless" (v: [4]$T) -> int {
	return 4 if v[3] != v[1] else 3 if v[2] != v[0] else 2 if v[1] != v[0] else 1
}

// The shorthand of these, as short as it can be
@(private)
border_image_join :: proc "contextless" (w: ^Writer, texts: [BORDER_IMAGE_PARTS]string) {
	is_own: [BORDER_IMAGE_PARTS]bool
	for text, i in texts {
		is_own[i] = text != BORDER_IMAGE_INITIAL[i]
	}
	from := w.count
	part :: proc "contextless" (w: ^Writer, from: int, text: string) {
		write(w, " " if w.count > from else "")
		write(w, text)
	}
	if is_own[0] {
		part(w, from, texts[0])
	}
	if is_own[1] || is_own[2] || is_own[3] {
		part(w, from, texts[1])
	}
	if is_own[2] {
		part(w, from, "/ ")
		write(w, texts[2])
	}
	if is_own[3] {
		part(w, from, "/ " if is_own[2] else "/ / ")
		write(w, texts[3])
	}
	if is_own[4] {
		part(w, from, texts[4])
	}
	write(w, "none" if w.count == from else "")
}

// One side of a width, a slice or an outset
Border_Image_Side :: struct {
	using len: Len,
	times:     f32, // instead of a length: of the width of the border, or pixels of the picture
	is_auto:   bool,
}

// What the painter needs, with the sides in the order of Side
Border_Image :: struct {
	using pick:           Pick,
	slice, width, outset: [4]Border_Image_Side,
	fills:                bool, // the middle is there as well
	repeat:               [2]Word, // across and down
}

has_border_image :: #force_inline proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	return s.rare != 0 && rare_of(c, s).border_image[0].count > 0
}

// Not ok if it names no picture
border_image_of :: proc "contextless" (c: ^Sheets, s: ^Style) -> (b: Border_Image, ok: bool) {
	if !has_border_image(c, s) {
		return
	}
	text := rare_of(c, s).border_image[0]
	r := Reader{c, int(text.at), int(text.at + text.count)}
	t := next_solid(&r)
	b.pick = pick_read(&r, &t) or_return
	b.slice, b.fills = border_image_sides(c, s, .Border_Image_Slice, {len = {part = 10000}})
	b.width, _ = border_image_sides(c, s, .Border_Image_Width, {times = 1})
	b.outset, _ = border_image_sides(c, s, .Border_Image_Outset, {})
	b.repeat = {.Stretch, .Stretch}
	pieces: [PIECES_MOST]Piece
	sizes := sizes_of(c, s)
	text = rare_of(c, s).border_image[int(Others.Border_Image_Repeat) - int(Others.Border_Image_Source)]
	if n, is_read := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces); is_read {
		b.repeat = {pieces[0].d.word, pieces[n - 1].d.word}
	}
	return b, true
}

@(private = "file")
border_image_sides :: proc "contextless" (c: ^Sheets, s: ^Style, p: Others, initial: Border_Image_Side) -> (sides: [4]Border_Image_Side, fills: bool) {
	text := rare_of(c, s).border_image[int(p) - int(Others.Border_Image_Source)]
	sizes := sizes_of(c, s)
	pieces: [PIECES_MOST]Piece
	n, ok := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces)
	count := 0
	for &piece in pieces[:n if ok else 0] {
		one: Border_Image_Side
		#partial switch piece.d.kind {
		case .Number: one.times = max(piece.d.number, 0)
		case .Word:
			if piece.d.word != .Auto {
				fills = true
				continue
			}
			one.is_auto = true
		case: one.len = length_make(c, &piece.d, &sizes)
		}
		if count < len(sides) {
			sides[count] = one
			count += 1
		}
	}
	if count == 0 {
		sides[0] = initial
		count = 1
	}
	for i in count ..< len(sides) {
		sides[i] = sides[max(i - 2, 0)]
	}
	return
}

// How far what is drawn with a box reaches out of it: its shadows, and the picture of its border
back_reach :: proc "contextless" (c: ^Sheets, s: ^Style) -> (reach: f32) {
	if s.shadowed {
		reach = shadow_reach(c, s)
	}
	if has_border_image(c, s) {
		outset, _ := border_image_sides(c, s, .Border_Image_Outset, {})
		for one, i in outset {
			reach = max(reach, one.px + one.times * s.length[Lengths(int(Lengths.Border_Top_Width) + i)].px)
		}
	}
	return
}
