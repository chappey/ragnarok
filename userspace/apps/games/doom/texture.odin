package doom

import "lib:dsa"
import "lib:ipc"

/*
What walls, floors and things look like. A wall texture is put together from pictures the first time a level needs
it. DOOM Specs 5, 6 and 8-4
*/

Texture :: struct {
	name:          Name,
	width, height: int,
	pixels:        []u8, // column by column. Empty until it is needed
	solid:         []u8, // a bit for each pixel, 0 where there is a hole. Empty if there is none
	patches:       []Wad_Patch,
}

Flat :: struct {
	name:   Name,
	pixels: []u8, // 64 rows of 64, the northern one first
}

FLAT_BYTES   :: 64 * 64
TEXTURE_MOST :: 1 << 20 // pixels of one, our choice

g_textures: []Texture // 0 is none
g_flats: []Flat
g_sky_flat: i32
g_missing: [FLAT_BYTES]u8

// What is drawn in place of each texture and flat right now, as some take turns
g_texture_now: []i32
g_flat_now: []i32

Wad_Patch :: struct #packed {
	x, y, picture, _, _: i16le,
}

@(private="file")
Wad_Offset :: struct #packed {
	at: i32le,
}

@(private="file")
Wad_Texture :: struct #packed {
	name:          Name,
	_:             i32le,
	width, height: i16le,
	_:             i32le,
	count:         i16le,
}
#assert(size_of(Wad_Patch) == 10 && size_of(Wad_Texture) == 22)

@(private="file")
g_patch_names: []Name
@(private="file")
g_texture_arena: dsa.Arena // with room for all of them, as each is put together once and stays

@(private="file")
Cycle :: struct {
	last, first: string,
}

// DOOM Specs 8-4-1
@(private="file", rodata)
g_wall_cycles := [?]Cycle {
	{"BLODGR4", "BLODGR1"}, {"SLADRIP3", "SLADRIP1"}, {"BLODRIP4", "BLODRIP1"}, {"FIREWALL", "FIREWALA"},
	{"GSTFONT3", "GSTFONT1"}, {"FIRELAVA", "FIRELAV3"}, {"FIREMAG3", "FIREMAG1"}, {"FIREBLU2", "FIREBLU1"},
	{"ROCKRED3", "ROCKRED1"}, {"BFALL4", "BFALL1"}, {"SFALL4", "SFALL1"}, {"WFALL4", "WFALL1"}, {"DBRAIN4", "DBRAIN1"},
}
@(private="file", rodata)
g_flat_cycles := [?]Cycle {
	{"NUKAGE3", "NUKAGE1"}, {"FWATER4", "FWATER1"}, {"SWATER4", "SWATER1"}, {"LAVA4", "LAVA1"}, {"BLOOD3", "BLOOD1"},
	{"RROCK08", "RROCK05"}, {"SLIME04", "SLIME01"}, {"SLIME08", "SLIME05"}, {"SLIME12", "SLIME09"},
}

// Each of these takes one of the few mappings that a program has, so it is for tables and not for what is in them.
@(private="file")
new_forever :: proc "contextless" ($T: typeid, count: int) -> []T {
	return ([^]T)(ipc.memory_new(max(count * size_of(T), 1)))[:count]
}

textures_open :: proc "contextless" () {
	if names := lump_need("PNAMES"); len(names.bytes) >= 4 {
		rest := Lump{bytes = names.bytes[4:]}
		g_patch_names = lump_table(&rest, Name)
	}
	count := 1
	for name in ([]string{"TEXTURE1", "TEXTURE2"}) {
		if lump, ok := lump_find(&g_wad, name); ok {
			count += len(texture_offsets(lump))
		}
	}
	g_textures = new_forever(Texture, count)
	count = 1
	room := 0
	for name in ([]string{"TEXTURE1", "TEXTURE2"}) {
		lump, ok := lump_find(&g_wad, name)
		if !ok {
			continue
		}
		for offset in texture_offsets(lump) {
			texture := texture_read(lump, int(offset.at))
			g_textures[count] = texture
			room += texture.width * texture.height + solid_bytes(texture)
			count += 1
		}
	}

	g_texture_arena.memory = new_forever(u8, room)

	first, end := marks_find("F_START", "F_END")
	flats := 0
	for lump in g_wad.lumps[first:end] {
		flats += int(len(lump.bytes) >= FLAT_BYTES)
	}
	g_flats = new_forever(Flat, flats + 1) // the first one is for names that lead nowhere
	g_flats[0].pixels = g_missing[:]
	flats = 1
	for lump in g_wad.lumps[first:end] {
		if len(lump.bytes) >= FLAT_BYTES {
			g_flats[flats] = {lump.name, lump.bytes[:FLAT_BYTES]}
			flats += 1
		}
	}
	g_sky_flat = flat_find(name_of("F_SKY1"))
	g_texture_now = new_forever(i32, len(g_textures))
	g_flat_now = new_forever(i32, len(g_flats))
	textures_turn(0)
}

name_of :: proc "contextless" (text: string) -> (name: Name) {
	copy(name[:], text)
	return
}

// The lumps between two marks. Some WADs have two letters where others have one.
marks_find :: proc "contextless" (first, end: string) -> (from, to: int) {
	begin, stop := name_of(first), name_of(end)
	for lump, i in g_wad.lumps {
		if lump.name == begin && from == 0 {
			from = i + 1
		}
		if lump.name == stop {
			to = i
		}
	}
	return from, max(from, to)
}

@(private="file")
texture_offsets :: proc "contextless" (lump: ^Lump) -> []Wad_Offset {
	words := lump_table(lump, Wad_Offset)
	if len(words) == 0 {
		return nil
	}
	return words[1:][:clamp(int(words[0].at), 0, len(words) - 1)]
}

@(private="file")
texture_read :: proc "contextless" (lump: ^Lump, offset: int) -> (texture: Texture) {
	bytes := lump.bytes
	if offset < 0 || offset > len(bytes) - size_of(Wad_Texture) {
		return
	}
	from := (^Wad_Texture)(raw_data(bytes[offset:]))^
	width, height, count := int(from.width), int(from.height), int(from.count)
	rest := Lump{bytes = bytes[offset + size_of(Wad_Texture):]}
	patches := lump_table(&rest, Wad_Patch)
	if width <= 0 || height <= 0 || width * height > TEXTURE_MOST || count < 0 || count > len(patches) {
		return
	}
	return {name = name_clean(from.name), width = width, height = height, patches = patches[:count]}
}

// 0 for none, and for a name that leads nowhere
texture_find :: proc "contextless" (name: Name) -> i32 {
	wanted := name_clean(name)
	if wanted[0] == '-' || wanted[0] == 0 {
		return 0
	}
	for &texture, i in g_textures[1:] {
		if texture.name == wanted && texture.width > 0 {
			return i32(i + 1)
		}
	}
	return 0
}

flat_find :: proc "contextless" (name: Name) -> i32 {
	wanted := name_clean(name)
	#reverse for flat, i in g_flats {
		if flat.name == wanted {
			return i32(i)
		}
	}
	return 0
}

// With its pixels. A column that no picture covers is a hole.
texture_get :: proc "contextless" (index: i32) -> ^Texture {
	texture := &g_textures[g_texture_now[index]]
	if len(texture.pixels) == 0 {
		texture_compose(texture)
	}
	return texture
}

@(private="file")
solid_bytes :: proc "contextless" (t: Texture) -> int {
	return (t.width * t.height + 7) / 8
}

@(private="file")
texture_compose :: proc "contextless" (t: ^Texture) {
	t.pixels = dsa.arena_push(&g_texture_arena, t.width * t.height, 1)
	temp := dsa.arena_temp_begin(&g_texture_arena)
	solid := dsa.arena_push(&g_texture_arena, solid_bytes(t^), 1)
	for patch in t.patches {
		if patch.picture < 0 || int(patch.picture) >= len(g_patch_names) {
			continue
		}
		name := name_clean(g_patch_names[patch.picture])
		lump := lump_find(&g_wad, string(name[:])) or_continue
		picture := picture_open(lump) or_continue
		left, top := int(patch.x), int(patch.y)
		for x in max(0, -left) ..< min(picture.width, t.width - left) {
			at := column_start(&picture, x)
			for _ in 0 ..< POSTS_MOST {
				row, pixels := post_next(&picture, &at) or_break
				first := top + row
				for i in max(0, -first) ..< min(len(pixels), t.height - first) {
					to := (left + x) * t.height + first + i
					t.pixels[to] = pixels[i]
					solid[to / 8] |= 1 << uint(to % 8)
				}
			}
		}
	}
	for i in 0 ..< len(t.pixels) {
		if solid[i / 8] & (1 << uint(i % 8)) == 0 {
			t.solid = solid
			return
		}
	}
	dsa.arena_temp_end(temp)
}

// Every 8 ticks the next one of each cycle has its turn. DOOM Specs 8-4-1
textures_turn :: proc "contextless" (ticks: int) {
	for &now, i in g_texture_now {
		now = i32(i)
	}
	for &now, i in g_flat_now {
		now = i32(i)
	}
	for cycle in g_wall_cycles {
		cycle_turn(g_texture_now, texture_find(name_of(cycle.first)), texture_find(name_of(cycle.last)), ticks / 8)
	}
	for cycle in g_flat_cycles {
		cycle_turn(g_flat_now, flat_find(name_of(cycle.first)), flat_find(name_of(cycle.last)), ticks / 8)
	}
}

@(private="file")
cycle_turn :: proc "contextless" (now: []i32, first, last: i32, turn: int) {
	if first == 0 || last <= first {
		return
	}
	count := int(last - first) + 1
	for i in 0 ..< count {
		now[int(first) + i] = first + i32((i + turn) % count)
	}
}

// -- Things --

FRAMES_MOST :: 29 // letters of a frame, as far as any DOOM goes

Sprite_Frame :: struct {
	lumps: [8]i32, // for each side it is seen from, plus 1. 0: none
	flips: bit_set[0 ..< 8; u8], // seen in a mirror
}

g_sprites: [Kind][FRAMES_MOST]Sprite_Frame

// A lump such as TROOA2A8 is what an imp shows in its frame A from its side 2, and from 8 in a mirror. Side 0
// stands for all of them. DOOM Specs 5
sprites_open :: proc "contextless" () {
	first, end := marks_find("S_START", "S_END")
	for &lump, i in g_wad.lumps[first:end] {
		if len(lump.bytes) == 0 {
			continue
		}
		index := i32(first + i + 1)
		for info, kind in g_kinds {
			if string(lump.name[:4]) != info.sprite {
				continue
			}
			sprite_add(kind, lump.name[4], lump.name[5], index, false)
			if lump.name[6] != 0 {
				sprite_add(kind, lump.name[6], lump.name[7], index, true)
			}
		}
	}
}

@(private="file")
sprite_add :: proc "contextless" (kind: Kind, letter, side: u8, index: i32, flip: bool) {
	if letter < 'A' || letter >= 'A' + FRAMES_MOST || side < '0' || side > '8' {
		return
	}
	frame := &g_sprites[kind][letter - 'A']
	for n in 0 ..< 8 {
		if side == '0' || int(side - '1') == n {
			frame.lumps[n] = index
			if flip {
				frame.flips += {n}
			}
		}
	}
}
