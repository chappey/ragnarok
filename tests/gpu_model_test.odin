package tests

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "lib:gpu"
import "lib:math"

// What lib:gpu makes of OBJ and GLB files, of good and of damaged ones

@(private="file")
CUBE :: `# a cube with everything that is allowed
mtllib cube.mtl
o Cube
v -1 -1 1
v 1.0 -1 1
v 1e0 1 1
v -1 +1.000 1
v -1 -1 -1
v 1 -1 -1
v 1 1 -1
v -1 1 -1
vt 0 0
vt 1 0
vt 1 1
vt 0 1
vn 0 0 1
usemtl red
f 1/1/1 2/2/1 3/3/1 4/4/1
f -3//-1 \
  -4//-1 -1//-1 -2//-1
usemtl plain
f 2 6 7 3
f 5 1 4 8
f 4 3 7 8
f 5 6 2 1
`

@(private="file")
CUBE_MATERIALS :: "newmtl red\nKd 0.8 0.1 0.1\nKs 0.5 0.5 0.5\nNs 98\nmap_Kd -s 1 1 1 none.png\nnewmtl plain\nKd 0.5\nd 0.5\n"

@(private="file")
cube_fetch :: proc "contextless" (user_ptr: rawptr, name: string) -> []u8 {
	@(static) file: [len(CUBE_MATERIALS)]u8
	if name != "cube.mtl" {
		return nil
	}
	copy(file[:], CUBE_MATERIALS)
	return file[:]
}

@(private="file")
Loader :: struct {
	c:      gpu.Context,
	memory: []u8,
	work:   []u8,
	model:  ^gpu.Model,
	mark:   gpu.Memory_Mark,
}

@(private="file")
loader_open :: proc(t: ^testing.T) -> ^Loader {
	l := new(Loader)
	l.memory = make([]u8, gpu.SOFT_BYTES + 16 << 20)
	testing.expect_value(t, gpu.open(&l.c, l.memory), gpu.Error.None)
	l.work = make([]u8, 16 << 20)
	l.model = new(gpu.Model)
	l.mark = gpu.mark(&l.c)
	return l
}

@(private="file")
loader_close :: proc(l: ^Loader) {
	delete(l.work)
	free(l.model)
	delete(l.memory)
	free(l)
}

// The file ends where its memory does, so that a read behind it is found.
@(private="file")
load :: proc(l: ^Loader, file: []u8, fetch: gpu.Fetch = nil) -> gpu.Load_Error {
	gpu.release(&l.c, l.mark)
	exact := make([]u8, len(file))
	defer delete(exact)
	copy(exact, file)
	return gpu.model_load(&l.c, l.model, exact, l.work, fetch)
}

@(test)
gpu_obj :: proc(t: ^testing.T) {
	l := loader_open(t)
	defer loader_close(l)
	testing.expect_value(t, load(l, transmute([]u8)string(CUBE), cube_fetch), gpu.Load_Error.None)
	m := l.model
	testing.expect_value(t, m.part_count, 2)
	testing.expect_value(t, m.triangles, 12)
	testing.expect_value(t, m.low, gpu.Vec3(-1))
	testing.expect_value(t, m.high, gpu.Vec3(1))
	testing.expect_value(t, m.textures_lost, 1)
	testing.expect(t, abs(m.parts[0].material.color.r - 0.8) < 1e-5 && !m.parts[0].blends)
	testing.expect(t, abs(m.parts[1].material.color.b - 0.5) < 1e-5 && m.parts[1].blends)

	Case :: struct {
		text:  string,
		error: gpu.Load_Error,
	}
	for c in ([]Case {
		{"", .Unknown_Kind},
		{"hello there", .Unknown_Kind},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\n", .Empty},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3", .None},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 4\n", .Bad_Index},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 -4\n", .Bad_Index},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 0 1 2\n", .Bad_Index},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1/1 2/1 3/1\n", .Bad_Index},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1//9 2//9 3//9\n", .Bad_Index},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 99999999999999999999999\n", .Bad_Index},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nf a b c\n", .Bad_Text},
		{"v 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n", .Bad_Text},
		{"v 0 0 1e99\nv 1 0 0\nv 0 1 0\nf 1 2 3\n", .Bad_Text},
		{"v 0 0 0.x\nv 1 0 0\nv 0 1 0\nf 1 2 3\n", .Bad_Text},
		{"v 0 0 nan\nv 1 0 0\nv 0 1 0\nf 1 2 3\n", .Bad_Text},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 -\nf 1 2 3\n", .Bad_Text},
		{"v 0 0 0\nv 1 0 0\nv 0 1 0\nvn 0 0 1-\nf 1 2 3\n", .Bad_Text},
		{"v 0 0 0 1.0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n", .None}, // the fourth is a weight
		{"f 1 2 3\nv 0 0 0\nv 1 0 0\nv 0 1 0\n", .None}, // it can point forward
	}) {
		testing.expectf(t, load(l, transmute([]u8)c.text) == c.error, "%q", c.text)
	}

	// More vertices than fit in one buffer
	text := strings.builder_make(context.temp_allocator)
	ROWS :: 280
	for y in 0 ..= ROWS {
		for x in 0 ..= ROWS {
			fmt.sbprintf(&text, "v %d %d %d\n", x, (x * y) % 7, y)
		}
	}
	for y in 0 ..< ROWS {
		for x in 0 ..< ROWS {
			a := y * (ROWS + 1) + x + 1
			fmt.sbprintf(&text, "f %d %d %d %d\n", a, a + ROWS + 1, a + ROWS + 2, a + 1)
		}
	}
	// It takes some 14 MiB. With less it has to be an error and not a crash.
	all := l.work
	l.work = all[:12 << 20]
	testing.expect_value(t, load(l, text.buf[:]), gpu.Load_Error.Too_Large)
	l.work = all
	testing.expect_value(t, load(l, text.buf[:]), gpu.Load_Error.None)
	testing.expect_value(t, l.model.triangles, ROWS * ROWS * 2)
	testing.expect(t, l.model.part_count >= 2)
}

// Some programs name the same file with materials in front of each object. Read each time, there was soon no room left
// for the materials of the next one.
@(test)
gpu_obj_reads_each_list_once :: proc(t: ^testing.T) {
	l := loader_open(t)
	defer loader_close(l)
	@(static) fetched: int
	fetched = 0
	text := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 200 {
		fmt.sbprintf(&text, "mtllib %s\nusemtl %s\nv %d 0 0\nv %d 1 0\nv %d 0 1\nf -3 -2 -1\n", "a.mtl" if i < 199 else "b.mtl", "red" if i < 199 else "blue", i, i, i)
	}
	error := load(l, text.buf[:], proc "contextless" (_: rawptr, name: string) -> []u8 {
		@(static) file: [32]u8
		fetched += 1
		return file[:copy(file[:], "newmtl red\nKd 1 0 0\n" if name == "a.mtl" else "newmtl blue\nKd 0 0 1\n")]
	})
	testing.expect_value(t, error, gpu.Load_Error.None)
	testing.expect_value(t, fetched, 2)
	testing.expect_value(t, l.model.part_count, 2)
	testing.expect_value(t, l.model.parts[1].material.color, gpu.Vec4{0, 0, 1, 1})
}

// One triangle, with a node that moves it, and a PNG of one red pixel
@(private="file")
glb_make :: proc(json: string, bin: []u8) -> []u8 {
	file := make([dynamic]u8, context.temp_allocator)
	word :: proc(file: ^[dynamic]u8, w: u32) {
		append(file, u8(w), u8(w >> 8), u8(w >> 16), u8(w >> 24))
	}
	json_size, bin_size := mem.align_forward_int(len(json), 4), mem.align_forward_int(len(bin), 4)
	word(&file, 0x46546C67)
	word(&file, 2)
	word(&file, u32(12 + 8 + json_size + 8 + bin_size))
	word(&file, u32(json_size))
	word(&file, 0x4E4F534A)
	append(&file, json)
	for _ in len(json) ..< json_size {
		append(&file, ' ')
	}
	word(&file, u32(bin_size))
	word(&file, 0x004E4942)
	append(&file, ..bin)
	for _ in len(bin) ..< bin_size {
		append(&file, 0)
	}
	return file[:]
}

@(private="file")
GLB_JSON :: `{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
"nodes":[{"translation":[10,0,0],"children":[1]},{"scale":[2,2,2],"rotation":[0,0,0.70710678,0.70710678],"mesh":0}],
"meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1,"material":0}]}],
"materials":[{"pbrMetallicRoughness":{"baseColorFactor":[0.25,1,1,1],"metallicFactor":0.5,"baseColorTexture":{"index":0}},"doubleSided":true}],
"textures":[{"source":0}],"images":[{"bufferView":2,"mimeType":"image/png"}],
"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"}],
"bufferViews":[{"buffer":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":6},{"buffer":0,"byteOffset":44,"byteLength":69}],
"buffers":[{"byteLength":113}]}`

@(private="file")
glb_bin :: proc() -> []u8 {
	bin := make([]u8, 113, context.temp_allocator)
	positions := [9]f32{0, 0, 0, 1, 0, 0, 0, 1, 0}
	copy(bin, mem.any_to_bytes(positions))
	copy(bin[36:], []u8{0, 0, 1, 0, 2, 0})
	png := unhex("89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de0000000c49444154789c63f8cfc0000003010100c9fe92ef0000000049454e44ae426082")
	copy(bin[44:], png)
	return bin
}

@(test)
gpu_glb :: proc(t: ^testing.T) {
	l := loader_open(t)
	defer loader_close(l)
	bin := glb_bin()
	good := glb_make(GLB_JSON, bin)
	testing.expect_value(t, load(l, good), gpu.Load_Error.None)
	m := l.model
	testing.expect_value(t, m.triangles, 1)
	testing.expect_value(t, m.textures_lost, 0)
	testing.expect(t, m.parts[0].texture != 0 && m.parts[0].two_sided)
	testing.expect(t, abs(m.parts[0].material.color.r - 0.5) < 1e-3) // the root, as the screen shows it
	testing.expect_value(t, m.parts[0].material.metallic, 0.5)
	// (1, 0, 0) turned by a quarter, twice as large, and moved
	testing.expect(t, math.is_close(m.low, gpu.Vec3{8, 0, 0}, 1e-4) && math.is_close(m.high, gpu.Vec3{10, 2, 0}, 1e-4))

	// The same picture with two samplers. A decoder writes to the file, so the second one needs a copy.
	two := string(GLB_JSON)
	for change in ([][2]string {
		{`"doubleSided":true}]`, `"doubleSided":true},{"pbrMetallicRoughness":{"baseColorTexture":{"index":1}}}]`},
		{`"textures":[{"source":0}]`, `"samplers":[{"wrapS":33071}],"textures":[{"source":0},{"source":0,"sampler":0}]`},
		{`"material":0}]`, `"material":0},{"attributes":{"POSITION":0},"indices":1,"material":1}]`},
	}) {
		two, _ = strings.replace(two, change[0], change[1], 1, context.temp_allocator)
	}
	testing.expect_value(t, load(l, glb_make(two, bin)), gpu.Load_Error.None)
	testing.expect_value(t, l.model.part_count, 2)
	testing.expect_value(t, l.model.textures_lost, 0)
	testing.expect(t, l.model.parts[0].texture != l.model.parts[1].texture && l.model.parts[1].texture != 0)

	// Two images in the same bytes, with a PNG of two parts, which decoding moves together
	split := unhex("89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de0000000549444154789c63f8cfef976d360000000749444154c00000030101008f27b0370000000049454e44ae426082")
	joined := make([]u8, 44 + len(split), context.temp_allocator)
	copy(joined, glb_bin()[:44])
	copy(joined[44:], split)
	for source in ([]string{"0", "1"}) { // the same image, and the other one
		twice := string(GLB_JSON)
		for change in ([][2]string {
			{`"doubleSided":true}]`, `"doubleSided":true},{"pbrMetallicRoughness":{"baseColorTexture":{"index":1}}}]`},
			{`"textures":[{"source":0}]`, fmt.tprintf(`"samplers":[{{"wrapS":33071}}],"textures":[{{"source":0}},{{"source":%s,"sampler":0}}]`, source)},
			{`"images":[`, `"images":[{"bufferView":2,"mimeType":"image/png"},`},
			{`"material":0}]`, `"material":0},{"attributes":{"POSITION":0},"indices":1,"material":1}]`},
			{`"byteLength":69`, fmt.tprintf(`"byteLength":%d`, len(split))},
			{`"byteLength":113`, fmt.tprintf(`"byteLength":%d`, len(joined))},
		}) {
			twice, _ = strings.replace(twice, change[0], change[1], 1, context.temp_allocator)
		}
		testing.expect_value(t, load(l, glb_make(twice, joined)), gpu.Load_Error.None)
		testing.expect_value(t, l.model.part_count, 2)
		testing.expect_value(t, l.model.textures_lost, 0)
	}

	Case :: struct {
		from, to: string,
		error:    gpu.Load_Error,
	}
	for c in ([]Case {
		{`"count":3,"type":"VEC3"`, `"count":4,"type":"VEC3"`, .Bad_Range},
		{`"count":3,"type":"VEC3"`, `"count":2,"type":"VEC3"`, .Bad_Index},
		{`"count":3,"type":"VEC3"`, `"count":3,"type":"MAT4"`, .Unsupported},
		{`"count":3,"type":"VEC3"`, `"count":9223372036854775807,"type":"VEC3"`, .Bad_Range},
		{`"count":3,"type":"VEC3"`, `"byteOffset":18446744073709551615,"count":3,"type":"VEC3"`, .Bad_Range},
		{`"byteLength":36}`, `"byteLength":99999}`, .Bad_Range},
		{`"byteOffset":36`, `"byteOffset":4000000000`, .Bad_Range},
		{`"POSITION":0`, `"POSITION":7`, .Bad_Index},
		{`"indices":1`, `"indices":0`, .Unsupported},
		{`"mesh":0`, `"mesh":3`, .Bad_Index},
		{`"mesh":0`, `"mesh":0,"children":[0]`, .Bad_Index}, // a circle
		{`"scene":0`, `"extensionsRequired":["KHR_draco_mesh_compression"],"scene":0`, .Unsupported},
		{`"indices":1`, `"mode":1,"indices":1`, .Empty},
		// Numbers that cannot be read, or are none that such a thing can have
		{`"count":3,"type":"VEC3"`, `"byteOffset":-4,"count":3,"type":"VEC3"`, .Bad_Text},
		{`"count":3,"type":"VEC3"`, `"byteOffset":0.5,"count":3,"type":"VEC3"`, .Bad_Text},
		{`"count":3,"type":"VEC3"`, `"byteOffset":"0","count":3,"type":"VEC3"`, .Bad_Text},
		{`"count":3,"type":"VEC3"`, `"byteOffset":0e0,"count":3.0,"type":"VEC3"`, .None},
		{`"byteLength":36}`, `"byteStride":18446744073709551628,"byteLength":36}`, .Bad_Range},
		{`"material":0`, `"material":1`, .Bad_Index},
		{`"material":0`, `"material":-1`, .Bad_Text},
		{`"metallicFactor":0.5`, `"metallicFactor":null`, .Bad_Text},
		{`"baseColorTexture":{"index":0}`, `"baseColorTexture":{"index":1}`, .Bad_Index},
		{`[10,0,0]`, `[10,0]`, .Bad_Text},
		{`[10,0,0]`, `[10,0,1e40]`, .Bad_Text},
		{`[2,2,2]`, `[9e8,2,2]`, .None},
		{`"asset"`, `"asset`, .Bad_Text},
	}) {
		text, _ := strings.replace(GLB_JSON, c.from, c.to, 1, context.temp_allocator)
		testing.expect(t, text != GLB_JSON)
		error := load(l, glb_make(text, bin))
		testing.expectf(t, error == c.error, "%s: %v", c.to, error)
	}
	// The same for those in the binary part: 3.6.2.2 allows neither infinity nor what is no number.
	for bits in ([]u32{0x7F800000, 0xFF800000, 0x7FC00000}) {
		(^u32)(raw_data(bin[4:]))^ = bits
		testing.expect_value(t, load(l, glb_make(GLB_JSON, bin)), gpu.Load_Error.Bad_Text)
	}
	for size in 0 ..< len(good) {
		testing.expect(t, load(l, good[:size]) != .None)
	}
	// Damage anywhere may give any error, or a picture that is missing, but nothing worse.
	d := Dice{state = 5}
	bad := make([]u8, len(good), context.temp_allocator)
	for _ in 0 ..< 2000 {
		copy(bad, good)
		for _ in 0 ..< 1 + roll(&d, 4) {
			bad[12 + roll(&d, len(bad) - 12)] = u8(roll(&d, 256))
		}
		load(l, bad)
	}
}
