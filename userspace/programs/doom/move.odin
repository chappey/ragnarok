package doom

import "lib:dsa"
import "lib:math"

/*
Who can be where, and what is in the way of a shot or a look. A thing is a square that does not turn, as in DOOM Specs
4-2-2. Every line of the level is tried each time, which is enough: there are a thousand or two.
*/

STEP_MOST     :: 24.0 // how high a thing can walk up at once
CROSSED_MOST  :: 16
GRAVITY       :: 1.0
FRICTION      :: 0.90625 // what is left of a speed after a tick on the ground
SPEED_MOST    :: 30.0

// What there is at a place for a thing
Spot :: struct {
	ok:                  bool, // nothing solid is there. It may still be too low, or too high up
	floor, ceiling, low: f32, // `low` is the lowest floor that it would touch
	line:                i32, // what was in the way, or -1
	hit:                 dsa.Handle, // whom
	ceiling_line:        i32, // the one that makes the ceiling low, or -1
	crossed:             [CROSSED_MOST]i32, // lines that do something
	crossed_count:       int,
}

box_of :: #force_inline proc "contextless" (p: Vector2, radius: f32) -> math.Box2 {
	return {p - radius, p + radius}
}

// Does the line go through the inside of the box?
line_in_box :: proc "contextless" (line: ^Line, box: math.Box2) -> bool {
	if box.high.x <= line.box.low.x || box.low.x >= line.box.high.x || box.high.y <= line.box.low.y || box.low.y >= line.box.high.y {
		return false
	}
	along := line.b - line.a
	first := side_of(box.low, line.a, along)
	return side_of(box.high, line.a, along) != first || side_of({box.low.x, box.high.y}, line.a, along) != first ||
	       side_of({box.high.x, box.low.y}, line.a, along) != first
}

spot_check :: proc "contextless" (thing: ^Thing, self: dsa.Handle, p: Vector2) -> (spot: Spot) {
	if .Item not_in thing.flags && .Ghost not_in thing.flags {
		at := 0
		for other, handle in dsa.pool_each(&g_things, &at) {
			reach := thing.radius + other.radius
			if other.flags & {.Solid, .Shootable, .Item} == {} || handle == self ||
			   abs(other.at.x - p.x) >= reach || abs(other.at.y - p.y) >= reach {
				continue
			}
			if touch(thing, self, other, handle) {
				return {ok = false, line = -1, ceiling_line = -1, hit = handle}
			}
		}
	}
	return spot_lines(thing, p, .Ghost in thing.flags)
}

// Only what the lines and floors have to say. With `anyhow` no wall is in the way.
spot_lines :: proc "contextless" (thing: ^Thing, p: Vector2, anyhow: bool) -> (spot: Spot) {
	sector := &g_level.sectors[sector_at(p)]
	spot = {ok = true, floor = sector.floor, ceiling = sector.ceiling, low = sector.floor, line = -1, ceiling_line = -1}
	box := box_of(p, thing.radius)
	for &line, i in g_level.lines {
		if !line_in_box(&line, box) {
			continue
		}
		if line.sectors[1] < 0 {
			if anyhow {
				continue
			}
			spot.ok, spot.line = false, i32(i)
			return
		}
		if !anyhow && .Missile not_in thing.flags &&
		   (.Blocks in line.flags || .Blocks_Monsters in line.flags && thing.kind != .Player) && thing.flags & {.Corpse, .Dropped} == {} {
			spot.ok, spot.line = false, i32(i)
			return
		}
		opening := line_opening(&line)
		if opening.top < spot.ceiling {
			spot.ceiling, spot.ceiling_line = opening.top, i32(i)
		}
		if opening.bottom > spot.floor {
			spot.floor = opening.bottom
			spot.line = i32(i)
		}
		spot.low = min(spot.low, opening.low)
		if line.special != 0 && spot.crossed_count < CROSSED_MOST {
			spot.crossed[spot.crossed_count] = i32(i)
			spot.crossed_count += 1
		}
	}
	return
}

// Two things are at the same place. True if that stops the one that moves.
@(private="file")
touch :: proc "contextless" (thing: ^Thing, self: dsa.Handle, other: ^Thing, handle: dsa.Handle) -> bool {
	switch {
	case .Charges in thing.flags:
		if .Solid not_in other.flags {
			return false
		}
		thing.flags -= {.Charges}
		thing.velocity, thing.rise = 0, 0
		hurt(other, handle, random(1, 9) * g_kinds[thing.kind].damage, self, thing.at)
		thing_play(thing, self, .Stand)
		return true
	case .Missile in thing.flags:
		if thing.z > other.z + other.height || thing.z + thing.height < other.z || handle == thing.target {
			return false
		}
		if .Shootable not_in other.flags {
			return .Solid in other.flags
		}
		// Those of one sort do not hurt each other with what they throw.
		if from := dsa.pool_get(&g_things, thing.target); from == nil || from.kind != other.kind || other.kind == .Player {
			hurt(other, handle, random(1, 9) * g_kinds[thing.kind].damage, thing.target, thing.at)
		}
		return true
	case .Item in other.flags:
		if thing.kind == .Player {
			item_take(thing, other, handle)
		}
		return false
	}
	return .Solid in other.flags && thing.flags & {.Corpse, .Dropped} == {}
}

// Moves a thing if it can be there, and sets off what it walks over.
thing_move :: proc "contextless" (thing: ^Thing, self: dsa.Handle, to: Vector2) -> (spot: Spot, ok: bool) {
	spot = spot_check(thing, self, to)
	if !spot.ok || dsa.pool_get(&g_things, self) == nil {
		return spot, false
	}
	if .Ghost not_in thing.flags {
		if spot.ceiling - spot.floor < thing.height || spot.ceiling - thing.z < thing.height || spot.floor - thing.z > STEP_MOST {
			return spot, false
		}
		if thing.flags & {.Floats, .Missile, .Corpse, .Dropped} == {} && thing.kind != .Player && spot.floor - spot.low > STEP_MOST {
			spot.line = -1
			return spot, false // nobody jumps down by himself
		}
	}
	from := thing.at
	thing.at = to
	thing.floor, thing.ceiling, thing.low = spot.floor, spot.ceiling, spot.low
	thing.sector = sector_at(to)
	if thing.flags & {.Ghost, .Missile, .Corpse, .Dropped} == {} {
		for i in 0 ..< spot.crossed_count {
			line := &g_level.lines[spot.crossed[i]]
			along := line.b - line.a
			was := side_of(from, line.a, along)
			if was != side_of(to, line.a, along) {
				line_cross(line, was, thing, self)
			}
		}
	}
	return spot, true
}

// One tick of what it has as speed
thing_slide :: proc "contextless" (thing: ^Thing, self: dsa.Handle) {
	thing.velocity = math.clamp_each(thing.velocity, Vector2(-SPEED_MOST), Vector2(SPEED_MOST))
	// In parts that are smaller than itself, so that nothing jumps through a wall
	most := max(abs(thing.velocity.x), abs(thing.velocity.y))
	reach := max(thing.radius * 0.5, 4)
	parts := int(most / reach) + 1
	part := thing.velocity / f32(parts)
	for _ in 0 ..< parts {
		spot, ok := thing_move(thing, self, thing.at + part)
		if ok {
			if thing.velocity == 0 {
				return // it is somewhere else now
			}
			continue
		}
		if dsa.pool_get(&g_things, self) == nil || thing.velocity == 0 {
			return
		}
		if .Missile in thing.flags {
			// One that flies into the sky is gone.
			if spot.ok && spot.ceiling_line >= 0 && spot.ceiling - thing.z < thing.height {
				line := &g_level.lines[spot.ceiling_line]
				if g_level.sectors[line.sectors[0]].ceiling_flat == g_sky_flat && g_level.sectors[line.sectors[1]].ceiling_flat == g_sky_flat {
					dsa.pool_remove(&g_things, self)
					return
				}
			}
			if spot.line >= 0 {
				line_shot(&g_level.lines[spot.line], thing.target)
			}
			shot_burst(thing, self)
			return
		}
		if thing.kind != .Player {
			if .Charges not_in thing.flags {
				thing.velocity = 0
			} else {
				thing.flags -= {.Charges}
				thing.velocity, thing.rise = 0, 0
				thing_play(thing, self, .Walk)
			}
			return
		}
		wall_slide(thing, self, part, spot)
		return
	}
}

// The player is stopped by a wall: goes up to it, and then along it as far as the direction allows.
@(private="file")
wall_slide :: proc "contextless" (thing: ^Thing, self: dsa.Handle, by: Vector2, spot: Spot) {
	low, high := f32(0), f32(1)
	from := thing.at
	for _ in 0 ..< 4 {
		half := (low + high) / 2
		if there := spot_check(thing, self, from + by * half); there.ok && there.floor - thing.z <= STEP_MOST && there.ceiling - thing.z >= thing.height && there.ceiling - there.floor >= thing.height {
			low = half
		} else {
			high = half
		}
	}
	if low > 0 {
		thing_move(thing, self, from + by * low)
	}
	left := by * (1 - low)
	line := spot.line if spot.line >= 0 else spot.ceiling_line
	if line >= 0 {
		wall := &g_level.lines[line]
		along := math.project(left, wall.b - wall.a)
		if _, ok := thing_move(thing, self, thing.at + along); ok {
			thing.velocity = math.project(thing.velocity, wall.b - wall.a)
			return
		}
	}
	if _, ok := thing_move(thing, self, thing.at + {left.x, 0}); ok && left.x != 0 {
		thing.velocity.y = 0
	} else if _, ok = thing_move(thing, self, thing.at + {0, left.y}); ok && left.y != 0 {
		thing.velocity.x = 0
	} else {
		thing.velocity = 0
	}
}

// Up and down
thing_fall :: proc "contextless" (thing: ^Thing, self: dsa.Handle) {
	thing.z += thing.rise
	if .Floats in thing.flags && .Charges not_in thing.flags {
		if target := dsa.pool_get(&g_things, thing.target); target != nil {
			away := math.distance(target.at, thing.at)
			higher := target.z + thing.height / 2 - thing.z
			if away < abs(higher) * 3 {
				thing.z += math.sign(higher) * 4
			}
		}
	}
	if thing.z <= thing.floor {
		if thing.kind == .Player && thing.z < thing.floor { // up a step: the eyes follow
			g_player.view_height -= thing.floor - thing.z
			g_player.dip = (VIEW_EYE - g_player.view_height) / 8
		}
		if .Charges in thing.flags {
			thing.rise = -thing.rise
		} else if thing.rise < 0 {
			if thing.kind == .Player && thing.rise < -8 * GRAVITY && thing.health > 0 {
				g_player.dip = thing.rise / 8
				sound_at(.OOF, thing.at)
			}
			thing.rise = 0
		}
		thing.z = thing.floor
		if .Missile in thing.flags {
			shot_burst(thing, self)
			return
		}
	} else if .No_Gravity not_in thing.flags {
		thing.rise -= GRAVITY * (2 if thing.rise == 0 else 1)
	}
	if thing.z + thing.height > thing.ceiling {
		thing.rise = min(thing.rise, 0) if .Charges not_in thing.flags else -thing.rise
		thing.z = thing.ceiling - thing.height
		if .Missile in thing.flags {
			if g_level.sectors[thing.sector].ceiling_flat == g_sky_flat {
				dsa.pool_remove(&g_things, self)
			} else {
				shot_burst(thing, self)
			}
		}
	}
}

// -- Looks and shots --

// Is there a straight way between two things that light could take?
can_see :: proc "contextless" (from, to: ^Thing) -> bool {
	count := len(g_level.sectors)
	bit := int(from.sector) * count + int(to.sector)
	if bit / 8 < len(g_level.reject) && g_level.reject[bit / 8] & (1 << uint(bit % 8)) != 0 {
		return false
	}
	eye := from.z + from.height * 0.75
	top, bottom := to.z + to.height - eye, to.z - eye // of what is still seen, at the place of the other one
	by := to.at - from.at
	low, high := math.min_each(from.at, to.at), math.max_each(from.at, to.at)
	for &line in g_level.lines {
		if line.box.low.x > high.x || line.box.high.x < low.x || line.box.low.y > high.y || line.box.high.y < low.y {
			continue
		}
		along := line.b - line.a
		if side_of(from.at, line.a, along) == side_of(to.at, line.a, along) || side_of(line.a, from.at, by) == side_of(line.b, from.at, by) {
			continue
		}
		if line.sectors[1] < 0 || .Two_Sided not_in line.flags {
			return false
		}
		opening := line_opening(&line)
		if opening.bottom >= opening.top {
			return false
		}
		t, _, ok := math.lines_cross(from.at, by, line.a, along)
		if !ok || t <= 0 {
			continue
		}
		top = min(top, (opening.top - eye) / t)
		bottom = max(bottom, (opening.bottom - eye) / t)
		if top <= bottom {
			return false
		}
	}
	return true
}

// Something that a ray meets
Meeting :: struct {
	t:     f32, // how far, 1 is its end
	line:  i32, // or -1
	thing: dsa.Handle,
}

MEETINGS_MOST :: 256
@(private="file")
g_meetings: [MEETINGS_MOST]Meeting

// All lines, and things that can be hurt, on the way, the nearest first
ray_meet :: proc "contextless" (from, by: Vector2, self: dsa.Handle, with_things: bool) -> []Meeting {
	count := 0
	low, high := math.min_each(from, from + by), math.max_each(from, from + by)
	for &line, i in g_level.lines {
		if line.box.low.x > high.x || line.box.high.x < low.x || line.box.low.y > high.y || line.box.high.y < low.y || count == MEETINGS_MOST {
			continue
		}
		along := line.b - line.a
		if side_of(line.a, from, by) == side_of(line.b, from, by) {
			continue
		}
		t, _, ok := math.lines_cross(from, by, line.a, along)
		if ok && t > 0 && t <= 1 {
			g_meetings[count] = {t = t, line = i32(i)}
			count += 1
		}
	}
	if with_things {
		size := math.dot(by, by)
		at := 0
		for thing, handle in dsa.pool_each(&g_things, &at) {
			if .Shootable not_in thing.flags || handle == self || count == MEETINGS_MOST {
				continue
			}
			t := math.dot(thing.at - from, by) / size
			if t > 0 && t <= 1 && math.distance_squared(from + by * t, thing.at) < thing.radius * thing.radius {
				g_meetings[count] = {t = t, line = -1, thing = handle}
				count += 1
			}
		}
	}
	dsa.sort(g_meetings[:count], proc "contextless" (a, b: ^Meeting) -> bool {
		return a.t < b.t
	})
	return g_meetings[:count]
}

AIM_SLOPE :: 100.0 / 160 // as far up and down as the player sees

// Whom a shot in that direction would hit, whatever the height, and how steep it has to be for that
aim :: proc "contextless" (thing: ^Thing, self: dsa.Handle, angle, range: f32) -> (slope: f32, target: dsa.Handle, ok: bool) {
	eye := thing.z + thing.height / 2 + 8
	top, bottom := f32(AIM_SLOPE), f32(-AIM_SLOPE)
	for m in ray_meet(thing.at, math.from_angle(angle) * range, self, true) {
		away := m.t * range
		if m.line >= 0 {
			line := &g_level.lines[m.line]
			if .Two_Sided not_in line.flags || line.sectors[1] < 0 {
				return
			}
			opening := line_opening(line)
			if opening.bottom >= opening.top {
				return
			}
			top = min(top, (opening.top - eye) / away)
			bottom = max(bottom, (opening.bottom - eye) / away)
			if top <= bottom {
				return
			}
			continue
		}
		other := dsa.pool_get(&g_things, m.thing)
		high, low := (other.z + other.height - eye) / away, (other.z - eye) / away
		if high < bottom || low > top {
			continue
		}
		return (min(high, top) + max(low, bottom)) / 2, m.thing, true
	}
	return
}

// A shot that arrives at once
shoot :: proc "contextless" (thing: ^Thing, self: dsa.Handle, angle, range, slope: f32, damage: i32) -> (hit: bool) {
	eye := thing.z + thing.height / 2 + 8
	from, by := thing.at, math.from_angle(angle) * range
	for m in ray_meet(from, by, self, true) {
		away := m.t * range
		height := eye + slope * away
		// A little in front of what it hits
		back := max(away - (4 if m.line >= 0 else 10), 0) / range
		if m.line >= 0 {
			line := &g_level.lines[m.line]
			line_shot(line, self)
			if .Two_Sided in line.flags && line.sectors[1] >= 0 {
				opening := line_opening(line)
				if height > opening.bottom && height < opening.top {
					continue
				}
			}
			front := &g_level.sectors[line.sectors[0]]
			if front.ceiling_flat == g_sky_flat {
				if height > front.ceiling || line.sectors[1] >= 0 && g_level.sectors[line.sectors[1]].ceiling_flat == g_sky_flat {
					return
				}
			}
			puff_new(from + by * back, eye + slope * back * range, range)
			return
		}
		other := dsa.pool_get(&g_things, m.thing)
		if other == nil || height > other.z + other.height || height < other.z {
			continue
		}
		if .No_Blood in other.flags {
			puff_new(from + by * back, height, range)
		} else {
			blood_new(from + by * back, height, damage)
		}
		hurt(other, m.thing, damage, self, from)
		return true
	}
	return
}

// The player tries what is right in front: a switch, a door.
use :: proc "contextless" (thing: ^Thing, self: dsa.Handle) {
	for m in ray_meet(thing.at, math.from_angle(thing.angle) * 64, self, false) {
		line := &g_level.lines[m.line]
		if line.special != 0 {
			line_use(line, side_of(thing.at, line.a, line.b - line.a), thing, self)
			return
		}
		if line.sectors[1] < 0 {
			sound_at(.NOWAY, thing.at)
			return
		}
		if opening := line_opening(line); opening.top <= opening.bottom {
			sound_at(.NOWAY, thing.at)
			return
		}
	}
}
