package gpu

import "base:intrinsics"
import "lib:dsa"
import "lib:encoding/json"
import "lib:math"

/*
Binary glTF 2.0: https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html, where the section numbers are from. All of it has
to be in the one file. What stands still is read, that is meshes, where they are, and their materials with the texture of
the color. Animations, skins, cameras and lights are passed over.
*/

@(private)
GLB_MAGIC :: 0x46546C67 // 4.4.2
@(private)
CHUNK_JSON :: 0x4E4F534A // 4.4.3
@(private)
CHUNK_BIN :: 0x004E4942

@(private)
is_glb :: proc "contextless" (file: []u8) -> bool {
	return len(file) >= 4 && word_at(file, 0) == GLB_MAGIC
}

@(private)
word_at :: #force_inline proc "contextless" (bytes: []u8, at: int) -> u32 {
	return intrinsics.unaligned_load((^u32)(raw_data(bytes[at:][:4])))
}

@(private)
Glb :: struct {
	b:         ^Build,
	bin:       []u8,
	root:      json.Value,
	views:     []View,
	accessors: []Accessor,
	nodes:     []Gltf_Node,
	meshes:    []json.Value,
	materials: []Gltf_Material,
	material_count: int, // in the file, which can have more than we take
	textures:  json.Value,
	images:    json.Value,
	draws:     []Gltf_Draw,
	draw_count: int,
}

@(private)
View :: struct {
	bytes:  []u8,
	stride: int, // 0: one right behind the other
}

@(private)
Accessor :: struct {
	bytes:         []u8, // from the first number to the last
	stride, count: int,
	component:     Component,
	width:         int, // numbers in each
	normalized:    bool,
	wrong:         Load_Error, // which only counts if something uses it
}

// 3.6.2.2
@(private)
Component :: enum u16 {
	I8 = 5120,
	U8,
	I16,
	U16,
	U32 = 5125,
	F32,
}

@(private)
Gltf_Node :: struct {
	value: json.Value,
	seen:  bool, // each has one parent at most, so whoever comes by again goes in a circle
}

@(private)
Gltf_Material :: struct {
	using part: Part,
	image:      int, // -1: none
	file:       []u8, // the bytes of that, if they are here
	wrap:       Wrap,
	filter:     Filter,
}

// One primitive of a mesh, at one node
@(private)
Gltf_Draw :: struct {
	place:                             Mat4,
	positions, normals, uvs, colors:   int, // accessors, or -1
	indices:                           int, // the same
	material:                          int,
	mode:                              int,
	count:                             int, // of corners
}

@(private)
glb_read :: proc "contextless" (b: ^Build, whole: []u8) -> Load_Error {
	file := whole
	if len(file) < 20 {
		return .Truncated
	}
	length := int(word_at(file, 8))
	if word_at(file, 4) != 2 {
		return .Unsupported
	}
	if length > len(file) || length < 20 {
		return .Truncated
	}
	file = file[:length]
	g := &(work_make(b, Glb, 1) or_return)[0]
	g.b = b
	text: []u8
	for at := 12; at + 8 <= length; {
		size, type := int(word_at(file, at)), word_at(file, at + 4)
		at += 8
		if size > length - at {
			return .Truncated
		}
		switch type {
		case CHUNK_JSON:
			if text == nil {
				text = file[at:][:size]
			}
		case CHUNK_BIN:
			if g.bin == nil {
				g.bin = file[at:][:size]
			}
		}
		at += (size + 3) &~ 3
	}
	ok: bool
	if g.root, ok = json.parse(text); !ok || g.root.kind != .Object {
		return .Bad_Text
	}
	extensions := json.iterator(member(g.root, "extensionsRequired")) // 3.12
	for _, name in json.next(&extensions) {
		// The first is only about numbers that are read here anyway, and without the others it only looks a little different.
		if !json.text_is(name, "KHR_mesh_quantization") && !json.text_is(name, "KHR_materials_unlit") && !json.text_is(name, "KHR_materials_emissive_strength") {
			return .Unsupported
		}
	}
	views_read(g) or_return
	accessors_read(g) or_return
	g.textures, g.images = member(g.root, "textures"), member(g.root, "images")
	materials_read(g) or_return

	// Finding one of these in the text goes through all in front of it, so it is done once for each.
	meshes := member(g.root, "meshes")
	g.meshes = work_make(b, json.Value, items_count(meshes)) or_return
	each_mesh := json.iterator(meshes)
	for &mesh in g.meshes {
		_, mesh, _ = json.next(&each_mesh)
	}
	nodes := member(g.root, "nodes")
	g.nodes = work_make(b, Gltf_Node, items_count(nodes)) or_return
	each := json.iterator(nodes)
	for &node in g.nodes {
		_, node.value, _ = json.next(&each)
	}
	// As many as fit in what is left, but for what pictures need later: the nodes tell only later how many there are.
	g.draws = work_make(b, Gltf_Draw, min(4096, (len(b.arena.memory) - b.arena.used) / 4 / size_of(Gltf_Draw))) or_return
	scenes := member(g.root, "scenes")
	if scenes.kind == .Array && len(g.nodes) > 0 {
		number := number_of(member(g.root, "scene"), 0) or_return
		roots := member(item_at(scenes, number), "nodes")
		nodes_walk(g, roots) or_return
	} else if len(g.nodes) == 0 {
		for i in 0 ..< len(g.meshes) {
			mesh_read(g, i, Mat4(1)) or_return
		}
	}

	// All of one material after another. Then the pictures, as decoding one writes to the file.
	parts_of: [MATERIALS_MOST + 1]int
	for &material, number in g.materials {
		b.part = material.part
		for &d in g.draws[:g.draw_count] {
			if d.material == number {
				draw_build(g, &d) or_return
			}
		}
		build_flush(b) or_return
		parts_of[number] = b.model.part_count
	}
	for &material in g.materials {
		view := number_of(member(item_at(g.images, material.image), "bufferView"), -1) or_return
		if material.image >= 0 && view >= 0 && view < len(g.views) {
			material.file = g.views[view].bytes
		}
	}
	first := 0
	for &material, number in g.materials {
		if material.image >= 0 && parts_of[number] > first {
			texture: Texture
			for &other in g.materials[:number] {
				if other.image == material.image && other.wrap == material.wrap && other.filter == material.filter && other.texture != 0 {
					texture = other.texture
				}
			}
			if texture == 0 {
				texture = image_load(g, &material) or_return
			}
			material.texture = texture
			for &part in b.model.parts[first:parts_of[number]] {
				part.texture = texture
			}
		}
		first = parts_of[number]
	}
	return .None
}

// -- JSON --

@(private)
member :: proc "contextless" (v: json.Value, name: string) -> json.Value {
	if v.kind != .Object {
		return {}
	}
	each := json.iterator(v)
	for key, value in json.next(&each) {
		if json.text_is(key, name) {
			return value
		}
	}
	return {}
}

@(private)
item_at :: proc "contextless" (v: json.Value, index: int) -> json.Value {
	if v.kind != .Array || index < 0 {
		return {}
	}
	each := json.iterator(v)
	i := 0
	for _, value in json.next(&each) {
		if i == index {
			return value
		}
		i += 1
	}
	return {}
}

@(private)
items_count :: proc "contextless" (v: json.Value) -> (count: int) {
	if v.kind != .Array {
		return
	}
	each := json.iterator(v)
	for _ in json.next(&each) {
		count += 1
	}
	return
}

// A whole number, or `missing` if there is nothing. 3.0 and 3e0 are whole too: 2.7
@(private)
number_of :: proc "contextless" (v: json.Value, missing: int) -> (number: int, error: Load_Error) {
	if v.kind == .None {
		return missing, .None
	}
	if v.kind != .Number {
		return 0, .Bad_Text
	}
	value, length := decimal_read(v.text)
	if length != len(v.text) || value < 0 {
		return 0, .Bad_Text
	}
	if value >= 1 << 53 { // no file has so much of anything, and beyond it an f64 no longer has all whole numbers
		return 0, .Bad_Range
	}
	return int(value), .None if value == f64(int(value)) else .Bad_Text
}

// The same for one that need not be whole
@(private)
float_of :: proc "contextless" (v: json.Value, missing: f32) -> (number: f32, error: Load_Error) {
	if v.kind == .None {
		return missing, .None
	}
	if v.kind != .Number {
		return 0, .Bad_Text
	}
	length: int
	number, length = float_read(v.text)
	return number, .None if length == len(v.text) && abs(number) < SANE_MOST else .Bad_Text
}

// Fills `to` from an array that has as many. Without an array it stays as it is.
@(private)
floats_of :: proc "contextless" (v: json.Value, to: []f32) -> Load_Error {
	if v.kind == .None {
		return .None
	}
	if items_count(v) != len(to) {
		return .Bad_Text
	}
	each := json.iterator(v)
	for &number in to {
		_, value, _ := json.next(&each)
		number = float_of(value, 0) or_return
	}
	return .None
}

// -- Numbers in the binary part. 3.6 --

@(private)
views_read :: proc "contextless" (g: ^Glb) -> Load_Error {
	list := member(g.root, "bufferViews")
	g.views = work_make(g.b, View, items_count(list)) or_return
	first := item_at(member(g.root, "buffers"), 0)
	inside := member(first, "uri").kind == .None // 3.6.1.2: only the first buffer can be in this file
	each := json.iterator(list)
	for &view in g.views {
		_, value, _ := json.next(&each)
		buffer := number_of(member(value, "buffer"), -1) or_return
		if buffer != 0 || !inside {
			continue // without bytes, which is found out by whoever uses it
		}
		start := number_of(member(value, "byteOffset"), 0) or_return
		size := number_of(member(value, "byteLength"), 0) or_return
		if start > len(g.bin) || size > len(g.bin) - start {
			return .Bad_Range
		}
		view.bytes = g.bin[start:][:size]
		view.stride = number_of(member(value, "byteStride"), 0) or_return
		if view.stride > 252 { // 5.11.4
			return .Bad_Range
		}
	}
	return .None
}

@(private)
accessors_read :: proc "contextless" (g: ^Glb) -> Load_Error {
	list := member(g.root, "accessors")
	g.accessors = work_make(g.b, Accessor, items_count(list)) or_return
	each := json.iterator(list)
	for &a in g.accessors {
		_, value, _ := json.next(&each)
		a.wrong = accessor_read(g, &a, value)
	}
	return .None
}

@(private)
accessor_read :: proc "contextless" (g: ^Glb, a: ^Accessor, value: json.Value) -> Load_Error {
	view := number_of(member(value, "bufferView"), -1) or_return
	if view < 0 || member(value, "sparse").kind != .None { // 3.6.2.3
		return .Unsupported
	}
	if view >= len(g.views) {
		return .Bad_Index
	}
	size: int
	component := number_of(member(value, "componentType"), 0) or_return
	switch component {
	case 5120: a.component, size = .I8, 1
	case 5121: a.component, size = .U8, 1
	case 5122: a.component, size = .I16, 2
	case 5123: a.component, size = .U16, 2
	case 5125: a.component, size = .U32, 4
	case 5126: a.component, size = .F32, 4
	case:      return .Unsupported
	}
	type := member(value, "type")
	switch {
	case json.text_is(type, "SCALAR"): a.width = 1
	case json.text_is(type, "VEC2"):   a.width = 2
	case json.text_is(type, "VEC3"):   a.width = 3
	case json.text_is(type, "VEC4"):   a.width = 4
	case:                              return .Unsupported
	}
	a.normalized = member(value, "normalized").kind == .True
	bytes := g.views[view].bytes
	if bytes == nil {
		return .Unsupported
	}
	a.count = number_of(member(value, "count"), 0) or_return
	start := number_of(member(value, "byteOffset"), 0) or_return
	whole := size * a.width
	a.stride = max(g.views[view].stride, whole) if g.views[view].stride > 0 else whole
	// 3.6.2.4. No product can become too large, as nothing is longer than the file.
	if a.count < 1 || a.count > len(bytes) || start > len(bytes) || a.stride * (a.count - 1) + whole > len(bytes) - start {
		return .Bad_Range
	}
	a.bytes = bytes[start:][:a.stride * (a.count - 1) + whole]
	return .None
}

@(private)
accessor_find :: proc "contextless" (g: ^Glb, index, width_least, width_most: int) -> (a: ^Accessor, error: Load_Error) {
	if index < 0 || index >= len(g.accessors) {
		return nil, .Bad_Index
	}
	a = &g.accessors[index]
	if a.wrong != .None {
		return nil, a.wrong
	}
	return a, .None if a.width >= width_least && a.width <= width_most else .Unsupported
}

// `index` is below its count. 3.6.2.2: none may be infinite, or no number at all.
@(private)
accessor_floats :: proc "contextless" (a: ^Accessor, index: int, to: []f32) -> Load_Error {
	bytes := a.bytes[index * a.stride:]
	for &number, i in to[:min(len(to), a.width)] {
		value: f32
		// 3.6.2.2 for those that are normalized
		switch a.component {
		case .F32: value = transmute(f32)word_at(bytes, i * 4)
		case .U32: value = f32(word_at(bytes, i * 4))
		case .U8:  value = f32(bytes[i]) / (255 if a.normalized else 1)
		case .I8:
			value = f32(i8(bytes[i]))
			value = max(value / 127, -1) if a.normalized else value
		case .U16: value = f32(u16(bytes[i * 2]) | u16(bytes[i * 2 + 1]) << 8) / (65535 if a.normalized else 1)
		case .I16:
			value = f32(i16(u16(bytes[i * 2]) | u16(bytes[i * 2 + 1]) << 8))
			value = max(value / 32767, -1) if a.normalized else value
		}
		if !(abs(value) < SANE_MOST) {
			return .Bad_Text
		}
		number = value
	}
	return .None
}

@(private)
accessor_index :: proc "contextless" (a: ^Accessor, index: int) -> int {
	bytes := a.bytes[index * a.stride:]
	#partial switch a.component {
	case .U8:  return int(bytes[0])
	case .U16: return int(bytes[0]) | int(bytes[1]) << 8
	case .U32: return int(word_at(bytes, 0))
	}
	return max(int)
}

// -- Nodes and meshes --

// Goes down from these nodes, with a stack of its own: a file could be deeper than ours.
@(private)
nodes_walk :: proc "contextless" (g: ^Glb, roots: json.Value) -> Load_Error {
	Waiting :: struct {
		node:  int,
		place: Mat4, // of its parent
	}
	stack := work_make(g.b, Waiting, len(g.nodes)) or_return
	count := 0
	push :: proc "contextless" (g: ^Glb, stack: []Waiting, count: ^int, list: json.Value, place: Mat4) -> Load_Error {
		if list.kind != .Array {
			return .None
		}
		each := json.iterator(list)
		for _, value in json.next(&each) {
			number := number_of(value, -1) or_return
			if number < 0 || number >= len(g.nodes) || g.nodes[number].seen {
				return .Bad_Index
			}
			g.nodes[number].seen = true // so none is in the stack twice, and it has room for all
			stack[count^] = {number, place}
			count^ += 1
		}
		return .None
	}
	push(g, stack, &count, roots, Mat4(1)) or_return
	for count > 0 {
		count -= 1
		now := stack[count]
		node := g.nodes[now.node].value
		own := node_place(node) or_return
		place := now.place * own
		if mesh := number_of(member(node, "mesh"), -1) or_return; mesh >= 0 {
			mesh_read(g, mesh, place) or_return
		}
		push(g, stack, &count, member(node, "children"), place) or_return
	}
	return .None
}

// 3.5.3
@(private)
node_place :: proc "contextless" (node: json.Value) -> (place: Mat4, error: Load_Error) {
	if list := member(node, "matrix"); list.kind != .None {
		numbers: [16]f32
		floats_of(list, numbers[:]) or_return
		for i in 0 ..< 16 { // column by column
			place[i / 4][i % 4] = numbers[i]
		}
		return
	}
	move, turn, size := Vec3{}, Vec4{0, 0, 0, 1}, Vec3(1)
	floats_of(member(node, "translation"), move[:]) or_return
	floats_of(member(node, "rotation"), turn[:]) or_return
	floats_of(member(node, "scale"), size[:]) or_return
	return math.compose(move, quaternion(x = turn.x, y = turn.y, z = turn.z, w = turn.w), size), .None
}

// Notes what there is to draw of a mesh. 3.7.2
@(private)
mesh_read :: proc "contextless" (g: ^Glb, number: int, place: Mat4) -> Load_Error {
	if number < 0 || number >= len(g.meshes) || g.meshes[number].kind != .Object {
		return .Bad_Index
	}
	each := json.iterator(member(g.meshes[number], "primitives"))
	for _, primitive in json.next(&each) {
		d := Gltf_Draw{place = place}
		d.mode = number_of(member(primitive, "mode"), 4) or_return
		if d.mode < 4 || d.mode > 6 { // points and lines
			continue
		}
		attributes := member(primitive, "attributes")
		d.positions = number_of(member(attributes, "POSITION"), -1) or_return
		d.normals = number_of(member(attributes, "NORMAL"), -1) or_return
		d.uvs = number_of(member(attributes, "TEXCOORD_0"), -1) or_return
		d.colors = number_of(member(attributes, "COLOR_0"), -1) or_return
		d.indices = number_of(member(primitive, "indices"), -1) or_return
		material := number_of(member(primitive, "material"), -1) or_return
		if d.positions < 0 {
			continue
		}
		if material >= g.material_count {
			return .Bad_Index
		}
		d.material = material + 1 if material + 1 < len(g.materials) else 0 // 0 is for those without, and beyond our limit
		positions := accessor_find(g, d.positions, 3, 3) or_return
		d.count = positions.count
		if d.indices >= 0 {
			indices := accessor_find(g, d.indices, 1, 1) or_return
			d.count = indices.count
		}
		if g.draw_count == len(g.draws) {
			return .Too_Large
		}
		g.draws[g.draw_count] = d
		g.draw_count += 1
	}
	return .None
}

@(private)
draw_build :: proc "contextless" (g: ^Glb, d: ^Gltf_Draw) -> Load_Error {
	b := g.b
	positions := accessor_find(g, d.positions, 3, 3) or_return
	normals, uvs, colors, indices: ^Accessor
	if d.normals >= 0 {
		normals = accessor_find(g, d.normals, 3, 3) or_return
	}
	if d.uvs >= 0 {
		uvs = accessor_find(g, d.uvs, 2, 2) or_return
	}
	if d.colors >= 0 {
		colors = accessor_find(g, d.colors, 3, 4) or_return
	}
	if d.indices >= 0 {
		indices = accessor_find(g, d.indices, 1, 1) or_return
	}
	least := positions.count // 3.7.2.1: all have as many
	for a in ([3]^Accessor{normals, uvs, colors}) {
		if a != nil {
			least = min(least, a.count)
		}
	}
	turn := normal_matrix(d.place)
	mirrored := math.determinant(d.place) < 0 // 3.7.4: the front is on the other side then
	draw_number := i32((uintptr(d) - uintptr(raw_data(g.draws))) / size_of(Gltf_Draw))
	triangles := d.count / 3 if d.mode == 4 else d.count - 2
	for i in 0 ..< triangles {
		corners: [3]int
		switch d.mode {
		case 4: corners = {i * 3, i * 3 + 1, i * 3 + 2}
		case 5: corners = {i, i + 1 + i % 2, i + 2 - i % 2} // a strip
		case 6: corners = {0, i + 1, i + 2} // a fan
		}
		if mirrored {
			corners[1], corners[2] = corners[2], corners[1]
		}
		places: [3]Vec3
		for &corner, j in corners {
			if indices != nil {
				corner = accessor_index(indices, corner)
			}
			if corner >= least {
				return .Bad_Index
			}
			accessor_floats(positions, corner, places[j][:]) or_return
			places[j] = math.transform(d.place, places[j])
			if !is_sane(places[j]) {
				return .Too_Large
			}
		}
		flat: Vec3
		if normals == nil { // 3.7.2.1: then each triangle is flat
			flat = unit(math.cross(places[1] - places[0], places[2] - places[0]))
		}
		build_room(b) or_return
		for corner, j in corners {
			key := [3]i32{draw_number, i32(corner), i32(i) if normals == nil else -1}
			slot := build_find(b, key)
			if slot.number == 0 {
				v := Vertex{position = places[j], normal = flat, color = WHITE}
				if normals != nil {
					accessor_floats(normals, corner, v.normal[:]) or_return
					v.normal = (turn * Vec4{v.normal.x, v.normal.y, v.normal.z, 0}).xyz
				}
				if uvs != nil {
					accessor_floats(uvs, corner, v.uv[:]) or_return
				}
				if colors != nil {
					color := Vec4(1)
					accessor_floats(colors, corner, color[:]) or_return
					for &part, channel in v.color {
						// They are linear, but for how opaque it is
						part = u8(clamp01(root(max(color[channel], 0)) if channel < 3 else color[3]) * 255 + 0.5)
					}
				}
				build_vertex(b, slot, key, v)
			}
			build_index(b, slot)
		}
	}
	return .None
}

// -- Materials. 3.9 --

@(private)
materials_read :: proc "contextless" (g: ^Glb) -> Load_Error {
	list := member(g.root, "materials")
	g.material_count = items_count(list)
	g.materials = work_make(g.b, Gltf_Material, min(g.material_count, MATERIALS_MOST) + 1) or_return
	each := json.iterator(list)
	for &m, i in g.materials {
		m.material = MATERIAL
		m.material.metallic, m.material.roughness = 1, 1 // 5.22
		m.image = -1
		if i == 0 { // 3.9.6 says the same as the line above, but a model without materials looks better so
			m.material.metallic, m.material.roughness = 0, 0.6
			m.material.color = {0.75, 0.75, 0.75, 1}
			continue
		}
		_, value, _ := json.next(&each)
		surface := member(value, "pbrMetallicRoughness")
		color := Vec4(1)
		floats_of(member(surface, "baseColorFactor"), color[:]) or_return
		glows: Vec3
		floats_of(member(value, "emissiveFactor"), glows[:]) or_return
		for channel in 0 ..< 3 { // they are linear. See shade.odin
			m.material.color[channel] = root(clamp01(color[channel]))
			m.material.emission[channel] = root(clamp01(glows[channel]))
		}
		m.material.color.w = clamp01(color.w)
		metallic := float_of(member(surface, "metallicFactor"), 1) or_return
		roughness := float_of(member(surface, "roughnessFactor"), 1) or_return
		m.material.metallic, m.material.roughness = clamp01(metallic), clamp01(roughness)
		if member(surface, "metallicRoughnessTexture").kind == .Object {
			// Nothing here has two textures. What a file says besides is mostly 1 for both, and the texture has it less shiny.
			m.material.metallic *= 0.3
			m.material.roughness *= 0.6
		}
		m.two_sided = member(value, "doubleSided").kind == .True
		mode := member(value, "alphaMode")
		m.blends = json.text_is(mode, "BLEND")
		if json.text_is(mode, "MASK") {
			cutoff := float_of(member(value, "alphaCutoff"), 0.5) or_return
			m.material.alpha_edge = max(clamp01(cutoff), 0.004)
		}
		number := number_of(member(member(surface, "baseColorTexture"), "index"), -1) or_return
		texture := item_at(g.textures, number)
		if number >= 0 && texture.kind != .Object {
			return .Bad_Index
		}
		m.image = number_of(member(texture, "source"), -1) or_return
		number = number_of(member(texture, "sampler"), -1) or_return
		sampler := item_at(member(g.root, "samplers"), number)
		wrap := number_of(member(sampler, "wrapS"), 10497) or_return // 5.26
		filter := number_of(member(sampler, "magFilter"), 9729) or_return
		m.wrap = .Clamp if wrap == 33071 else .Repeat
		m.filter = .Nearest if filter == 9728 else .Bilinear
	}
	return .None
}

@(private)
bytes_overlap :: proc "contextless" (a, b: []u8) -> bool {
	first, second := uintptr(raw_data(a)), uintptr(raw_data(b))
	return first < second + uintptr(len(b)) && second < first + uintptr(len(a))
}

@(private)
image_load :: proc "contextless" (g: ^Glb, m: ^Gltf_Material) -> (texture: Texture, error: Load_Error) {
	if len(m.file) == 0 {
		g.b.model.textures_lost += 1
		return
	}
	// A decoder moves the parts of a PNG together where they are. The same bytes may be needed again: for another sampler,
	// or for another image, as nothing keeps two of them from having some in common.
	file := m.file
	temp := dsa.arena_temp_begin(g.b.arena)
	defer dsa.arena_temp_end(temp)
	for &other in g.materials {
		is_done := other.image == m.image && other.wrap == m.wrap && other.filter == m.filter // it gets the same texture
		if !is_done && bytes_overlap(other.file, m.file) {
			copied := work_make(g.b, u8, len(file)) or_return
			intrinsics.mem_copy_non_overlapping(raw_data(copied), raw_data(file), len(file))
			file = copied
			break
		}
	}
	return picture_load(g.b, file, m.wrap, m.filter), .None
}
