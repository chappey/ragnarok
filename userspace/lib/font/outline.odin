#+vet !unused-procedures
package font

import "lib:draw"

/*
Outlines as paths, for text at any size, angle and color. One interface for the kinds there are: the
quadratic curves of TrueType, and the cubic ones of CFF and Type 1. Services 15.8
*/

Outline_Error :: enum u8 {
	None,
	Not_A_Font,
	No_Outlines, // of a kind we know
	Damaged,
	No_Glyph, // with that number
	Too_Complex, // or the path is full
}

outline_error_text :: proc "contextless" (error: Outline_Error) -> string {
	switch error {
	case .None:        return ""
	case .Not_A_Font:  return "not a font"
	case .No_Outlines: return "a font without outlines of a known kind"
	case .Damaged:     return "a damaged font"
	case .No_Glyph:    return "the font has no such glyph"
	case .Too_Complex: return "a glyph that is too complex"
	}
	return ""
}

Face_Kind :: enum u8 {
	None,
	True_Type,
	Cff,
	Type1, // only from type1_open, as that needs more memory
}

// A font of any kind. The file has to stay where it is.
Face :: struct {
	kind:      Face_Kind,
	glyphs:    u32,
	true_type: Font, // cmap_open and advance work with it, but glyph_find only if `open` takes the file too
	cff:       Cff,
	type1:     Type1,
}

// Takes OpenType files, and CFF without one around it, as documents embed them. No character map is needed.
face_open :: proc "contextless" (file: []u8) -> (f: Face, error: Outline_Error) {
	cff := table_find(file, "CFF ") if is_open_type(file) else file
	if cff == nil {
		ok: bool
		f.true_type, ok = tables_open(file)
		f.kind, f.glyphs = .True_Type, f.true_type.glyphs
		return f, .None if ok else .No_Outlines if f.true_type.glyf == nil else .Damaged
	}
	f.cff, error = cff_open(cff)
	f.kind, f.glyphs = .Cff, f.cff.glyphs
	return
}

// Takes the font units of a glyph to a size of 1.
face_matrix :: proc "contextless" (f: ^Face, glyph: u32) -> draw.Mat2D {
	if f.kind == .Cff {
		return cff_glyph_matrix(&f.cff, glyph)
	}
	if f.kind == .Type1 {
		return f.type1.matrix_
	}
	unit := 1 / f64(max(f.true_type.units_per_em, 1))
	return {unit, 0, 0, unit, 0, 0}
}

// Adds the outline of a glyph to a path, in font units with y upward, to be filled by the nonzero rule. The width is
// how far the pen moves, in the same. With an error the path may have a part of it.
face_path :: proc "contextless" (f: ^Face, glyph: u32, path: ^draw.Path) -> (width: f64, error: Outline_Error) {
	switch f.kind {
	case .None:
		return 0, .Not_A_Font
	case .Cff:
		return cff_path(&f.cff, glyph, path)
	case .Type1:
		return type1_path(&f.type1, glyph, path)
	case .True_Type:
		if f.true_type.long_metrics > 0 {
			width = f64(get_u16(f.true_type.hmtx, 4 * int(min(glyph, f.true_type.long_metrics - 1))))
		}
		error = glyph_path(&f.true_type, glyph, path)
	}
	return
}

// One of the character maps of a font, for those who need another one than glyph_find takes.
Cmap :: struct {
	table:  []u8,
	format: u32,
}

// https://learn.microsoft.com/en-us/typography/opentype/spec/cmap#encoding-records-and-encodings
cmap_open :: proc "contextless" (file: []u8, platform, encoding: u32) -> (c: Cmap, ok: bool) {
	cmap := table_find(file, "cmap")
	for i in 0 ..< int(get_u16(cmap, 2)) {
		record := 4 + 8 * i
		if record + 8 > len(cmap) {
			break
		}
		at := int(get_u32(cmap, record + 4))
		if get_u16(cmap, record) != platform || get_u16(cmap, record + 2) != encoding || at >= len(cmap) {
			continue
		}
		c = {cmap[at:], get_u16(cmap, at)}
		if c.format == 0 || c.format == 4 || c.format == 6 || c.format == 12 {
			return c, true
		}
	}
	return {}, false
}

// 0, the missing glyph, if there is none.
cmap_glyph :: proc "contextless" (c: ^Cmap, code: u32) -> u32 {
	switch c.format {
	// https://learn.microsoft.com/en-us/typography/opentype/spec/cmap#format-0-byte-encoding-table
	case 0: return get_u8(c.table, 6 + int(code)) if code < 256 else 0
	case 4: return cmap_4(c.table, code)
	// https://learn.microsoft.com/en-us/typography/opentype/spec/cmap#format-6-trimmed-table-mapping
	case 6:
		first := get_u16(c.table, 6)
		return get_u16(c.table, 10 + 2 * int(code - first)) if code >= first && code - first < get_u16(c.table, 8) else 0
	case 12: return cmap_12(c.table, code)
	}
	return 0
}

// Adds the outline of a TrueType glyph to a path, in font units with y upward. It is to be filled by the nonzero rule.
glyph_path :: proc "contextless" (f: ^Font, glyph: u32, path: ^draw.Path) -> Outline_Error {
	if glyph >= f.glyphs {
		return .No_Glyph
	}
	parts, points := 0, 0
	error := part_path(f, glyph, {xx = 1 << 16, yy = 1 << 16}, 0, &parts, &points, path)
	return .Too_Complex if error == .None && path.error != .None else error
}

@(private)
part_path :: proc "contextless" (f: ^Font, glyph: u32, t: Transform, depth: int, parts, points: ^int, path: ^draw.Path) -> Outline_Error {
	parts^ += 1
	if depth > DEPTH_MOST || parts^ > PARTS_MOST {
		return .Too_Complex
	}
	data, ok := glyph_data(f, glyph)
	if !ok || len(data) > 0 && len(data) < 10 {
		return .Damaged
	}
	if len(data) == 0 {
		return .None
	}
	if contours := int(get_i16(data, 0)); contours >= 0 {
		return contours_path(data, contours, t, points, path)
	}
	at := 10
	for {
		part, good := part_read(data, &at)
		if !good {
			return .Damaged
		}
		place, near := transform_join(t, part.place)
		if !near {
			return .Damaged
		}
		part_path(f, part.glyph, place, depth + 1, parts, points, path) or_return
		if part.flags & MORE_PARTS == 0 {
			return .None
		}
	}
}

@(private)
contours_path :: proc "contextless" (data: []u8, contours: int, t: Transform, all: ^int, path: ^draw.Path) -> Outline_Error {
	if contours == 0 {
		return .None
	}
	points, count, ok := points_open(data, contours)
	if !ok {
		return .Damaged
	}
	all^ += count
	if all^ > POINTS_MOST {
		return .Too_Complex
	}
	ONE_UNIT :: 1.0 / (1 << 16)
	m := draw.Mat2D{f64(t.xx) * ONE_UNIT, f64(t.yx) * ONE_UNIT, f64(t.xy) * ONE_UNIT, f64(t.yy) * ONE_UNIT, f64(t.dx) * ONE_UNIT, f64(t.dy) * ONE_UNIT}
	index := 0
	for contour in 0 ..< contours {
		last := int(get_u16(data, CONTOUR_ENDS + 2 * contour))
		if last < index || last >= count {
			return .Damaged
		}
		contour_path(data, &points, last + 1 - index, m, path) or_return
		index = last + 1
	}
	return .None
}

// As contour_add: two points in a row that are off the curve have one on it between them, which is left out.
@(private)
contour_path :: proc "contextless" (data: []u8, points: ^Points, count: int, m: draw.Mat2D, path: ^draw.Path) -> Outline_Error {
	first, control, first_off: [2]f64
	started, has_control, has_first_off: bool
	for _ in 0 ..< count {
		on, ok := point_next(data, points)
		if !ok {
			return .Damaged
		}
		p := draw.mat2d_point(m, {f64(points.x), f64(points.y)})
		switch {
		case !started && !on && !has_first_off:
			first_off, has_first_off = p, true
		case !started:
			first = p if on else (first_off + p) / 2
			draw.move_to(path, first.x, first.y)
			started, has_control, control = true, !on, p
		case on:
			if has_control {
				draw.quad_to(path, control.x, control.y, p.x, p.y)
			} else {
				draw.line_to(path, p.x, p.y)
			}
			has_control = false
		case:
			if has_control {
				middle := (control + p) / 2
				draw.quad_to(path, control.x, control.y, middle.x, middle.y)
			}
			control, has_control = p, true
		}
	}
	if !started {
		return .None
	}
	if has_first_off {
		if has_control {
			middle := (control + first_off) / 2
			draw.quad_to(path, control.x, control.y, middle.x, middle.y)
		}
		control, has_control = first_off, true
	}
	if has_control {
		draw.quad_to(path, control.x, control.y, first.x, first.y)
	}
	draw.path_close(path)
	return .None
}