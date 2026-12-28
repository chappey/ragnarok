package doom

import "lib:dsa"
import "lib:math"

/*
The world as the player sees it. The tree of the level gives its walls from near to far, so nothing is drawn twice:
each column of the screen has a gap that is still open, and every wall takes a part of it from above and below.
Binary space partitioning: https://dl.acm.org/doi/10.1145/965105.807481. What is above and below a wall is floor and
ceiling, drawn in the same column at once. The original collects those for later, which needs a limit to how many.
Holes and things come last, from far to near.
*/

VIEW_HEIGHT :: HEIGHT - 32 // what the status bar leaves
MIDDLE_X    :: WIDTH / 2
MIDDLE_Y    :: VIEW_HEIGHT / 2
FOCUS       :: f32(MIDDLE_X) // 90 degrees from left to right
NEAR        :: 1.0 // nothing nearer than that is drawn
SHADES      :: 32 // of COLORMAP, from bright to dark. DOOM Specs 8-2

COLORMAP_INVERSE :: 32

Camera :: struct {
	at:           Vector2,
	height:       f32,
	angle:        f32,
	sine, cosine: f32,
	flash:        i32, // light that a shot adds everywhere
	fixed:        i32, // this COLORMAP for all, or -1
}

// A wall that was drawn, for what comes behind it or shows through it
Wall :: struct {
	first, end:               int, // columns
	near_first, near_last:    f32, // 1 / distance at its two ends
	at, along:                Vector2,
	covers_top, covers_below: bool, // it hides what is behind it above or below its gap
	solid:                    bool,
	gap:                      int, // where g_gaps has its gaps, a pair for each column
	texture:                  ^Texture, // one with holes in the gap, or nil
	texture_top:              f32, // its height above the eye
	u_first, u_step:          f32, // along the texture and divided by the distance
	near_step:                f32,
	light:                    i32,
	top, bottom:              f32, // of the opening, above the eye
	drawn_to:                 int, // which of its columns are drawn, from the right
}

WALLS_MOST :: 4096 // our choice, as is the next one. What is more has no holes and hides no things
GAPS_MOST  :: WIDTH * 256

// How far each row of a floor is, as they all are at one height
Plane :: struct {
	frame:  u32,
	height: f32,
	light:  i32,
	far:    [VIEW_HEIGHT]i32, // 16.16
	shades: [VIEW_HEIGHT]u8,
}

g_camera: Camera
g_colormaps: [][256]u8
g_frame: u32
g_planes: [][2]Plane // floor and ceiling of each sector
g_seen: []u32 // the frame that each sector was last seen in
g_gap_top, g_gap_end: [WIDTH]i32 // of each column
g_open_columns: int
g_rays: [WIDTH][2]i32 // where each column looks: that much further for each unit of distance. 16.16
g_sky_columns: [WIDTH]i32
g_walls: [WALLS_MOST]Wall
g_wall_count: int
g_gaps: [GAPS_MOST][2]u8
g_gap_count: int

@(private="file")
Seen_Thing :: struct {
	thing: ^Thing,
	x, z:  f32, // to the right, and away
}
@(private="file")
g_seen_things: [512]Seen_Thing // our choice. What is more is not drawn
@(private="file")
g_seen_count: int

view_level_new :: proc "contextless" () {
	g_planes = level_new([2]Plane, len(g_level.sectors))
	g_seen = level_new(u32, len(g_level.sectors))
	g_frame = 0
}

view_draw :: proc "contextless" (screen: ^Screen, camera: Camera) {
	g_camera = camera
	c := &g_camera
	c.sine, c.cosine = math.sincos(c.angle)
	g_frame += 1
	g_wall_count, g_gap_count, g_open_columns = 0, 0, WIDTH
	for x in 0 ..< WIDTH {
		g_gap_top[x], g_gap_end[x] = 0, VIEW_HEIGHT
		right := (f32(x) + 0.5 - MIDDLE_X) / FOCUS
		g_rays[x] = {i32((c.cosine + right * c.sine) * 65536), i32((c.sine - right * c.cosine) * 65536)}
		// The sky goes around four times, and is not a mirror of itself seen from within. DOOM Specs 8-4-2
		g_sky_columns[x] = i32(math.floor((c.angle - math.atan(right)) * (1024 / math.TAU)))
	}
	tree_draw(screen)
	things_draw(screen)
}

// Into what the camera sees: to the right, and away
@(private="file")
to_view :: #force_inline proc "contextless" (p: Vector2) -> Vector2 {
	d := p - g_camera.at
	return {d.x * g_camera.sine - d.y * g_camera.cosine, d.x * g_camera.cosine + d.y * g_camera.sine}
}

// -- The tree --

@(private="file")
tree_draw :: proc "contextless" (screen: ^Screen) {
	waiting: [DEPTH_MOST]u16
	count := 1
	waiting[0] = u16(len(g_level.nodes) - 1) if len(g_level.nodes) > 0 else SUBSECTOR
	for count > 0 && g_open_columns > 0 {
		count -= 1
		at := waiting[count]
		if at & SUBSECTOR != 0 {
			part := g_level.subsectors[at &~ SUBSECTOR]
			g_seen[part.sector] = g_frame
			for &seg in g_level.segs[part.first:][:part.count] {
				seg_draw(screen, &seg)
			}
			continue
		}
		node := &g_level.nodes[at]
		near := side_of(g_camera.at, node.at, node.along)
		if count + 2 > DEPTH_MOST {
			continue
		}
		if box_is_open(node.boxes[1 - near]) {
			waiting[count] = node.children[1 - near]
			count += 1
		}
		waiting[count] = node.children[near]
		count += 1
	}
}

// False if nothing in the box can be on the screen: it is beside it, or behind walls.
@(private="file")
box_is_open :: proc "contextless" (box: math.Box2) -> bool {
	if math.box_contains(math.box_grow(box, 2), g_camera.at) {
		return true
	}
	first, last := f32(WIDTH), f32(-1)
	for corner in ([4]Vector2{box.low, {box.high.x, box.low.y}, box.high, {box.low.x, box.high.y}}) {
		p := to_view(corner)
		if p.y < NEAR {
			// Beside or behind the eye. It ends at the edge that it is nearer to, or at both.
			if p.x <= 0 {
				first = 0
			}
			if p.x >= 0 {
				last = WIDTH - 1
			}
			continue
		}
		x := MIDDLE_X + p.x * FOCUS / p.y
		first, last = min(first, x), max(last, x)
	}
	if last < 0 || first >= WIDTH {
		return false
	}
	for x in max(int(first) - 1, 0) ..< min(int(last) + 2, WIDTH) {
		if g_gap_top[x] < g_gap_end[x] {
			return true
		}
	}
	return false
}

// -- Walls --

// The row of the screen where something of that height begins
@(private="file")
row_of :: #force_inline proc "contextless" (height, near: f32) -> i32 {
	y := f32(MIDDLE_Y) - height * FOCUS * near
	return i32(math.ceil(clamp(y, -4, VIEW_HEIGHT + 4) - 0.5))
}

@(private="file")
seg_draw :: proc "contextless" (screen: ^Screen, seg: ^Seg) {
	if side_of(g_camera.at, seg.a, seg.b - seg.a) != 0 {
		return // from behind
	}
	a, b := to_view(seg.a), to_view(seg.b)
	if a.y < NEAR && b.y < NEAR {
		return
	}
	line := &g_level.lines[seg.line]
	line.flags += {.Mapped}
	side := &g_level.sides[line.sides[seg.side]]
	long := math.distance(seg.a, seg.b)
	u_a := seg.offset + side.offset.x
	u_b := u_a + long
	if a.y < NEAR {
		t := (NEAR - a.y) / (b.y - a.y)
		a, u_a = math.lerp(a, b, t), math.lerp(u_a, u_b, t)
		a.y = NEAR
	} else if b.y < NEAR {
		t := (NEAR - a.y) / (b.y - a.y)
		b, u_b = math.lerp(a, b, t), math.lerp(u_a, u_b, t)
		b.y = NEAR
	}
	near_a, near_b := 1 / a.y, 1 / b.y
	x_a, x_b := MIDDLE_X + a.x * FOCUS * near_a, MIDDLE_X + b.x * FOCUS * near_b
	first := int(math.ceil(clamp(x_a, 0, WIDTH) - 0.5))
	end := int(math.ceil(clamp(x_b, 0, WIDTH) - 0.5))
	if first >= end {
		return
	}
	// 1 / distance changes evenly from column to column, and so does what is divided by the distance.
	near_step := (near_b - near_a) / (x_b - x_a)
	u_step := (u_b * near_b - u_a * near_a) / (x_b - x_a)
	from := f32(first) + 0.5 - x_a
	near := near_a + near_step * from
	u := u_a * near_a + u_step * from

	front := &g_level.sectors[side.sector]
	other := line.sectors[1 - seg.side]
	back := &g_level.sectors[other] if other >= 0 else nil
	eye := g_camera.height
	floor, ceiling := front.floor - eye, front.ceiling - eye
	is_sky := front.ceiling_flat == g_sky_flat
	upper, lower, middle: ^Texture
	upper_top, lower_top, middle_top: f32
	step_down, step_up := ceiling, floor // the edges of the opening
	solid := back == nil
	lowered := .Lower_Unpegged in line.flags
	if solid {
		if side.middle != 0 {
			middle = texture_get(side.middle)
			middle_top = floor + f32(middle.height) if lowered else ceiling
		}
	} else {
		step_down, step_up = min(back.ceiling - eye, ceiling), max(back.floor - eye, floor)
		both_sky := is_sky && back.ceiling_flat == g_sky_flat
		if both_sky {
			step_down = ceiling
			if back.ceiling < front.ceiling {
				ceiling = back.ceiling - eye // what would be a wall is sky as well
				step_down = ceiling
			}
		}
		solid = back.ceiling <= front.floor || back.floor >= front.ceiling || back.ceiling <= back.floor
		if !solid && back.ceiling == front.ceiling && back.floor == front.floor && side.middle == 0 &&
		   back.light == front.light && back.floor_flat == front.floor_flat && back.ceiling_flat == front.ceiling_flat {
			return // only a line on the map
		}
		if step_down < ceiling && side.upper != 0 {
			upper = texture_get(side.upper)
			upper_top = ceiling if .Upper_Unpegged in line.flags else step_down + f32(upper.height)
		}
		if step_up > floor && side.lower != 0 {
			lower = texture_get(side.lower)
			lower_top = front.ceiling - eye if lowered else step_up
		}
	}

	light := front.light
	// Walls to the north and south are a little brighter than those to the east and west, so that corners show.
	if line.a.y == line.b.y {
		light -= 16
	} else if line.a.x == line.b.x {
		light += 16
	}

	wall: ^Wall
	if g_wall_count < WALLS_MOST && g_gap_count + end - first <= GAPS_MOST {
		wall = &g_walls[g_wall_count]
		g_wall_count += 1
		wall^ = {
			first        = first,
			end          = end,
			near_first   = near,
			near_last    = near + near_step * f32(end - 1 - first),
			at           = seg.a,
			along        = seg.b - seg.a,
			solid        = solid,
			gap          = g_gap_count,
			u_first      = u,
			u_step       = u_step,
			near_step    = near_step,
			light        = light,
			top          = step_down,
			bottom       = step_up,
			drawn_to     = end,
		}
		if back != nil {
			wall.covers_top = back.ceiling < front.ceiling && !(is_sky && back.ceiling_flat == g_sky_flat) || back.ceiling < eye
			wall.covers_below = back.floor > front.floor || back.floor > eye
			if side.middle != 0 && !solid {
				wall.texture = texture_get(side.middle)
				wall.texture_top = step_up + f32(wall.texture.height) if lowered else step_down
				wall.texture_top += side.offset.y
			}
		}
		g_gap_count += end - first
	}

	floor_plane, ceiling_plane: ^Plane
	if floor < 0 {
		floor_plane = plane_get(int(side.sector), 0, floor, front.light)
	}
	if ceiling > 0 && !is_sky {
		ceiling_plane = plane_get(int(side.sector), 1, ceiling, front.light)
	}
	for x in first ..< end {
		top, bottom := g_gap_top[x], g_gap_end[x]
		if top < bottom {
			wall_top, wall_end := row_of(ceiling, near), row_of(floor, near)
			wall_top = clamp(wall_top, top, bottom) if ceiling_plane != nil || is_sky else top
			wall_end = clamp(wall_end, wall_top, bottom) if floor_plane != nil else bottom
			if is_sky {
				sky_column(screen, x, top, wall_top)
			} else if ceiling_plane != nil {
				plane_column(screen, x, top, wall_top, ceiling_plane, g_level.sectors[side.sector].ceiling_flat)
			}
			if floor_plane != nil {
				if front.floor_flat == g_sky_flat {
					sky_column(screen, x, wall_end, bottom)
				} else {
					plane_column(screen, x, wall_end, bottom, floor_plane, front.floor_flat)
				}
			}
			far := 1 / near
			shade := shade_of(light, near)
			if back == nil {
				if middle != nil {
					wall_column(screen, x, wall_top, wall_end, middle, u * far, middle_top + side.offset.y, far, shade)
				} else {
					blank_column(screen, x, wall_top, wall_end)
				}
				top = bottom
			} else {
				gap_top, gap_end := wall_top, wall_end
				if step_down < ceiling {
					gap_top = clamp(row_of(step_down, near), wall_top, wall_end)
					if upper != nil {
						wall_column(screen, x, wall_top, gap_top, upper, u * far, upper_top + side.offset.y, far, shade)
					} else {
						blank_column(screen, x, wall_top, gap_top)
					}
				}
				if step_up > floor {
					gap_end = clamp(row_of(step_up, near), gap_top, wall_end)
					if lower != nil {
						wall_column(screen, x, gap_end, wall_end, lower, u * far, lower_top + side.offset.y, far, shade)
					} else {
						blank_column(screen, x, gap_end, wall_end)
					}
				}
				if solid {
					blank_column(screen, x, gap_top, gap_end)
					gap_end = gap_top
				}
				top, bottom = gap_top, gap_end
			}
			g_gap_top[x], g_gap_end[x] = top, bottom
			if top >= bottom {
				g_open_columns -= 1
			}
		}
		if wall != nil {
			g_gaps[wall.gap + x - first] = {u8(min(top, bottom)), u8(bottom)}
		}
		near += near_step
		u += u_step
	}
}

// How dark something is: by the light of its sector, and by how far away it is
@(private="file")
shade_of :: #force_inline proc "contextless" (light: i32, near: f32) -> ^[256]u8 {
	if g_camera.fixed >= 0 {
		return &g_colormaps[g_camera.fixed]
	}
	// Each 16 of light are two shades, and near things are up to 24 brighter: our choice.
	level := clamp(light + g_camera.flash, 0, 255) >> 4
	return &g_colormaps[clamp((15 - level) * 4 - i32(min(1280 * near, 24)), 0, SHADES - 1)]
}

@(private="file")
wall_column :: proc "contextless" (screen: ^Screen, x: int, from, end: i32, t: ^Texture, u, texture_top, far: f32, shade: ^[256]u8) {
	if from >= end || t.height == 0 {
		return
	}
	column := int(math.floor(u)) %% t.width
	pixels := t.pixels[column * t.height:][:t.height]
	step := i32(far / FOCUS * 65536)
	v := texture_top - (f32(MIDDLE_Y) - f32(from) - 0.5) * far / FOCUS
	high := i32(t.height) << 16
	at := i32(math.wrap(v, f32(t.height)) * 65536)
	if at >= high {
		at = 0
	}
	step %= high
	out := int(from) * WIDTH + x
	for _ in from ..< end {
		#no_bounds_check {
			screen[out] = shade[pixels[at >> 16]]
		}
		out += WIDTH
		at += step
		if at >= high {
			at -= high
		}
	}
}

@(private="file")
blank_column :: proc "contextless" (screen: ^Screen, x: int, from, end: i32) {
	for y in from ..< end {
		screen[int(y) * WIDTH + x] = 0
	}
}

// -- Floors, ceilings and the sky --

@(private="file")
plane_get :: proc "contextless" (sector, which: int, height: f32, light: i32) -> ^Plane {
	plane := &g_planes[sector][which]
	light := light
	light = clamp(light + g_camera.flash, 0, 255) >> 4
	if plane.frame == g_frame && plane.height == height && plane.light == light {
		return plane
	}
	plane.frame, plane.height, plane.light = g_frame, height, light
	size := abs(height)
	for y in 0 ..< VIEW_HEIGHT {
		rows := abs(f32(y) + 0.5 - MIDDLE_Y)
		plane.far[y] = i32(min(size * FOCUS / rows, 32000) * 65536)
		bright := i32(min(1280 * rows / (size * FOCUS), 24))
		plane.shades[y] = u8(clamp((15 - light) * 4 - bright, 0, SHADES - 1)) if g_camera.fixed < 0 else u8(g_camera.fixed)
	}
	return plane
}

@(private="file")
plane_column :: proc "contextless" (screen: ^Screen, x: int, from, end: i32, plane: ^Plane, flat: i32) {
	if from >= end {
		return
	}
	pixels := raw_data(g_flats[g_flat_now[flat]].pixels)
	ray := [2]i64{i64(g_rays[x].x), i64(g_rays[x].y)}
	eye_x, eye_y := i64(g_camera.at.x * 65536), i64(g_camera.at.y * 65536)
	out := int(from) * WIDTH + x
	for y in from ..< end {
		#no_bounds_check {
			far := i64(plane.far[y])
			east := (eye_x + (ray.x * far >> 16)) >> 16 & 63
			south := ~((eye_y + (ray.y * far >> 16)) >> 16) & 63
			screen[out] = g_colormaps[plane.shades[y]][pixels[south << 6 | east]]
		}
		out += WIDTH
	}
}

@(private="file")
sky_column :: proc "contextless" (screen: ^Screen, x: int, from, end: i32) {
	if from >= end || g_sky == nil {
		return
	}
	column := int(g_sky_columns[x]) %% g_sky.width
	pixels := g_sky.pixels[column * g_sky.height:][:g_sky.height]
	shade := &g_colormaps[max(g_camera.fixed, 0)]
	for y in from ..< end {
		// Its row 100 is the horizon.
		screen[int(y) * WIDTH + x] = shade[pixels[min(int(y) + 100 - MIDDLE_Y, g_sky.height - 1)]]
	}
}

g_sky: ^Texture

// -- Things, and walls with holes --

@(private="file")
things_draw :: proc "contextless" (screen: ^Screen) {
	g_seen_count = 0
	at := 0
	for thing, handle in dsa.pool_each(&g_things, &at) {
		if g_seen[thing.sector] != g_frame || handle == g_player.thing || g_seen_count == len(g_seen_things) {
			continue
		}
		p := to_view(thing.at)
		if p.y < 4 || abs(p.x) > p.y * 2 + 128 {
			continue
		}
		g_seen_things[g_seen_count] = {thing, p.x, p.y}
		g_seen_count += 1
	}
	seen := g_seen_things[:g_seen_count]
	dsa.sort(seen, proc "contextless" (a, b: ^Seen_Thing) -> bool {
		return a.z > b.z
	})
	for &s in seen {
		thing_draw(screen, &s)
	}
	for i := g_wall_count - 1; i >= 0; i -= 1 {
		if wall := &g_walls[i]; wall.texture != nil {
			holes_draw(screen, wall, wall.first)
		}
	}
}

@(private="file")
thing_draw :: proc "contextless" (screen: ^Screen, s: ^Seen_Thing) {
	thing := s.thing
	letter, is_bright := thing_stage(thing)
	frame := &g_sprites[thing.kind][letter]
	// Side 1 is its front, and they go on against the clock. DOOM Specs 5
	turn := math.angle_of(g_camera.at - thing.at) - thing.angle
	side := int(math.floor(turn * (8 / math.TAU) + 0.5)) & 7
	if frame.lumps[side] == 0 {
		return
	}
	picture, ok := picture_open(&g_wad.lumps[frame.lumps[side] - 1])
	if !ok {
		return
	}
	near := 1 / s.z
	scale := FOCUS * near
	left := f32(picture.width - picture.left) if side in frame.flips else f32(picture.left)
	x := MIDDLE_X + (s.x - left) * scale
	first := int(math.ceil(clamp(x, 0, WIDTH) - 0.5))
	end := int(math.ceil(clamp(x + f32(picture.width) * scale, 0, WIDTH) - 0.5))
	if first >= end {
		return
	}
	top := thing.z - g_camera.height + f32(picture.top)

	gaps: [WIDTH][2]i32
	for i in first ..< end {
		gaps[i] = {0, VIEW_HEIGHT}
	}
	for i := g_wall_count - 1; i >= 0; i -= 1 {
		wall := &g_walls[i]
		from, to := max(first, wall.first), min(end, wall.end)
		if from >= to {
			continue
		}
		// Is it behind the thing? If only one end of it is, the side of the line decides.
		if max(wall.near_first, wall.near_last) < near ||
		   min(wall.near_first, wall.near_last) < near && side_of(thing.at, wall.at, wall.along) == 0 {
			if wall.texture != nil {
				holes_draw(screen, wall, from)
			}
			continue
		}
		if !wall.solid && !wall.covers_top && !wall.covers_below {
			continue
		}
		for n in from ..< to {
			gap := g_gaps[wall.gap + n - wall.first]
			if wall.solid {
				gaps[n] = {0, 0}
				continue
			}
			if wall.covers_top {
				gaps[n][0] = max(gaps[n][0], i32(gap[0]))
			}
			if wall.covers_below {
				gaps[n][1] = min(gaps[n][1], i32(gap[1]))
			}
		}
	}

	shade := shade_of(g_level.sectors[thing.sector].light, near)
	if is_bright && g_camera.fixed < 0 {
		shade = &g_colormaps[0]
	}
	for n in first ..< end {
		column := clamp(int((f32(n) + 0.5 - x) / scale), 0, picture.width - 1)
		if side in frame.flips {
			column = picture.width - 1 - column
		}
		posts_draw(screen, n, gaps[n], &picture, column, top, near, shade, .Shadow in thing.flags)
	}
}

// One column of a picture in the world, or of what the player holds
@(private="file")
posts_draw :: proc "contextless" (screen: ^Screen, x: int, gap: [2]i32, picture: ^Picture, column: int, top, near: f32, shade: ^[256]u8, is_shadow: bool) {
	if gap[0] >= gap[1] {
		return
	}
	scale := FOCUS * near
	step := i32(65536 / scale)
	begin := f32(MIDDLE_Y) - top * scale
	at := column_start(picture, column)
	for _ in 0 ..< POSTS_MOST {
		row, pixels := post_next(picture, &at) or_break
		y_first := begin + f32(row) * scale
		y_end := y_first + f32(len(pixels)) * scale
		from := max(i32(math.ceil(clamp(y_first, -1, VIEW_HEIGHT) - 0.5)), gap[0])
		end := min(i32(math.ceil(clamp(y_end, -1, VIEW_HEIGHT) - 0.5)), gap[1])
		if from >= end {
			continue
		}
		if is_shadow {
			shadow_column(screen, x, from, end)
			continue
		}
		v := i32((f32(from) + 0.5 - y_first) / scale * 65536)
		out := int(from) * WIDTH + x
		for _ in from ..< end {
			screen[out] = shade[pixels[clamp(int(v >> 16), 0, len(pixels) - 1)]]
			out += WIDTH
			v += step
		}
	}
}

// Somebody who cannot be seen well: what is behind, a little darker and shaken
@(private="file")
shadow_column :: proc "contextless" (screen: ^Screen, x: int, from, end: i32) {
	for y in max(from, 1) ..< min(end, VIEW_HEIGHT - 1) {
		at := int(y) * WIDTH + x
		up := math.noise_2({f32(x) * 0.7 + f32(g_frame % 64), f32(y) * 0.7}) > 0
		screen[at] = g_colormaps[6][screen[at - WIDTH if up else at + WIDTH]]
	}
}

// Those columns of a wall with holes that are still to be drawn, from that one on
@(private="file")
holes_draw :: proc "contextless" (screen: ^Screen, wall: ^Wall, from: int) {
	t := wall.texture
	for x := wall.drawn_to - 1; x >= from; x -= 1 {
		gap := g_gaps[wall.gap + x - wall.first]
		if gap[0] >= gap[1] {
			continue
		}
		away := f32(x - wall.first)
		near := wall.near_first + wall.near_step * away
		far := 1 / near
		// It hangs in the opening once, and is not repeated. DOOM Specs 4-4
		top := max(row_of(min(wall.texture_top, wall.top), near), i32(gap[0]))
		end := min(row_of(max(wall.texture_top - f32(t.height), wall.bottom), near), i32(gap[1]))
		if top >= end {
			continue
		}
		column := int(math.floor((wall.u_first + wall.u_step * away) * far)) %% t.width
		pixels := t.pixels[column * t.height:][:t.height]
		shade := shade_of(wall.light, near)
		step := i32(far / FOCUS * 65536)
		v := i32((wall.texture_top - (f32(MIDDLE_Y) - f32(top) - 0.5) * far / FOCUS) * 65536)
		for y in top ..< end {
			row := clamp(int(v >> 16), 0, t.height - 1)
			at := column * t.height + row
			if len(t.solid) == 0 || t.solid[at / 8] & (1 << uint(at % 8)) != 0 {
				screen[int(y) * WIDTH + x] = shade[pixels[row]]
			}
			v += step
		}
	}
	wall.drawn_to = min(wall.drawn_to, from)
}

// What the player holds, in front of everything, at 1:1. Its picture says itself where it belongs on 320 by 200.
view_weapon_draw :: proc "contextless" (screen: ^Screen, lump: ^Lump, x, y: f32, light: i32, bright, is_shadow: bool) {
	picture, ok := picture_open(lump)
	if !ok {
		return
	}
	shade := shade_of(light, 1)
	if bright && g_camera.fixed < 0 {
		shade = &g_colormaps[0]
	}
	left := int(x) - picture.left
	// The middle of the view and that of the whole screen are not the same.
	top := 100 - y + f32(picture.top)
	for column in max(0, -left) ..< min(picture.width, WIDTH - left) {
		posts_draw(screen, left + column, {0, VIEW_HEIGHT}, &picture, column, top, 1 / FOCUS, shade, is_shadow)
	}
}
