#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:draw"
import "lib:draw/font"
import "lib:dsa"

/*
What the glyphs of a font look like, 9.6 to 9.9: which outline of the program in the file each code means, or which
letter of a font of the system stands in for it, made as wide as the file says.
*/

@(private)
System_Face :: struct {
	is_there: bool,
	face:     font.Face,
}

@(private)
Look :: struct {
	key:         u64, // of the font it belongs to, or 0
	serial:      u32, // for the glyphs that are kept
	generation:  int, // of the programs
	in_shared:   bool, // the program is, so it goes with them
	is_embedded: bool,
	face:        font.Face,
	file:        []u8, // of that
	glyphs:      [256]u16, // simple: by the code
	numbers:     []u8, // composite: the glyph of each CID, two bytes each. 9.7.4.2
	by_letter:   font.Cmap, // composite, when the codes are letters
	standard:    Standard_Font,
}

@(private)
system_open :: proc "contextless" (s: ^System_Face, bytes: []u8) {
	f, ok := font.open(bytes)
	if ok {
		s^ = {true, {kind = .True_Type, glyphs = f.glyphs, true_type = f}}
	}
}

// Valid until the next call. The document can throw its fonts away in between, and so can the renderer.
@(private)
look_of :: proc "contextless" (r: ^Render, w: ^Walk, s: ^State, f: ^Font) -> ^Look {
	index := s.font_at.index - 1
	look := &r.looks[index]
	if look.key != f.key {
		look.key, look.generation = f.key, -1
		look.in_shared = true
		r.serial += 1
		look.serial = r.serial
	}
	if look.in_shared && look.generation != r.generation {
		look_load(r, w, s, f, look)
	}
	return look
}

@(private)
look_load :: proc "contextless" (r: ^Render, w: ^Walk, s: ^State, f: ^Font, look: ^Look) {
	d := r.d
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	look.is_embedded, look.in_shared, look.numbers, look.by_letter = false, false, nil, {}
	look.generation = r.generation
	dict := hold(d, resolve(d, s.font))
	below := dict
	if f.is_composite {
		at := 0
		first, _ := item_get(d, get(d, dict, "DescendantFonts"), &at)
		below = hold(d, first)
	}
	descriptor := hold(d, get(d, below, "FontDescriptor"))
	buffer: [128]u8
	look.standard = font_standard(name_text(get(d, below, "BaseFont"), buffer[:]), integer(get(d, descriptor, "Flags")))

	program: Value
	for key in ([3]string{"FontFile3", "FontFile2", "FontFile"}) { // [spec:iso-32000#table-126]
		if program = get(d, descriptor, key); program.kind == .Stream {
			break
		}
	}
	if program.kind != .Stream || !program_open(r, s, program, look) {
		return
	}
	look.is_embedded = true
	if f.is_composite {
		if v := get(d, below, "CIDToGIDMap"); v.kind == .Stream {
			before := r.generation
			numbers, ok := shared_load(r, s, v)
			look.numbers = numbers
			if !ok || before != r.generation { // it took the room of the program
				look.is_embedded = false
				return
			}
			look.in_shared = true
		}
		if f.is_unicode && look.face.kind == .True_Type {
			look.by_letter, _ = letters_open(look.file)
		}
		return
	}
	intrinsics.mem_zero(&look.glyphs, size_of(look.glyphs))
	if look.face.kind == .True_Type {
		glyphs_by_map(d, f, look, dict, descriptor)
	} else {
		glyphs_by_name(d, f, look, dict)
	}
}

// Unpacks a stream to the end of the shared memory, in front of the others there. All of them go if there is no room.
@(private)
shared_load :: proc "contextless" (r: ^Render, s: ^State, v: Value) -> (bytes: []u8, ok: bool) {
	for {
		from := (s.clip.used + 15) &~ 15
		if from < r.programs {
			room := r.shared[from:r.programs]
			temp := dsa.arena_temp_begin(&r.d.arena)
			stream, good := stream_open(r.d, v)
			count, whole := 0, false
			if good && stream.codec == .None {
				count, whole = stream_load(r.d, &stream, room)
			}
			dsa.arena_temp_end(temp)
			if !good || whole {
				r.programs = (r.programs - count) &~ 15
				bytes = r.shared[r.programs:][:count]
				intrinsics.mem_copy(raw_data(bytes), raw_data(room), count)
				return bytes, good && count > 0
			}
		}
		if r.programs == r.programs_end {
			return
		}
		programs_drop(r)
	}
}

@(private)
program_open :: proc "contextless" (r: ^Render, s: ^State, v: Value, look: ^Look) -> bool {
	bytes, ok := shared_load(r, s, v)
	if !ok {
		return false
	}
	look.in_shared, look.generation, look.file = true, r.generation, bytes
	error: font.Outline_Error
	if look.face, error = font.face_open(bytes); error == .None {
		return true
	}
	// The index goes to the front of the free part first, as nobody knows how long it gets.
	from := (s.clip.used + 15) &~ 15
	room := max(r.programs - from, 0)
	index := ([^]font.Type1_Entry)(raw_data(r.shared[from:]))[:room / size_of(font.Type1_Entry)]
	type1, used, bad := font.type1_open(bytes, index)
	if bad != .None {
		return false
	}
	r.programs -= used * size_of(font.Type1_Entry)
	kept := ([^]font.Type1_Entry)(raw_data(r.shared[r.programs:]))[:used]
	copy(kept, index[:used])
	subrs := len(type1.subrs)
	type1.subrs, type1.chars = kept[:subrs], kept[subrs:]
	look.face = {kind = .Type1, glyphs = u32(len(type1.chars)), type1 = type1}
	return true
}

// The map from letters, whichever version of Unicode it says it is for
@(private)
letters_open :: proc "contextless" (file: []u8) -> (c: font.Cmap, ok: bool) {
	for id in ([6][2]u32{{3, 1}, {0, 3}, {0, 4}, {0, 1}, {0, 0}, {0, 2}}) {
		if c, ok = font.cmap_open(file, id[0], id[1]); ok {
			return
		}
	}
	return
}

// 9.6.6.4
@(private)
glyphs_by_map :: proc "contextless" (d: ^Document, f: ^Font, look: ^Look, dict, descriptor: Value) {
	file := look.file
	letters, has_letters := letters_open(file)
	symbols, has_symbols := font.cmap_open(file, 3, 0)
	mac, has_mac := font.cmap_open(file, 1, 0)
	by_name := get(d, dict, "Encoding").kind != .None && !(has_symbols && integer(get(d, descriptor, "Flags")) & 4 != 0)
	for &out, code in look.glyphs {
		glyph: u32
		letter := u32(f.letters[code])
		if by_name && letter != 0 {
			if has_letters {
				glyph = font.cmap_glyph(&letters, letter)
			}
			if glyph == 0 && has_mac {
				for other, i in MAC_LETTERS {
					if u32(other) == letter {
						glyph = font.cmap_glyph(&mac, u32(i))
						break
					}
				}
			}
		}
		if glyph == 0 && has_symbols {
			for page in ([4]u32{0xF000, 0, 0xF100, 0xF200}) {
				if glyph = font.cmap_glyph(&symbols, page + u32(code)); glyph != 0 {
					break
				}
			}
		}
		if glyph == 0 && has_mac && !(by_name && has_letters) {
			glyph = font.cmap_glyph(&mac, u32(code))
		}
		if glyph == 0 && has_letters && !by_name {
			glyph = font.cmap_glyph(&letters, letter)
			if glyph == 0 {
				glyph = font.cmap_glyph(&letters, 0xF000 + u32(code))
			}
			if glyph == 0 && !has_symbols && !has_mac {
				glyph = font.cmap_glyph(&letters, u32(code)) // some makers put their codes where letters belong
			}
		}
		if glyph == 0 && !has_letters && !has_symbols && !has_mac {
			glyph = u32(code) // a font without any map, where this is all that is left to try
		}
		out = u16(glyph) if glyph < look.face.glyphs else 0
	}
}

@(private)
face_glyph_name :: proc "contextless" (f: ^font.Face, glyph: u32) -> string {
	return font.type1_glyph_name(&f.type1, glyph) if f.kind == .Type1 else font.cff_glyph_name(&f.cff, glyph)
}

@(private)
face_name_glyph :: proc "contextless" (f: ^font.Face, name: string) -> u32 {
	glyph: u32
	if f.kind == .Type1 {
		glyph, _ = font.type1_name_glyph(&f.type1, name)
	} else {
		glyph, _ = font.cff_name_glyph(&f.cff, name)
	}
	return glyph
}

// 9.6.6.2: what the font itself says, then what the file says about it. Both name the glyphs.
@(private)
glyphs_by_name :: proc "contextless" (d: ^Document, f: ^Font, look: ^Look, dict: Value) {
	face := &look.face
	if face.kind == .Cff && face.cff.is_cid { // there are no names
		for &out, code in look.glyphs {
			glyph, _ := font.cff_cid_glyph(&face.cff, u32(code))
			out = u16(glyph)
		}
		return
	}
	encoding := hold(d, get(d, dict, "Encoding"))
	has_base := encoding.kind == .Name || get(d, encoding, "BaseEncoding").kind == .Name
	if !has_base {
		if face.kind == .Type1 {
			at := 0
			for code, name in font.type1_code_next(&face.type1, &at) {
				look.glyphs[code] = u16(face_name_glyph(face, name))
			}
		} else {
			for &out, code in look.glyphs {
				out = u16(font.cff_code_glyph(&face.cff, u8(code)))
			}
		}
	}
	// By the letter that a name means, as there are several names for some.
	NAMES_MOST :: 4096
	count := int(min(face.glyphs, NAMES_MOST))
	letters := ([^]u16)(raw_data(dsa.arena_reserve(&d.arena, count * size_of(u16), 16)))[:count]
	if raw_data(letters) == nil {
		return
	}
	for &letter, glyph in letters {
		letter = glyph_letter(face_glyph_name(face, u32(glyph)), -1)
	}
	charge(d, count * 200)
	for &out, code in look.glyphs {
		if out == 0 && f.letters[code] != 0 {
			for letter, glyph in letters {
				if letter == f.letters[code] {
					out = u16(glyph)
					break
				}
			}
		}
	}
	names := len(face.type1.chars) if face.kind == .Type1 else int(face.glyphs) + face.cff.strings.count // that each search goes through
	at, code := 0, 0
	differences := get(d, encoding, "Differences")
	buffer: [128]u8
	for v in item_get(d, differences, &at) {
		if v.kind != .Name {
			code = integer(v, 256)
			continue
		}
		if code >= 0 && code < 256 {
			if !charge(d, names) { // the same code can come again and again
				return
			}
			name := name_text(v, buffer[:])
			glyph := face_name_glyph(face, name)
			if glyph == 0 && name != ".notdef" {
				if letter := glyph_letter(name, code); letter != 0 {
					for other, i in letters {
						if other == letter {
							glyph = u32(i)
							break
						}
					}
				}
			}
			look.glyphs[code] = u16(glyph)
		}
		code += 1
	}
}

// Adds the outline of a glyph to a path, and says how to get from there to a font of size 1. Not ok if it is not known.
@(private)
look_outline :: proc "contextless" (r: ^Render, look: ^Look, g: ^Glyph, p: ^draw.Path) -> (m: Matrix, ok: bool) {
	if !look.is_embedded {
		return system_outline(r, look, g, p)
	}
	glyph: u32
	face := &look.face
	switch {
	case !g.font.is_composite:
		glyph = u32(look.glyphs[g.code & 0xFF])
		if glyph == 0 && g.letters.count == 0 {
			return
		}
	case look.by_letter.table != nil && g.letters.count > 0:
		glyph = font.cmap_glyph(&look.by_letter, u32(g.letters.letters[0]))
	case look.numbers != nil:
		at := int(g.cid) * 2
		glyph = u32(look.numbers[at]) << 8 | u32(look.numbers[at + 1]) if at + 1 < len(look.numbers) else 0
	case face.kind == .Cff:
		glyph, _ = font.cff_cid_glyph(&face.cff, g.cid)
	case:
		glyph = g.cid
	}
	if _, error := font.face_path(face, glyph, p); error == .No_Glyph {
		return
	}
	return font.face_matrix(face, glyph), true
}

// Which of the fonts of the system to look into, one after the other
@(rodata)
@(private)
SYSTEM_ORDER := [Standard_Font][3]u8 {
	.Sans              = {0, 1, 2},
	.Sans_Bold         = {0, 1, 2},
	.Serif             = {1, 0, 2},
	.Serif_Bold        = {1, 0, 2},
	.Serif_Italic      = {1, 0, 2},
	.Serif_Bold_Italic = {1, 0, 2},
	.Mono              = {2, 0, 1},
	.Symbol            = {1, 0, 2},
	.Dingbats          = {2, 0, 1},
}

@(private)
system_outline :: proc "contextless" (r: ^Render, look: ^Look, g: ^Glyph, p: ^draw.Path) -> (m: Matrix, ok: bool) {
	letter := rune(g.font.letters[g.code & 0xFF]) if !g.font.is_composite else 0
	if letter == 0 && g.letters.count > 0 {
		letter = g.letters.letters[0]
	}
	if letter == 0 || letter == ' ' || letter == 0xA0 {
		return
	}
	face: ^font.Face
	glyph: u32
	for i in SYSTEM_ORDER[look.standard] {
		system := &r.system[i]
		if !system.is_there {
			continue
		}
		if found := u32(font.glyph_find(&system.face.true_type, letter)); found != 0 {
			face, glyph = &system.face, found
			break
		}
		if face == nil {
			face = &system.face // whose box says that something is missing
		}
	}
	if face == nil {
		return
	}
	width, error := font.face_path(face, glyph, p)
	if error != .None {
		return
	}
	shift: [2]f64
	#partial switch look.standard {
	case .Sans_Bold, .Serif_Bold, .Serif_Bold_Italic: // four of them, a bit apart, are one that is bold
		once := p^
		across, up := 0.05 / font.face_matrix(face, glyph).a, 0.03 / font.face_matrix(face, glyph).d
		draw.path_append(p, &once, {1, 0, 0, 1, across, 0})
		draw.path_append(p, &once, {1, 0, 0, 1, 0, up})
		draw.path_append(p, &once, {1, 0, 0, 1, across, up})
		shift = {-0.025, -0.015}
	}
	m = font.face_matrix(face, glyph)
	m.e, m.f = m.e + shift.x, m.f + shift.y
	have, wanted := width * m.a, width_of(g.font, g.cid)
	if have > 0 && wanted > 0 && !g.font.is_vertical {
		stretch := clamp(wanted / have, 0.4, 1.3)
		m.a *= stretch
		m.e += (wanted - have * stretch) / 2 if wanted > have * stretch else 0
	}
	#partial switch look.standard {
	case .Serif_Italic, .Serif_Bold_Italic: m.c = 0.2 * m.d
	}
	return m, true
}
