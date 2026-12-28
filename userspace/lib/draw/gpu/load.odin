#+vet !unused-procedures
package gpu

import "base:intrinsics"
import "lib:draw/image"
import "lib:dsa"
import "lib:math"

/*
Models from files: OBJ with its materials, and binary glTF. A file can have anything in it, so nothing is used before it was
checked: a number, an index, or how far something reaches. What is left is put together by material in parts of up to
VERTICES_MOST vertices, as that is how it is drawn.
*/

PARTS_MOST     :: 200 // our choice, as is the next: BUFFERS_MOST has room for two buffers for each part
MATERIALS_MOST :: 64

Load_Error :: enum u8 {
	None,
	Unknown_Kind,
	Truncated,
	Bad_Text, // the JSON, a line of an OBJ, or a number
	Bad_Index, // something points to what is not there
	Bad_Range, // a part of the file that reaches beyond its end
	Unsupported, // it needs an extension, a second file, or a way to store numbers that is not known here
	Too_Large,
	Empty, // no triangle
}

load_error_text :: proc "contextless" (error: Load_Error) -> string {
	@(static, rodata) texts := [Load_Error]string {
		.None         = "",
		.Unknown_Kind = "Not an OBJ or GLB file",
		.Truncated    = "The file breaks off",
		.Bad_Text     = "The file is damaged: a line, a number or its JSON makes no sense",
		.Bad_Index    = "The file is damaged: it points to something that is not there",
		.Bad_Range    = "The file is damaged: a part of it reaches beyond its end",
		.Unsupported  = "The file needs an extension or a second file, which is not supported",
		.Too_Large    = "The model is too large",
		.Empty        = "The file has no triangles",
	}
	return texts[error]
}

Part :: struct {
	vertices, indices: Buffer,
	material:          Material,
	texture:           Texture, // 0: none
	blends:            bool, // it can be seen through
	two_sided:         bool,
}

Model :: struct {
	parts:         [PARTS_MOST]Part,
	part_count:    int,
	low, high:     Vec3, // the box around it
	vertices:      int,
	triangles:     int,
	textures_lost: int, // that are missing, damaged, or of an unknown kind. A list of materials that is missing counts as one
}

// Finds a file next to the model: a list of materials, or a picture. It is only used up to the next call.
Fetch :: proc "contextless" (user_ptr: rawptr, name: string) -> []u8

/*
Reads a model into buffers and textures of the context. `work` is memory that is free again afterwards; how much it takes
depends on the file, some 8 MiB at least. The file is written to while pictures in it are decoded. If it fails, what was
made of it is given back.
*/
model_load :: proc "contextless" (c: ^Context, model: ^Model, file: []u8, work: []u8, fetch: Fetch = nil, user_ptr: rawptr = nil) -> (error: Load_Error) {
	before := mark(c)
	intrinsics.mem_zero(model, size_of(Model))
	model.low, model.high = max(f32), min(f32)
	arena := dsa.Arena{memory = work}
	b := (^Build)(raw_data(dsa.arena_push(&arena, size_of(Build), 16)))
	if b == nil {
		return .Too_Large
	}
	b.c, b.model, b.arena, b.fetch, b.user_ptr = c, model, &arena, fetch, user_ptr
	defer b.arena = nil
	if is_glb(file) {
		error = glb_read(b, file)
	} else if is_text(file) {
		error = obj_read(b, file)
	} else {
		error = .Unknown_Kind
	}
	if error == .None && model.part_count == 0 {
		error = .Empty
	}
	if error != .None {
		release(c, before)
		model.part_count = 0
	}
	return
}

@(private)
is_text :: proc "contextless" (file: []u8) -> bool {
	for b in file[:min(len(file), 512)] {
		if b < 9 || b > 13 && b < 32 && b != 27 {
			return false
		}
	}
	return len(file) > 0
}

@(private)
SLOTS :: VERTICES_MOST * 2
@(private)
BUILD_INDICES :: 3 * 131072 // our choice: twice as many triangles as vertices is usual

@(private)
Vertex_Slot :: struct {
	key:    [3]i32,
	number: u32, // of the vertex, plus 1. 0: the slot is free
}

@(private)
Build :: struct {
	c:            ^Context,
	model:        ^Model,
	arena:        ^dsa.Arena,
	fetch:        Fetch,
	user_ptr:     rawptr,
	part:         Part, // that the vertices so far belong to
	vertices:     [VERTICES_MOST]Vertex,
	indices:      [BUILD_INDICES]u32,
	slots:        [SLOTS]Vertex_Slot, // to find a vertex that is there already
	vertex_count: int,
	index_count:  int,
}

@(private)
work_make :: proc "contextless" (b: ^Build, $T: typeid, count: int) -> ([]T, Load_Error) {
	if count == 0 {
		return nil, .None
	}
	if count < 0 || count > len(b.arena.memory) / size_of(T) {
		return nil, .Too_Large
	}
	block := dsa.arena_push(b.arena, count * size_of(T), 16)
	if block == nil {
		return nil, .Too_Large
	}
	return ([^]T)(raw_data(block))[:count], .None
}

// Before the three corners of a triangle are added: they have to be in one part.
@(private)
build_room :: proc "contextless" (b: ^Build) -> Load_Error {
	if b.vertex_count + 3 > VERTICES_MOST || b.index_count + 3 > BUILD_INDICES {
		return build_flush(b)
	}
	return .None
}

// The slot of a vertex by what makes it different from others. If its number is 0 it is new, and build_vertex comes next.
// Open addressing, with linear probing. The table is never more than half full.
@(private)
build_find :: proc "contextless" (b: ^Build, key: [3]i32) -> ^Vertex_Slot {
	hash := (u64(u32(key.x)) << 32 | u64(u32(key.y))) * 0x9E37_79B9_7F4A_7C15 ~ u64(u32(key.z)) * 0xC2B2_AE3D_27D4_EB4F // odd, so that no bit is lost
	hash ~= hash >> 32
	for at := hash % SLOTS; ; at = (at + 1) % SLOTS {
		slot := &b.slots[at]
		if slot.number == 0 || slot.key == key {
			return slot
		}
	}
}

@(private)
build_vertex :: proc "contextless" (b: ^Build, slot: ^Vertex_Slot, key: [3]i32, v: Vertex) {
	b.vertices[b.vertex_count] = v
	b.vertex_count += 1
	slot^ = {key, u32(b.vertex_count)}
}

@(private)
build_index :: proc "contextless" (b: ^Build, slot: ^Vertex_Slot) {
	b.indices[b.index_count] = slot.number - 1
	b.index_count += 1
}

// Makes a part of what there is.
@(private)
build_flush :: proc "contextless" (b: ^Build) -> Load_Error {
	if b.index_count == 0 {
		return .None
	}
	m := b.model
	if m.part_count == PARTS_MOST {
		return .Too_Large
	}
	part := b.part
	error: Error
	if part.vertices, error = buffer_make(b.c, b.vertices[:b.vertex_count]); error != .None {
		return .Too_Large
	}
	if part.indices, error = buffer_make(b.c, b.indices[:b.index_count]); error != .None {
		return .Too_Large
	}
	slot := buffer_find(b.c, part.vertices, .Vertex)
	m.low, m.high = math.min_each(m.low, slot.low), math.max_each(m.high, slot.high)
	m.parts[m.part_count] = part
	m.part_count += 1
	m.vertices += b.vertex_count
	m.triangles += b.index_count / 3
	b.vertex_count, b.index_count = 0, 0
	intrinsics.mem_zero(&b.slots, size_of(b.slots))
	return .None
}

// Decodes a PNG or JPEG, which it writes to, and makes a texture of it. 0 if that does not work: the model is drawn without.
@(private)
picture_load :: proc "contextless" (b: ^Build, file: []u8, wrap := Wrap.Repeat, filter := Filter.Bilinear) -> (texture: Texture) {
	temp := dsa.arena_temp_begin(b.arena)
	defer dsa.arena_temp_end(temp)
	defer if texture == 0 {
		b.model.textures_lost += 1
	}
	picture: image.Picture
	wrong: image.Error
	is_png := image.is_png(file)
	if is_png {
		picture, wrong = image.png_header(file)
	} else {
		picture, wrong = image.jpeg_header(file)
	}
	if wrong != .None {
		return
	}
	count := picture.width * picture.height
	pixels, no_pixels := work_make(b, u32, count)
	parts, no_parts := work_make(b, u8, count * 3)
	if no_pixels != .None || no_parts != .None {
		return
	}
	picture.pixels = raw_data(parts)
	if is_png {
		if image.png_is_clear(file) {
			alpha, no_alpha := work_make(b, u8, count)
			if no_alpha != .None {
				return
			}
			picture.alpha = raw_data(alpha)
		}
		decoder, no_decoder := work_make(b, image.Decoder, 1)
		if no_decoder != .None {
			return
		}
		image.png_decode(raw_data(decoder), &picture, file, 0)
	} else {
		decoder, no_decoder := work_make(b, image.Jpeg_Decoder, 1)
		if no_decoder != .None {
			return
		}
		image.jpeg_decode(raw_data(decoder), &picture, file)
	}
	if picture.rows == 0 {
		return
	}
	for &pixel, i in pixels {
		rgb := picture.pixels[i * 3:]
		alpha := u32(picture.alpha[i]) if picture.alpha != nil else 255
		pixel = alpha << 24 | u32(rgb[0]) << 16 | u32(rgb[1]) << 8 | u32(rgb[2])
	}
	texture, _ = texture_make(b.c, picture.width, picture.height, pixels, filter, wrap)
	return
}

// A decimal number at the start of a text, and how many characters it has: 0 if there is none. All that a digit too many
// can do is to be ignored.
@(private)
decimal_read :: proc "contextless" (text: []u8) -> (value: f64, length: int) {
	at := 0
	below := len(text) > 0 && text[0] == '-'
	if len(text) > 0 && (text[0] == '-' || text[0] == '+') {
		at = 1
	}
	digits: u64
	exponent, count := 0, 0
	behind_point := false
	for ; at < len(text); at += 1 {
		if text[at] == '.' && !behind_point {
			behind_point = true
			continue
		}
		if text[at] < '0' || text[at] > '9' {
			break
		}
		count += 1
		if digits < 1 << 59 {
			digits = digits * 10 + u64(text[at] - '0')
			exponent -= 1 if behind_point else 0
		} else {
			exponent += 0 if behind_point else 1
		}
	}
	if count == 0 {
		return 0, 0
	}
	if at < len(text) && (text[at] == 'e' || text[at] == 'E') {
		end := at + 1
		down := end < len(text) && text[end] == '-'
		if end < len(text) && (text[end] == '-' || text[end] == '+') {
			end += 1
		}
		if end < len(text) && text[end] >= '0' && text[end] <= '9' {
			by := 0
			for ; end < len(text) && text[end] >= '0' && text[end] <= '9'; end += 1 {
				by = min(by * 10 + int(text[end] - '0'), 1000)
			}
			exponent += -by if down else by
			at = end
		}
	}
	number := f64(digits)
	for ; exponent > 0 && number < 1e40; exponent -= 1 {
		number *= 10
	}
	for ; exponent < 0 && number > 1e-60; exponent += 1 {
		number /= 10
	}
	if digits == 0 {
		number = 0
	}
	return -number if below else number, at
}

@(private)
float_read :: proc "contextless" (text: []u8) -> (value: f32, length: int) {
	number: f64
	number, length = decimal_read(text)
	return f32(clamp(number, -1e38, 1e38)), length
}
