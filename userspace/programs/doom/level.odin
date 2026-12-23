package doom

import "lib:fmt"
import "lib:ipc"
import "lib:math"

/*
A level: the ten lumps behind its name, as numbers that are checked once and refer to each other by index. What can
change during a game holds no pointers, so that it can be saved as it is. DOOM Specs 4
*/

Vector2 :: math.Vector2

Sector :: struct {
	floor, ceiling:           f32,
	floor_flat, ceiling_flat: i32,
	light:                    i32,
	special, tag:             i32,
	mover:                    b32, // something moves its floor or ceiling
	stays:                    b32, // it was changed for good, and nothing moves it again
	noise:                    i32, // the tick when it last heard the player
	noise_lines:              i32, // how many lines that dampen it that noise had to cross
}

Side :: struct {
	offset:               Vector2,
	upper, lower, middle: i32, // textures. 0: none
	sector:               i32,
}

Line_Flag :: enum u16 {
	Blocks,
	Blocks_Monsters,
	Two_Sided,
	Upper_Unpegged,
	Lower_Unpegged,
	Secret,
	Blocks_Sound,
	Not_On_Map,
	Mapped,
}

Line :: struct {
	a, b:    Vector2,
	box:     math.Box2,
	flags:   bit_set[Line_Flag; u16],
	special: i32,
	tag:     i32,
	sides:   [2]i32, // on its right, and on its left or -1
	sectors: [2]i32,
}

Seg :: struct {
	a, b:   Vector2,
	offset: f32, // along the side
	line:   i32,
	side:   i32,
}

Subsector :: struct {
	first, count: i32, // of its segs
	sector:       i32,
}

Node :: struct {
	at, along: Vector2,
	boxes:     [2]math.Box2, // on its right and on its left
	children:  [2]u16,
}

SUBSECTOR   :: 0x8000 // in Node.children: not another node
DEPTH_MOST  :: 128 // of the tree, our choice
LEVEL_BYTES :: 24 * 1024 * 1024 // our choice

Level :: struct {
	episode, map_number: int,
	lines:               []Line,
	sides:               []Side,
	sectors:             []Sector,
	segs:                []Seg,
	subsectors:          []Subsector,
	nodes:               []Node,
	reject:              []u8,
	boxes:               []math.Box2, // around each sector
	around:              [][]i32, // the lines of each sector
	starts:              []Wad_Thing,
}

g_level: Level
g_level_memory: []u8
g_level_used: int

Wad_Thing :: struct #packed {
	x, y, angle, type, options: i16le,
}

@(private="file")
Wad_Line :: struct #packed {
	a, b, flags, special, tag, right, left: u16le,
}

@(private="file")
Wad_Side :: struct #packed {
	x, y:                 i16le,
	upper, lower, middle: Name,
	sector:               u16le,
}

@(private="file")
Wad_Vertex :: struct #packed {
	x, y: i16le,
}

@(private="file")
Wad_Seg :: struct #packed {
	a, b, angle, line, side, offset: u16le,
}

@(private="file")
Wad_Subsector :: struct #packed {
	count, first: u16le,
}

@(private="file")
Wad_Node :: struct #packed {
	x, y, dx, dy: i16le,
	boxes:        [2][4]i16le, // top, bottom, left, right
	children:     [2]u16le,
}

@(private="file")
Wad_Sector :: struct #packed {
	floor, ceiling:           i16le,
	floor_flat, ceiling_flat: Name,
	light, special, tag:      i16le,
}
#assert(size_of(Wad_Thing) == 10 && size_of(Wad_Line) == 14 && size_of(Wad_Side) == 30 && size_of(Wad_Seg) == 12)
#assert(size_of(Wad_Node) == 28 && size_of(Wad_Sector) == 26)

// Memory that lasts until the next level, all 0
level_new :: proc "contextless" ($T: typeid, count: int) -> []T {
	bytes := math.ceil_div(count * size_of(T), 16) * 16
	if bytes > len(g_level_memory) - g_level_used {
		ipc.exit("The level is too large")
	}
	at := raw_data(g_level_memory[g_level_used:])
	g_level_used += bytes
	for i in 0 ..< bytes {
		at[i] = 0
	}
	return ([^]T)(at)[:count]
}

level_name :: proc "contextless" (buffer: []u8, episode, map_number: int) -> string {
	return fmt.bprintf(buffer, "E%iM%i", episode, map_number)
}

level_exists :: proc "contextless" (episode, map_number: int) -> bool {
	text: [16]u8
	_, ok := lump_find(&g_wad, level_name(text[:], episode, map_number))
	return ok
}

level_load :: proc "contextless" (episode, map_number: int) {
	if g_level_memory == nil {
		g_level_memory = ipc.memory_new(LEVEL_BYTES)[:LEVEL_BYTES]
	}
	g_level_used = 0
	l := &g_level
	l^ = {episode = episode, map_number = map_number}
	text: [16]u8
	mark := lump_need(level_name(text[:], episode, map_number))
	vertices := lump_table(level_lump(mark, "VERTEXES"), Wad_Vertex)
	l.starts = lump_table(level_lump(mark, "THINGS"), Wad_Thing)
	l.reject = level_lump(mark, "REJECT").bytes

	sectors := lump_table(level_lump(mark, "SECTORS"), Wad_Sector)
	l.sectors = level_new(Sector, len(sectors))
	l.boxes = level_new(math.Box2, len(sectors))
	for from, i in sectors {
		l.sectors[i] = {
			floor        = f32(from.floor),
			ceiling      = f32(from.ceiling),
			floor_flat   = flat_find(from.floor_flat),
			ceiling_flat = flat_find(from.ceiling_flat),
			light        = clamp(i32(from.light), 0, 255),
			special      = i32(from.special),
			tag          = i32(from.tag),
			noise        = min(i32),
		}
		l.boxes[i] = {max(f32), min(f32)}
	}

	sides := lump_table(level_lump(mark, "SIDEDEFS"), Wad_Side)
	l.sides = level_new(Side, len(sides))
	for from, i in sides {
		l.sides[i] = {
			offset = {f32(from.x), f32(from.y)},
			upper  = texture_find(from.upper),
			lower  = texture_find(from.lower),
			middle = texture_find(from.middle),
			sector = i32(index_check(int(from.sector), len(sectors))),
		}
	}

	lines := lump_table(level_lump(mark, "LINEDEFS"), Wad_Line)
	l.lines = level_new(Line, len(lines))
	for from, i in lines {
		a := vertices[index_check(int(from.a), len(vertices))]
		b := vertices[index_check(int(from.b), len(vertices))]
		line := &l.lines[i]
		line^ = {
			a       = {f32(a.x), f32(a.y)},
			b       = {f32(b.x), f32(b.y)},
			flags   = transmute(bit_set[Line_Flag; u16])(u16(from.flags) & 0x1FF),
			special = i32(from.special),
			tag     = i32(from.tag),
			sides   = {i32(index_check(int(from.right), len(sides))), -1},
			sectors = -1,
		}
		line.box = {math.min_each(line.a, line.b), math.max_each(line.a, line.b)}
		if from.left != 0xFFFF {
			line.sides[1] = i32(index_check(int(from.left), len(sides)))
		}
		for side, n in line.sides {
			if side >= 0 {
				line.sectors[n] = l.sides[side].sector
				l.boxes[line.sectors[n]] = math.box_union(l.boxes[line.sectors[n]], line.box)
			}
		}
	}
	level_around(l)

	segs := lump_table(level_lump(mark, "SEGS"), Wad_Seg)
	l.segs = level_new(Seg, len(segs))
	for from, i in segs {
		a := vertices[index_check(int(from.a), len(vertices))]
		b := vertices[index_check(int(from.b), len(vertices))]
		line := index_check(int(from.line), len(lines))
		side := int(from.side) & 1
		if l.lines[line].sides[side] < 0 {
			level_refuse()
		}
		l.segs[i] = {{f32(a.x), f32(a.y)}, {f32(b.x), f32(b.y)}, f32(from.offset), i32(line), i32(side)}
	}

	subsectors := lump_table(level_lump(mark, "SSECTORS"), Wad_Subsector)
	l.subsectors = level_new(Subsector, len(subsectors))
	for from, i in subsectors {
		first, count := int(from.first), int(from.count)
		if count == 0 || first + count > len(segs) {
			level_refuse()
		}
		seg := l.segs[first]
		l.subsectors[i] = {i32(first), i32(count), l.lines[seg.line].sectors[seg.side]}
	}

	nodes := lump_table(level_lump(mark, "NODES"), Wad_Node)
	l.nodes = level_new(Node, len(nodes))
	if len(subsectors) == 0 || len(nodes) == 0 && len(subsectors) > 1 {
		level_refuse()
	}
	for from, i in nodes {
		node := &l.nodes[i]
		node^ = {at = {f32(from.x), f32(from.y)}, along = {f32(from.dx), f32(from.dy)}}
		for box, n in from.boxes {
			node.boxes[n] = {{f32(box[2]), f32(box[1])}, {f32(box[3]), f32(box[0])}}
		}
		for child, n in from.children {
			// One that leads further down only, so that nobody walks in a circle
			limit := len(subsectors) if u16(child) & SUBSECTOR != 0 else i
			index_check(int(child) & (SUBSECTOR - 1), limit)
			node.children[n] = u16(child)
		}
	}
}

// The lines of each sector, in the order of the level, which matters for some of what they do
@(private="file")
level_around :: proc "contextless" (l: ^Level) {
	l.around = level_new([]i32, len(l.sectors))
	counts := level_new(i32, len(l.sectors))
	total := 0
	for line in l.lines {
		for sector, n in line.sectors {
			if sector >= 0 && (n == 0 || sector != line.sectors[0]) {
				counts[sector] += 1
				total += 1
			}
		}
	}
	all := level_new(i32, total)
	for &list, i in l.around {
		list, all = all[:counts[i]], all[counts[i]:]
		counts[i] = 0
	}
	for line, i in l.lines {
		for sector, n in line.sectors {
			if sector >= 0 && (n == 0 || sector != line.sectors[0]) {
				l.around[sector][counts[sector]] = i32(i)
				counts[sector] += 1
			}
		}
	}
}

@(private="file")
index_check :: proc "contextless" (index, count: int) -> int {
	if index >= count {
		level_refuse()
	}
	return index
}

@(private="file")
level_refuse :: proc "contextless" () -> ! {
	text: [16]u8
	lump_refuse(level_name(text[:], g_level.episode, g_level.map_number))
}

// One of the ten that follow the mark
@(private="file")
level_lump :: proc "contextless" (mark: ^Lump, name: string) -> ^Lump {
	wanted: Name
	copy(wanted[:], name)
	at := (uintptr(mark) - uintptr(raw_data(g_wad.lumps))) / size_of(Lump)
	for &lump in g_wad.lumps[at + 1:min(int(at) + 11, len(g_wad.lumps))] {
		if lump.name == wanted {
			return &lump
		}
	}
	level_refuse()
}

// Which side of the line through `at` the point is on: 0 for its right, 1 for its left
side_of :: #force_inline proc "contextless" (p, at, along: Vector2) -> int {
	return int((p.y - at.y) * along.x > (p.x - at.x) * along.y)
}

// Down the tree to the part of the level where the point is
subsector_at :: proc "contextless" (p: Vector2) -> int {
	at := u16(len(g_level.nodes) - 1) if len(g_level.nodes) > 0 else SUBSECTOR
	for at & SUBSECTOR == 0 {
		node := &g_level.nodes[at]
		at = node.children[side_of(p, node.at, node.along)]
	}
	return int(at &~ SUBSECTOR)
}

sector_at :: proc "contextless" (p: Vector2) -> i32 {
	return g_level.subsectors[subsector_at(p)].sector
}

// The sector on the other side of a line, or -1
sector_beyond :: proc "contextless" (line: ^Line, sector: i32) -> i32 {
	return line.sectors[1] if line.sectors[0] == sector else line.sectors[0]
}

// What a thing can pass through between the two sectors of a line
Opening :: struct {
	top, bottom: f32,
	low:         f32, // the lower one of the floors
}

line_opening :: proc "contextless" (line: ^Line) -> Opening {
	a, b := &g_level.sectors[line.sectors[0]], &g_level.sectors[line.sectors[1]]
	return {min(a.ceiling, b.ceiling), max(a.floor, b.floor), min(a.floor, b.floor)}
}
