package gift

import "lib:fmt"
import "lib:math"

/*
The tree. Its lights are the lines of this system: each folder of the sources is a branch, each file a twig, and each line
one light. The kernel is the trunk, and what stands outside of the system, meta and the tests, are the roots.
lines.txt has the numbers as they were at Christmas 2026.
*/

LINES :: #load("lines.txt", string)

POINTS_MOST   :: 360_000
BRANCHES_MOST :: 200
FILES_MOST    :: 1200
PARTS         :: 32 // steps in which a branch grows
TREE_HIGH     :: 60.0

Part :: enum u8 {
	Root,
	Trunk,
	Library,
	Program,
}

Branch :: struct {
	name:         string,
	part:         Part,
	lines:        int,
	files, file_count: int,
	first, count: int, // of g_points
	grown:        [PARTS + 1]i32, // lights after so many steps
	begins, lasts: f32, // when it grows, from 0 to 1
	center:       math.Vector3,
	radius:       f32,
	from, tip:    math.Vector3,
	angle, long:  f32,
	hue:          int,
	pulse:        f32, // how much brighter it is right now
}

File :: struct {
	name:   string,
	lines:  int,
	branch: int,
	center: math.Vector3,
}

g_points: [^]Point // POINTS_MOST of them
g_point_count: int
g_branches: [BRANCHES_MOST]Branch
g_branch_count: int
g_files: [FILES_MOST]File
g_file_count: int
g_line_count: int

tree_make :: proc "contextless" () {
	lines_read()
	order: [BRANCHES_MOST]int // of what is above the ground, the largest first
	above := 0
	for &b, i in g_branches[:g_branch_count] {
		if b.part == .Library || b.part == .Program {
			at := above
			for ; at > 0 && g_branches[order[at - 1]].lines < b.lines; at -= 1 {
				order[at] = order[at - 1]
			}
			order[at] = i
			above += 1
		}
	}
	r := math.Random{state = 1224}
	for number, i in order[:above] {
		branch_grow(&g_branches[number], f32(i) / f32(above), i, &r)
	}
	strands, roots := 0, 0
	for &b in g_branches[:g_branch_count] {
		if b.part == .Trunk {
			trunk_grow(&b, strands, &r)
			strands += 1
		} else if b.part == .Root {
			roots_grow(&b, &roots, &r)
		}
	}
}

@(private="file")
lines_read :: proc "contextless" () {
	rest := LINES
	for rest != "" {
		end := 0
		for end < len(rest) && rest[end] != '\n' {
			end += 1
		}
		line := rest[:end]
		rest = rest[min(end + 1, len(rest)):]
		if line == "" {
			continue
		}
		if line[0] != ' ' {
			if g_branch_count == BRANCHES_MOST {
				return
			}
			b := &g_branches[g_branch_count]
			g_branch_count += 1
			b.name, b.files = line, g_file_count
			switch {
			case begins(line, "kernel"):             b.part = .Trunk
			case begins(line, "userspace/lib"):      b.part = .Library
			case begins(line, "userspace/programs"): b.part = .Program
			}
			continue
		}
		count, digits := fmt.read_u64(line[1:])
		if g_file_count == FILES_MOST || g_line_count + int(count) > POINTS_MOST || g_branch_count == 0 {
			return
		}
		b := &g_branches[g_branch_count - 1]
		g_files[g_file_count] = {name = line[digits + 2:], lines = int(count), branch = g_branch_count - 1}
		g_file_count += 1
		b.file_count += 1
		b.lines += int(count)
		g_line_count += int(count)
	}
}

has_ending :: proc "contextless" (name: string) -> bool {
	for c in name {
		if c == '.' {
			return true
		}
	}
	return false
}

begins :: proc "contextless" (text, with: string) -> bool {
	return len(text) >= len(with) && text[:len(with)] == with
}

// Lights of one branch, by when they come: they are sorted into its steps at the end.
@(private="file")
g_when: [32_768]u8
@(private="file")
g_sorting: [32_768]Point

@(private="file")
lights_begin :: proc "contextless" (b: ^Branch) {
	b.first, b.count = g_point_count, 0
	b.center = 0
}

@(private="file")
light_put :: proc "contextless" (b: ^Branch, f: ^File, at: math.Vector3, when_: f32, kind, big: u8) {
	if b.count == len(g_sorting) {
		return
	}
	place := math.clamp_each(at, math.Vector3(-127), math.Vector3(127)) * PLACES
	g_when[b.count] = u8(clamp(when_, 0, 0.999) * PARTS)
	g_sorting[b.count] = {i16(place.x), i16(place.y), i16(place.z), kind, big}
	b.count += 1
	b.center += at
	f.center += at / f32(max(f.lines, 1))
}

@(private="file")
lights_end :: proc "contextless" (b: ^Branch) {
	b.center /= f32(max(b.count, 1))
	counts: [PARTS + 1]i32
	for w in g_when[:b.count] {
		counts[w + 1] += 1
	}
	for i in 1 ..= PARTS {
		counts[i] += counts[i - 1]
	}
	b.grown = counts
	for w, i in g_when[:b.count] {
		p := g_sorting[i]
		g_points[b.first + int(counts[w])] = p
		counts[w] += 1
		at := math.Vector3{f32(p.x), f32(p.y), f32(p.z)} / PLACES
		b.radius = max(b.radius, math.distance(at, b.center))
	}
	g_point_count += b.count
}

trunk_radius :: proc "contextless" (y: f32) -> f32 {
	t := clamp(y / TREE_HIGH, 0, 1)
	flare := max(1 - y / 7, 0)
	return 1.7 * (1 - t) + 0.12 + flare * flare * 1.6
}

// A bough that hangs a little, with twigs to both sides
@(private="file")
branch_grow :: proc "contextless" (b: ^Branch, along: f32, number: int, r: ^math.Random) {
	GOLDEN :: 2.399963 // radians: no two boughs stand right above each other
	y := 6.5 + (TREE_HIGH - 8.5) * math.pow(along, f32(0.70))
	b.angle = f32(number) * GOLDEN
	b.long = 1.6 + 23.5 * math.pow(1 - y / (TREE_HIGH + 1), f32(0.95)) * math.random_float(r, 0.9, 1.08)
	b.hue = number
	s, c := math.sincos(b.angle)
	out, side := math.Vector3{c, 0, s}, math.Vector3{-s, 0, c}
	b.from = out * trunk_radius(y) * 0.5 + {0, y, 0}
	b.tip = bough(b, out, 1)
	b.begins = 0.16 + 0.70 * y / TREE_HIGH
	b.lasts = 0.14
	lights_begin(b)
	for &f, j in g_files[b.files:][:b.file_count] {
		at := 0.14 + 0.86 * (f32(j) + 0.5) / f32(b.file_count)
		way := f32(1) if j % 2 == 0 else -1
		base := bough(b, out, at)
		reach := (0.20 + 0.34 * (1 - at)) * b.long + 0.5
		if b.file_count < 4 {
			reach *= 0.7
		}
		for _ in 0 ..< f.lines {
			u := math.sqrt(math.random_unit(r))
			wide := 0.10 + 0.05 * b.long * (1.15 - u) * (0.4 + 0.6 * u)
			p := base + (out * 0.55 + side * way * 0.85) * (u * reach)
			p.y -= 0.16 * u * u * reach
			scatter := math.Vector3{math.random_normal(r, 0, 1), math.random_normal(r, 0, 1) * 0.55, math.random_normal(r, 0, 1)} * (wide * 0.62)
			if math.random_chance(r, 0.28) { // on the bough itself
				p = bough(b, out, max(at - math.random_unit(r) * 0.86 / f32(b.file_count), 0.05))
				scatter *= 0.5
			}
			p += scatter
			tip := u > 0.93 && math.random_chance(r, 0.35)
			kind := u8(math.random_int(r, 0, 31)) | (64 if tip else 32 if math.random_chance(r, 0.2) else 0)
			light_put(b, &f, p, at * 0.7 + u * 0.3, kind, 26 if tip else u8(math.random_int(r, 10, 18)))
		}
	}
	lights_end(b)
}

// A place along a bough, from 0 to 1
bough :: proc "contextless" (b: ^Branch, out: math.Vector3, t: f32) -> math.Vector3 {
	droop := b.long * (0.10 * t - 0.42 * t * t + 0.16 * t * t * t * t)
	return b.from + out * (t * b.long) + {0, droop, 0}
}

// The folders of the kernel wind around each other all the way up.
@(private="file")
trunk_grow :: proc "contextless" (b: ^Branch, number: int, r: ^math.Random) {
	b.begins, b.lasts, b.hue = 0.10, 0.80, number
	lights_begin(b)
	turn := f32(number) * 2.399963
	for &f, j in g_files[b.files:][:b.file_count] {
		for i in 0 ..< f.lines {
			t := (f32(j) + (f32(i) + math.random_unit(r)) / f32(f.lines)) / f32(b.file_count)
			t = t * t * 0.35 + t * 0.65 // more of them below
			y := t * TREE_HIGH * 0.985
			angle := turn + y * (0.16 if number % 2 == 0 else -0.11)
			s, c := math.sincos(angle + math.random_normal(r, 0, 1) * 0.10)
			at := math.Vector3{c, 0, s} * (trunk_radius(y) * math.random_float(r, 0.92, 1.12)) + {0, y, 0}
			light_put(b, &f, at, t, u8(math.random_int(r, 0, 31)) | (32 if math.random_chance(r, 0.15) else 0), u8(math.random_int(r, 9, 15)))
		}
	}
	lights_end(b)
	b.from, b.tip = {0, 0, 0}, {0, TREE_HIGH, 0}
	b.radius = max(b.radius, TREE_HIGH / 2)
}

// Each file outside of the system is a root.
@(private="file")
roots_grow :: proc "contextless" (b: ^Branch, count: ^int, r: ^math.Random) {
	b.begins, b.lasts = 0, 0.14
	lights_begin(b)
	for &f in g_files[b.files:][:b.file_count] {
		angle := f32(count^) * 2.399963 + 0.4
		count^ += 1
		long := math.random_float(r, 7, 15)
		bend := math.random_float(r, -0.5, 0.5)
		for i in 0 ..< f.lines {
			t := math.pow((f32(i) + math.random_unit(r)) / f32(f.lines), f32(0.8))
			s, c := math.sincos(angle + bend * t + 0.12 * math.sin(t * 9 + angle))
			at := math.Vector3{c, 0, s} * (1.6 + t * long)
			at.y = root_high(t) + ground_height(at.x, at.z)
			at += {math.random_normal(r, 0, 1), math.random_normal(r, 0, 1) * 0.4, math.random_normal(r, 0, 1)} * (0.30 * (1.1 - t))
			light_put(b, &f, at, 1 - t, u8(math.random_int(r, 0, 31)), u8(math.random_int(r, 9, 16)))
		}
	}
	lights_end(b)
	b.tip = b.center
}

@(private="file")
root_high :: proc "contextless" (t: f32) -> f32 {
	return 2.6 * (1 - t) * (1 - t) + 0.25
}

// How much of a branch is there when all of the tree has grown this far, from 0 to 1. The second is how much of that is new
branch_grown :: proc "contextless" (b: ^Branch, growth: f32) -> (count, fresh: int) {
	t := clamp((growth - b.begins) / b.lasts, 0, 1) * PARTS
	step := min(int(t), PARTS - 1)
	low, high := b.grown[step], b.grown[step + 1]
	count = int(low) + int(f32(high - low) * (t - f32(step)))
	return count, count - int(b.grown[max(step - 3, 0)]) if t < PARTS else 0
}
