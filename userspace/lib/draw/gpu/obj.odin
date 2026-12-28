package gpu

import "lib:dsa"
import "lib:math"
import "lib:strings"

/*
Wavefront OBJ, and MTL for its materials: http://www.martinreddy.net/gfx/3d/OBJ.spec and
http://paulbourke.net/dataformats/mtl/. Only faces with flat sides are read, and no curves. Lines that are not known are
passed over, as both have grown many since. `Pr` and `Pm`, for roughness and metals, are among those.

A file is gone through twice: once to count, so that there is memory for all of it, and once to read.
*/

@(private)
Obj_Corner :: struct {
	position, uv, normal: i32, // from 0, or -1: it has none
}

@(private)
Obj_Face :: struct {
	corners:  [3]Obj_Corner,
	material: i32,
}

@(private)
NAME_MOST :: 128 // our choice, bytes: a longer name is one that is cut off
@(private)
LISTS_MOST :: 64 // our choice: files with materials

@(private)
Obj_Material :: struct {
	name:       [NAME_MOST]u8,
	name_count: int,
	picture:    [NAME_MOST]u8, // the name of a file
	picture_count: int,
	texture:    Texture, // once that is loaded
	material:   Material,
}

@(private)
Lines :: struct {
	text: []u8,
	at:   int,
}

// The next line that says something, without what is behind a #. One that ends in a \ goes on.
@(private)
line_next :: proc "contextless" (l: ^Lines) -> (line: []u8, ok: bool) {
	for l.at < len(l.text) {
		start := l.at
		for l.at < len(l.text) && l.text[l.at] != '\n' {
			if l.text[l.at] == '\\' && l.at + 1 < len(l.text) && (l.text[l.at + 1] == '\n' || l.text[l.at + 1] == '\r') {
				l.at += 1
				if l.text[l.at] == '\r' && l.at + 1 < len(l.text) && l.text[l.at + 1] == '\n' {
					l.at += 1
				}
			}
			l.at += 1
		}
		line = l.text[start:min(l.at, len(l.text))]
		l.at += 1
		for b, i in line {
			if b == '#' {
				line = line[:i]
				break
			}
		}
		for len(line) > 0 && is_blank(line[0]) {
			line = line[1:]
		}
		for len(line) > 0 && is_blank(line[len(line) - 1]) {
			line = line[:len(line) - 1]
		}
		if len(line) > 0 {
			return line, true
		}
	}
	return nil, false
}

@(private)
is_blank :: proc "contextless" (b: u8) -> bool {
	return b == ' ' || b == '\t' || b == '\r' || b == '\n' || b == '\\'
}

@(private)
word_take :: proc "contextless" (line: ^[]u8) -> []u8 {
	start := 0
	for start < len(line) && is_blank(line[start]) {
		start += 1
	}
	end := start
	for end < len(line) && !is_blank(line[end]) {
		end += 1
	}
	word := line[start:end]
	line^ = line[end:]
	return word
}

// The numbers in what is left of a line: the first three, and how many there are. Not ok: something is no number.
@(private)
numbers_take :: proc "contextless" (line: ^[]u8) -> (numbers: Vec3, count: int, ok: bool) {
	for word := word_take(line); len(word) > 0; word = word_take(line) {
		value, length := float_read(word)
		if length != len(word) {
			return
		}
		if count < 3 {
			numbers[count] = value
		}
		count += 1
	}
	return numbers, count, is_sane(numbers)
}

@(private)
obj_read :: proc "contextless" (b: ^Build, file: []u8) -> Load_Error {
	position_count, uv_count, normal_count, face_count := 0, 0, 0, 0
	lines := Lines{text = file}
	for line in line_next(&lines) {
		rest := line
		switch string(word_take(&rest)) {
		case "v":  position_count += 1
		case "vt": uv_count += 1
		case "vn": normal_count += 1
		case "f":
			corners := 0
			for len(word_take(&rest)) > 0 {
				corners += 1
			}
			face_count += max(corners - 2, 0)
		}
	}
	if face_count == 0 {
		return .Unknown_Kind if position_count == 0 else .Empty
	}
	positions := work_make(b, Vec3, position_count) or_return
	uvs := work_make(b, Vec2, uv_count) or_return
	normals := work_make(b, Vec3, normal_count) or_return
	faces := work_make(b, Obj_Face, face_count) or_return
	materials := work_make(b, Obj_Material, MATERIALS_MOST) or_return
	materials[0].material = MATERIAL // for what has none
	materials[0].material.color = {0.75, 0.75, 0.75, 1}
	material_count := 1
	lists: [LISTS_MOST]string // the files with materials that were read, by their names in `file`
	list_count := 0
	position_count, uv_count, normal_count, face_count = 0, 0, 0, 0
	material := 0

	lines = {text = file}
	for line in line_next(&lines) {
		rest := line
		switch string(word_take(&rest)) {
		case "v":
			numbers, count, ok := numbers_take(&rest)
			if count < 3 || !ok {
				return .Bad_Text
			}
			positions[position_count] = numbers
			position_count += 1
		case "vt":
			numbers, count, ok := numbers_take(&rest)
			if count < 1 || !ok {
				return .Bad_Text
			}
			uvs[uv_count] = {numbers.x, 1 - numbers.y} // they begin at the lower left there
			uv_count += 1
		case "vn":
			numbers, count, ok := numbers_take(&rest)
			if count < 3 || !ok {
				return .Bad_Text
			}
			normals[normal_count] = numbers
			normal_count += 1
		case "f":
			first, before: Obj_Corner
			for i := 0; ; i += 1 {
				word := word_take(&rest)
				if len(word) == 0 {
					break
				}
				// A number can point forward, to what the file has further down. That is checked at the end.
				corner := corner_read(word, {position_count, uv_count, normal_count}) or_return
				if i == 0 {
					first = corner
				}
				if i >= 2 {
					faces[face_count] = {{first, before, corner}, i32(material)}
					face_count += 1
				}
				before = corner
			}
		case "usemtl":
			material = 0
			name := name_of(rest)
			for &m, i in materials[1:material_count] {
				if string(m.name[:m.name_count]) == name {
					material = i + 1
				}
			}
		case "mtllib":
			// Some programs name the same one for each object.
			name, is_known := name_of(rest), false
			for other in lists[:list_count] {
				is_known ||= other == name
			}
			if b.fetch != nil && !is_known {
				if list_count == len(lists) {
					b.model.textures_lost += 1
					continue
				}
				lists[list_count] = name
				list_count += 1
				list := b.fetch(b.user_ptr, name)
				if len(list) == 0 {
					b.model.textures_lost += 1
				}
				mtl_read(list, materials, &material_count) or_return
			}
		}
	}
	for &face in faces[:face_count] {
		for corner in face.corners {
			if int(corner.position) >= position_count || int(corner.uv) >= uv_count || int(corner.normal) >= normal_count {
				return .Bad_Index
			}
		}
	}

	smooth := work_make(b, Vec3, position_count) or_return
	for &face in faces[:face_count] {
		n := face_across(positions, &face)
		for corner in face.corners {
			smooth[corner.position] += n
		}
	}

	// All of one material after another
	for &m, number in materials[:material_count] {
		b.part = {material = m.material, blends = m.material.color.w < 0.999, two_sided = true}
		used := false
		for &face, face_number in faces[:face_count] {
			if int(face.material) != number {
				continue
			}
			if !used {
				used = true
				if m.picture_count > 0 {
					m.texture = obj_picture(b, materials[:number], &m)
					b.part.texture = m.texture
				}
			}
			build_room(b) or_return
			across := unit(face_across(positions, &face))
			for corner in face.corners {
				key := transmute([3]i32)corner
				normal: Vec3
				if corner.normal >= 0 {
					normal = normals[corner.normal]
				} else {
					// Without normals an edge is round if its sides are nearly in one plane, and else sharp. Our choice: 45 degrees
					normal = unit(smooth[corner.position])
					if dot3(normal, across) < 0.707 {
						normal = across
						key.z = -2 - i32(face_number)
					}
				}
				slot := build_find(b, key)
				if slot.number == 0 {
					uv := uvs[corner.uv] if corner.uv >= 0 else Vec2{}
					build_vertex(b, slot, key, {positions[corner.position], normal, uv, WHITE})
				}
				build_index(b, slot)
			}
		}
		build_flush(b) or_return
	}
	return .None
}

// Upright on a face, and as long as twice its area, so that larger faces count for more
@(private)
face_across :: proc "contextless" (positions: []Vec3, face: ^Obj_Face) -> Vec3 {
	a := positions[face.corners[0].position]
	return math.cross(positions[face.corners[1].position] - a, positions[face.corners[2].position] - a)
}

@(private)
name_of :: proc "contextless" (rest: []u8) -> string {
	rest := rest
	for len(rest) > 0 && is_blank(rest[0]) {
		rest = rest[1:]
	}
	return string(rest[:min(len(rest), NAME_MOST)])
}

// v, v/vt, v//vn or v/vt/vn. They count from 1, or from the last one so far backwards, as -1.
@(private)
corner_read :: proc "contextless" (word: []u8, so_far: [3]int) -> (corner: Obj_Corner, error: Load_Error) {
	numbers := [3]i32{-1, -1, -1}
	at := 0
	for i in 0 ..< 3 {
		below := at < len(word) && word[at] == '-'
		if below {
			at += 1
		}
		value, digits := 0, 0
		for at < len(word) && word[at] >= '0' && word[at] <= '9' {
			value = min(value * 10 + int(word[at] - '0'), 1 << 30)
			at += 1
			digits += 1
		}
		if digits > 0 {
			value = so_far[i] - value if below else value - 1
			if value < 0 {
				return {}, .Bad_Index
			}
			numbers[i] = i32(value)
		} else if i == 0 || below {
			return {}, .Bad_Text
		}
		if at == len(word) {
			break
		}
		if word[at] != '/' || i == 2 {
			return {}, .Bad_Text
		}
		at += 1
	}
	return transmute(Obj_Corner)numbers, .None
}

@(private)
mtl_read :: proc "contextless" (file: []u8, materials: []Obj_Material, count: ^int) -> Load_Error {
	lines := Lines{text = file}
	now: ^Obj_Material
	for line in line_next(&lines) {
		rest := line
		word := string(word_take(&rest))
		if word == "newmtl" {
			if count^ == len(materials) {
				return .None
			}
			now = &materials[count^]
			count^ += 1
			now^ = {material = MATERIAL}
			now.name_count = copy(now.name[:], name_of(rest))
			continue
		}
		if now == nil {
			continue
		}
		m := &now.material
		switch word {
		case "map_Kd": // options such as -s come first, and the name is the last word
			name := word_take(&rest)
			for next := word_take(&rest); len(next) > 0; next = word_take(&rest) {
				name = next
			}
			now.picture_count = copy(now.picture[:], name)
			continue
		case "Kd", "Ks", "Ke":
			// A color can also be a file with a spectrum, or in the units of the CIE. Neither is known here.
			after := rest
			if kind := string(word_take(&after)); kind == "spectral" || kind == "xyz" {
				continue
			}
		case "d":
			if after := rest; string(word_take(&after)) == "-halo" { // it is more opaque at its rim, which is left out
				rest = after
			}
		case "Ns", "Pr", "Pm", "Tr":
		case: continue
		}
		numbers, given, ok := numbers_take(&rest)
		if given == 0 || !ok {
			return .Bad_Text
		}
		if given < 3 {
			numbers.yz = numbers.x
		}
		switch word {
		case "Kd": m.color.xyz = {clamp01(numbers.x), clamp01(numbers.y), clamp01(numbers.z)}
		case "Ks": m.specular = clamp01(max(numbers.x, numbers.y, numbers.z))
		case "Ke": m.emission = {clamp01(numbers.x), clamp01(numbers.y), clamp01(numbers.z)}
		case "Ns": m.roughness = clamp(root(2 / (max(numbers.x, 0) + 2)), 0.05, 1) // as sharp as that exponent, by and large
		case "Pr": m.roughness = clamp01(numbers.x)
		case "Pm": m.metallic = clamp01(numbers.x)
		case "d":  m.color.w = clamp01(numbers.x)
		case "Tr": m.color.w = 1 - clamp01(numbers.x)
		}
	}
	return .None
}

// A picture that several materials have is only loaded once.
@(private)
obj_picture :: proc "contextless" (b: ^Build, before: []Obj_Material, m: ^Obj_Material) -> Texture {
	name := string(m.picture[:m.picture_count])
	for &other in before {
		if other.texture != 0 && strings.equal_fold(string(other.picture[:other.picture_count]), name) {
			return other.texture
		}
	}
	temp := dsa.arena_temp_begin(b.arena)
	defer dsa.arena_temp_end(temp)
	file := b.fetch(b.user_ptr, name) if b.fetch != nil else nil
	if len(file) == 0 {
		b.model.textures_lost += 1
		return 0
	}
	return picture_load(b, file)
}
