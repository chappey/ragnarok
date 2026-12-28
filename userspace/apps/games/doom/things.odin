package doom

import "lib:dsa"
import "lib:math"

// Monsters, items, shots and all else that is not a wall: how they come, move, get hurt and go. What they want is in
// monsters.odin.

THINGS_MOST :: 3000 // our choice

Thing :: struct {
	kind:                Kind,
	sequence:            Sequence,
	way:                 i8, // where a monster walks, in eighths of a turn, or NO_WAY
	stage:               i16,
	left:                i16, // ticks of the stage
	steps:               i16, // before a monster turns
	patience:            i16, // how long it stays with its target, whoever else hurts it
	reaction:            i16, // before it attacks for the first time
	flags:               Flags,
	health:              i32,
	at, velocity:        Vector2,
	z, rise:             f32,
	angle:               f32,
	radius, height:      f32,
	floor, ceiling, low: f32, // of the room where it is
	sector:              i32,
	target:              dsa.Handle, // whom it wants to hurt. Of a shot: who fired it
	start:               Vector2,
	start_angle:         f32,
	died:                i32, // when
	ambush:              b32,
}

g_things: dsa.Pool(Thing, THINGS_MOST)

random :: proc "contextless" (low, high: int) -> i32 {
	return i32(math.random_int(&g_world.random, low, high))
}

// From -1 to 1, and more often near 0
random_spread :: proc "contextless" () -> f32 {
	return math.random_unit(&g_world.random) - math.random_unit(&g_world.random)
}

ON_FLOOR   :: min(f32)
ON_CEILING :: max(f32)

thing_new :: proc "contextless" (kind: Kind, at: Vector2, z: f32) -> (thing: ^Thing, handle: dsa.Handle) {
	info := &g_kinds[kind]
	sector := sector_at(at)
	new := Thing {
		kind     = kind,
		way      = NO_WAY,
		flags    = info.flags,
		health   = info.health,
		at       = at,
		z        = z,
		radius   = info.radius if info.radius > 0 else 20,
		height   = info.height if info.height > 0 else 16,
		floor    = g_level.sectors[sector].floor,
		ceiling  = g_level.sectors[sector].ceiling,
		sector   = sector,
		reaction = 8 if g_world.skill != .Nightmare else 0,
		start    = at,
	}
	new.low = new.floor
	if z == ON_FLOOR {
		new.z = new.floor
	} else if z == ON_CEILING {
		new.z = new.ceiling - new.height
	}
	ok: bool
	if handle, ok = dsa.pool_add(&g_things, new); !ok {
		return &g_nobody, {} // there are too many already
	}
	thing = dsa.pool_get(&g_things, handle)
	thing.sequence = .Stand if len(info.stages[.Stand]) > 0 else .Die
	thing.left = info.stages[thing.sequence][0].ticks
	return
}

@(private="file")
g_nobody: Thing // changes to it mean nothing

thing_stage :: proc "contextless" (thing: ^Thing) -> (letter: int, bright: bool) {
	stages := g_kinds[thing.kind].stages[thing.sequence]
	if len(stages) == 0 {
		return
	}
	c := stages[clamp(int(thing.stage), 0, len(stages) - 1)].letter
	return int(c - 'a') if c >= 'a' else int(c - 'A'), c >= 'a'
}

// Begins a sequence, at one of its frames
thing_play :: proc "contextless" (thing: ^Thing, self: dsa.Handle, sequence: Sequence, stage := 0) {
	stages := g_kinds[thing.kind].stages[sequence]
	if stage < len(stages) {
		thing.sequence, thing.stage = sequence, i16(stage)
		thing.left = stages[stage].ticks
		if stages[stage].act != .None {
			act_do(thing, self, stages[stage].act)
		}
		return
	}
	switch sequence {
	case .Stand, .Walk:
		if len(stages) > 0 {
			thing_play(thing, self, sequence)
		}
	case .Melee, .Shoot, .Pain:
		if .Charges in thing.flags {
			thing_play(thing, self, .Shoot, 2)
		} else {
			thing_play(thing, self, .Stand if thing.kind == .Player else .Walk)
		}
	case .Die, .Gib: dsa.pool_remove(&g_things, self)
	}
}

things_tick :: proc "contextless" () {
	at := 0
	for thing, handle in dsa.pool_each(&g_things, &at) {
		if thing.velocity != 0 || .Charges in thing.flags {
			thing_slide(thing, handle)
			if dsa.pool_get(&g_things, handle) == nil {
				continue
			}
			thing_slow(thing)
		}
		if thing.z != thing.floor || thing.rise != 0 || .Floats in thing.flags {
			thing_fall(thing, handle)
			if dsa.pool_get(&g_things, handle) == nil {
				continue
			}
		}
		if thing.left > 0 {
			thing.left -= 1
			if thing.left == 0 {
				thing_play(thing, handle, thing.sequence, int(thing.stage) + 1)
			}
		} else if .Corpse in thing.flags && .Monster in g_kinds[thing.kind].flags && g_world.skill == .Nightmare {
			monster_return(thing, handle)
		}
	}
}

@(private="file")
thing_slow :: proc "contextless" (thing: ^Thing) {
	if thing.flags & {.Missile, .Charges} != {} || thing.z > thing.floor {
		return // it flies
	}
	if .Corpse in thing.flags && thing.floor != g_level.sectors[thing.sector].floor && math.length(thing.velocity) > 0.25 {
		return // it slides on, down from the edge
	}
	if max(abs(thing.velocity.x), abs(thing.velocity.y)) < 1.0 / 16 && (thing.kind != .Player || !g_player.walks) {
		thing.velocity = 0
	} else {
		thing.velocity *= FRICTION
	}
}

// -- Harm --

hurt :: proc "contextless" (thing: ^Thing, self: dsa.Handle, damage: i32, by: dsa.Handle, from: Maybe(Vector2) = nil) {
	if .Shootable not_in thing.flags || thing.health <= 0 {
		return
	}
	if .Charges in thing.flags {
		thing.flags -= {.Charges}
		thing.velocity, thing.rise = 0, 0
	}
	damage := damage
	is_player := thing.kind == .Player
	if is_player && g_world.skill == .Easiest {
		damage = damage / 2
	}
	if from, ok := from.?; ok && .Ghost not_in thing.flags && !(by == g_player.thing && g_player.weapon == .Chainsaw) {
		away := thing.at - from
		direction := math.normalize(away) if away != 0 else Vector2{}
		thing.velocity += direction * f32(damage) * 12.5 / f32(max(g_kinds[thing.kind].mass, 1))
	}
	if is_player {
		damage = player_hurt(damage, by)
		if damage <= 0 {
			return
		}
	}
	thing.health -= damage
	if thing.health <= 0 {
		thing_die(thing, self, by)
		return
	}
	if random(0, 256) < g_kinds[thing.kind].pain_chance && .Charges not_in thing.flags {
		thing.flags += {.Was_Hit}
		thing_play(thing, self, .Pain)
	}
	thing.reaction = 0
	if .Monster in thing.flags && thing.patience == 0 && by != self {
		if other := dsa.pool_get(&g_things, by); other != nil && other.health > 0 {
			thing.target, thing.patience = by, 100
			if thing.sequence == .Stand {
				thing_play(thing, self, .Walk)
			}
		}
	}
}

@(private="file")
thing_die :: proc "contextless" (thing: ^Thing, self, by: dsa.Handle) {
	info := &g_kinds[thing.kind]
	if .Counts_As_Kill in thing.flags {
		g_world.kills += 1
	}
	thing.flags -= {.Shootable, .Floats, .Charges, .Counts_As_Kill}
	if thing.kind != .Lost_Soul {
		thing.flags -= {.No_Gravity}
	}
	thing.flags += {.Corpse}
	thing.died = i32(g_world.ticks)
	if thing.kind == .Barrel {
		// It is worth to know who began it, as what it does next hurts others.
		thing.kind, thing.target = .Barrel_Burst, by
		thing_play(thing, self, .Die)
		return
	}
	thing.height /= 4
	if thing.kind == .Player {
		player_die(by)
	}
	torn := thing.health < -info.health && len(info.stages[.Gib]) > 0
	thing_play(thing, self, .Gib if torn else .Die)
	thing.left = max(thing.left - i16(random(0, 4)), 1) if thing.left > 0 else thing.left
	#partial switch thing.kind {
	case .Zombie:   item_drop(thing, .Clip)
	case .Sergeant: item_drop(thing, .Shotgun)
	}
}

@(private="file")
item_drop :: proc "contextless" (thing: ^Thing, kind: Kind) {
	item, _ := thing_new(kind, thing.at, ON_FLOOR)
	item.flags += {.Dropped}
}

// Hurts all around, the more the nearer.
explode :: proc "contextless" (from: ^Thing, by: dsa.Handle, damage: i32) {
	at := 0
	for thing, handle in dsa.pool_each(&g_things, &at) {
		if .Shootable not_in thing.flags || thing.kind == .Spider || thing.kind == .Cyberdemon {
			continue
		}
		apart := math.abs_each(thing.at - from.at)
		away := i32(max(max(apart.x, apart.y) - thing.radius, 0))
		if away < damage && can_see(thing, from) {
			hurt(thing, handle, damage - away, by, from.at)
		}
	}
}

// -- Shots --

// From one thing at another one
shot_new :: proc "contextless" (thing: ^Thing, self: dsa.Handle, kind: Kind, target: ^Thing) {
	angle := math.angle_of(target.at - thing.at)
	if .Shadow in target.flags {
		angle += random_spread() * math.radians(f32(22.5))
	}
	speed := g_kinds[kind].speed * (2 if g_world.skill == .Nightmare && kind != .Rocket && kind != .Baron_Ball else 1)
	time := max(math.distance(thing.at, target.at) / speed, 1)
	shot_start(thing, self, kind, angle, (target.z - thing.z) / time, speed)
}

shot_start :: proc "contextless" (thing: ^Thing, self: dsa.Handle, kind: Kind, angle, rise, speed: f32) {
	shot, handle := thing_new(kind, thing.at, thing.z + 32)
	shot.target, shot.angle = self, angle
	shot.velocity, shot.rise = math.from_angle(angle) * speed, rise
	sound_at(g_kinds[kind].sees, thing.at)
	// At once a little way, so that nobody stands behind it
	if _, ok := thing_move(shot, handle, shot.at + shot.velocity / 2); !ok && dsa.pool_get(&g_things, handle) != nil {
		shot_burst(shot, handle)
	}
}

shot_burst :: proc "contextless" (thing: ^Thing, self: dsa.Handle) {
	thing.flags -= {.Missile}
	thing.velocity, thing.rise = 0, 0
	sound_at(g_kinds[thing.kind].dies, thing.at)
	#partial switch thing.kind {
	case .Plasma:   thing.kind = .Plasma_Burst
	case .Bfg_Ball: thing.kind = .Bfg_Burst
	}
	thing_play(thing, self, .Die)
}

puff_new :: proc "contextless" (at: Vector2, z, range: f32) {
	puff, handle := thing_new(.Puff, at, z + random_spread() * 4)
	puff.rise = 1
	puff.left = max(puff.left - i16(random(0, 4)), 1)
	if range <= MELEE_RANGE + 1 {
		thing_play(puff, handle, .Die, 2) // no spark from a fist
	}
}

blood_new :: proc "contextless" (at: Vector2, z: f32, damage: i32) {
	blood, handle := thing_new(.Blood, at, z + random_spread() * 4)
	blood.rise = 2
	if damage < 9 {
		thing_play(blood, handle, .Die, 2)
	} else if damage <= 12 {
		thing_play(blood, handle, .Die, 1)
	}
}

// -- The beginning of a level --

things_open :: proc "contextless" () {
	g_things, g_player.thing = {}, {}
	wanted: i16 = 1 << 0
	#partial switch g_world.skill {
	case .Hard, .Nightmare: wanted = 1 << 2
	case .Normal:           wanted = 1 << 1
	}
	for start in g_level.starts {
		at := Vector2{f32(start.x), f32(start.y)}
		angle := math.radians(f32(i32(start.angle) / 45 * 45))
		if start.type == 1 {
			thing, handle := thing_new(.Player, at, ON_FLOOR)
			thing.angle = angle
			dsa.pool_remove(&g_things, g_player.thing)
			g_player.thing = handle
			continue
		}
		// DOOM Specs 4-2-3
		if i16(start.options) & wanted == 0 || start.options & 16 != 0 {
			continue
		}
		for &info, kind in g_kinds {
			if info.type != i32(start.type) || kind == .Player || info.type == 0 {
				continue
			}
			thing, _ := thing_new(kind, at, ON_CEILING if .Hangs in info.flags else ON_FLOOR)
			thing.angle, thing.start_angle = angle, angle
			thing.ambush = start.options & 8 != 0
			if thing.left > 1 {
				thing.left = i16(random(1, int(thing.left) + 1)) // not all in step
			}
			g_world.kills_total += int(.Counts_As_Kill in info.flags)
			g_world.items_total += int(.Counts_As_Item in info.flags)
			break
		}
	}
	if dsa.pool_get(&g_things, g_player.thing) == nil {
		lump_refuse("THINGS")
	}
}

teleport_fog :: proc "contextless" (at: Vector2) {
	thing_new(.Teleport_Fog, at, ON_FLOOR)
	sound_at(.TELEPT, at)
}
