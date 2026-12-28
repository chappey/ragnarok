package doom

import "lib:dsa"
import "lib:math"

// What monsters want: they wait until they see or hear the player, walk there in eight directions, and attack from
// time to time.

NO_WAY      :: 8
MELEE_RANGE :: 64.0
SHOT_RANGE  :: 2048.0
RETURN_TIME :: 12 * RATE // until a dead one is back in a nightmare

act_do :: proc "contextless" (thing: ^Thing, self: dsa.Handle, act: Act) {
	info := &g_kinds[thing.kind]
	target := dsa.pool_get(&g_things, thing.target)
	switch act {
	case .None:
	case .Look:  look(thing, self)
	case .Chase: chase(thing, self)
	case .Face:  face(thing, target)
	case .Shoot_Pistol:
		if target != nil {
			face(thing, target)
			bullets(thing, self, 1)
		}
	case .Shoot_Shotgun, .Shoot_Spider:
		if target != nil {
			face(thing, target)
			bullets(thing, self, 3)
		}
	case .Shoot_Imp, .Shoot_Baron, .Shoot_Cacodemon:
		if target == nil {
			return
		}
		face(thing, target)
		if in_melee(thing, target) {
			sound_at(info.attacks, thing.at)
			damage := random(1, 9) * 3
			#partial switch act {
			case .Shoot_Baron:     damage = random(1, 9) * 10
			case .Shoot_Cacodemon: damage = random(1, 7) * 10
			}
			hurt(target, thing.target, damage, self, thing.at)
			return
		}
		shot_new(thing, self, .Imp_Ball if act == .Shoot_Imp else .Baron_Ball if act == .Shoot_Baron else .Caco_Ball, target)
	case .Shoot_Rocket:
		if target != nil {
			face(thing, target)
			shot_new(thing, self, .Rocket, target)
		}
	case .Bite:
		if target != nil {
			face(thing, target)
			if in_melee(thing, target) {
				hurt(target, thing.target, random(1, 11) * 4, self, thing.at)
			}
		}
	case .Charge:
		if target != nil {
			sound_at(info.attacks, thing.at)
			face(thing, target)
			CHARGE_SPEED :: 20.0
			thing.flags += {.Charges}
			thing.velocity = math.from_angle(thing.angle) * CHARGE_SPEED
			time := max(math.distance(thing.at, target.at) / CHARGE_SPEED, 1)
			thing.rise = (target.z + target.height / 2 - thing.z) / time
		}
	case .Keep_Shooting:
		face(thing, target)
		if target == nil || target.health <= 0 || random(0, 256) < 10 && !can_see(thing, target) {
			thing_play(thing, self, .Walk)
		} else {
			thing.stage = 0 // the next one is the first shot again
		}
	case .Cry:      sound_at(info.cries, thing.at)
	case .Scream:   sound_at(info.dies, thing.at)
	case .Splatter: sound_at(.SLOP, thing.at)
	case .Fall:     thing.flags -= {.Solid}
	case .Boss_Dies: boss_dies(thing)
	case .Explode:   explode(thing, thing.target, 128)
	case .Hoof, .Metal:
		sound_at(.HOOF if act == .Hoof else .METAL, thing.at)
		chase(thing, self)
	case .Bfg_Spray: bfg_spray(thing)
	}
}

@(private="file")
face :: proc "contextless" (thing, target: ^Thing) {
	if target != nil {
		thing.ambush = false
		thing.angle = math.angle_of(target.at - thing.at)
		if .Shadow in target.flags {
			thing.angle += random_spread() * math.radians(f32(45))
		}
	}
}

@(private="file")
in_melee :: proc "contextless" (thing, target: ^Thing) -> bool {
	return math.distance(thing.at, target.at) < MELEE_RANGE - 20 + target.radius && can_see(thing, target)
}

@(private="file")
bullets :: proc "contextless" (thing: ^Thing, self: dsa.Handle, count: int) {
	sound_at(g_kinds[thing.kind].attacks, thing.at)
	slope, _, _ := aim(thing, self, thing.angle, SHOT_RANGE)
	for _ in 0 ..< count {
		shoot(thing, self, thing.angle + random_spread() * math.radians(f32(22.5)), SHOT_RANGE, slope, 3 * random(1, 6))
	}
}

// Does it notice the player?
@(private="file")
notice :: proc "contextless" (thing: ^Thing, all_around: bool) -> bool {
	player := dsa.pool_get(&g_things, g_player.thing)
	if player == nil || player.health <= 0 || !can_see(thing, player) {
		return false
	}
	if !all_around && math.distance(thing.at, player.at) > MELEE_RANGE {
		// Nobody has eyes in the back.
		if math.dot(player.at - thing.at, math.from_angle(thing.angle)) < 0 {
			return false
		}
	}
	thing.target = g_player.thing
	return true
}

@(private="file")
look :: proc "contextless" (thing: ^Thing, self: dsa.Handle) {
	thing.patience = 0
	heard := g_level.sectors[thing.sector].noise >= 0
	if player := dsa.pool_get(&g_things, g_player.thing); heard && player != nil && player.health > 0 && (!thing.ambush || can_see(thing, player)) {
		thing.target = g_player.thing
	} else if !notice(thing, false) {
		return
	}
	if noise := g_kinds[thing.kind].sees; noise != .None {
		// Those that are many have several voices.
		#partial switch noise {
		case .POSIT1, .POSIT2: noise = Noise(int(Noise.POSIT1) + int(random(0, 3)))
		case .BGSIT1:          noise = Noise(int(Noise.BGSIT1) + int(random(0, 2)))
		}
		if thing.kind == .Spider || thing.kind == .Cyberdemon {
			sound_everywhere(noise)
		} else {
			sound_at(noise, thing.at)
		}
	}
	thing_play(thing, self, .Walk)
}

@(private="file")
chase :: proc "contextless" (thing: ^Thing, self: dsa.Handle) {
	info := &g_kinds[thing.kind]
	if thing.reaction > 0 {
		thing.reaction -= 1
	}
	target := dsa.pool_get(&g_things, thing.target)
	if thing.patience > 0 {
		if target == nil || target.health <= 0 {
			thing.patience = 0
		} else {
			thing.patience -= 1
		}
	}
	// It turns to where it walks, an eighth at a time.
	if thing.way < NO_WAY {
		wanted := f32(thing.way) * math.TAU / 8
		if off := math.angle_difference(thing.angle, wanted); abs(off) > 0.01 {
			thing.angle += clamp(off, -math.TAU / 8, math.TAU / 8)
		}
	}
	if target == nil || .Shootable not_in target.flags || target.health <= 0 {
		if !notice(thing, true) {
			thing.target = {}
			thing_play(thing, self, .Stand)
		}
		return
	}
	is_fast := g_world.skill == .Nightmare
	if .Has_Attacked in thing.flags {
		thing.flags -= {.Has_Attacked}
		if !is_fast {
			way_choose(thing, self, target)
		}
		return
	}
	if len(info.stages[.Melee]) > 0 && in_melee(thing, target) {
		if thing.kind != .Imp && thing.kind != .Baron {
			sound_at(info.attacks, thing.at)
		}
		thing_play(thing, self, .Melee)
		return
	}
	if len(info.stages[.Shoot]) > 0 && (is_fast || thing.steps == 0) && wants_to_shoot(thing, target) {
		thing_play(thing, self, .Shoot)
		thing.flags += {.Has_Attacked}
		return
	}
	thing.steps -= 1
	if thing.steps < 0 || !walk(thing, self) {
		way_choose(thing, self, target)
	}
	if random(0, 256) < 3 {
		sound_at(info.idles, thing.at)
	}
}

// The nearer the target, the more often
@(private="file")
wants_to_shoot :: proc "contextless" (thing, target: ^Thing) -> bool {
	if !can_see(thing, target) {
		return false
	}
	if .Was_Hit in thing.flags {
		thing.flags -= {.Was_Hit}
		return true
	}
	if thing.reaction > 0 {
		return false
	}
	away := math.distance(thing.at, target.at) - 64
	if len(g_kinds[thing.kind].stages[.Melee]) == 0 {
		away -= 128
	}
	#partial switch thing.kind {
	case .Cyberdemon, .Spider, .Lost_Soul: away /= 2
	}
	return random(0, 256) >= i32(min(away, 160 if thing.kind == .Cyberdemon else 200))
}

@(private="file", rodata)
g_ways := [8]Vector2{{1, 0}, {0.7071, 0.7071}, {0, 1}, {-0.7071, 0.7071}, {-1, 0}, {-0.7071, -0.7071}, {0, -1}, {0.7071, -0.7071}}

// One step its way. A door that is there opens.
@(private="file")
walk :: proc "contextless" (thing: ^Thing, self: dsa.Handle) -> bool {
	if thing.way >= NO_WAY {
		return false
	}
	speed := g_kinds[thing.kind].speed
	spot, ok := thing_move(thing, self, thing.at + g_ways[thing.way] * speed)
	if ok {
		if .Floats not_in thing.flags {
			thing.z = thing.floor
		}
		return true
	}
	if spot.ok && .Floats in thing.flags && spot.ceiling - spot.floor >= thing.height {
		thing.z += 4 if thing.z < spot.floor else -4
		return true
	}
	opened := false
	for i in 0 ..< spot.crossed_count {
		line := &g_level.lines[spot.crossed[i]]
		if line_use(line, side_of(thing.at, line.a, line.b - line.a), thing, self) {
			opened = true
		}
	}
	if !opened && spot.line >= 0 && g_level.lines[spot.line].special != 0 {
		line := &g_level.lines[spot.line]
		opened = line_use(line, side_of(thing.at, line.a, line.b - line.a), thing, self)
	}
	return opened
}

// Straight to the target if it can, then along the longer way, then anything but back
@(private="file")
way_choose :: proc "contextless" (thing: ^Thing, self: dsa.Handle, target: ^Thing) {
	try :: proc "contextless" (thing: ^Thing, self: dsa.Handle, way: int) -> bool {
		thing.way = i8(way)
		if way == NO_WAY || !walk(thing, self) {
			return false
		}
		thing.steps = i16(random(0, 16))
		return true
	}
	NARROW :: 10.0 // that near it is the same column or row
	off := target.at - thing.at
	back := (int(thing.way) + 4) % 8 if thing.way < NO_WAY else NO_WAY
	east := 0 if off.x > NARROW else 4 if off.x < -NARROW else NO_WAY
	north := 2 if off.y > NARROW else 6 if off.y < -NARROW else NO_WAY
	if east != NO_WAY && north != NO_WAY {
		between := (1 if north == 2 else 7) if east == 0 else (3 if north == 2 else 5)
		if between != back && try(thing, self, between) {
			return
		}
	}
	first, second := east, north
	if abs(off.y) > abs(off.x) || random(0, 256) > 200 {
		first, second = north, east
	}
	was := (back + 4) % 8 if back != NO_WAY else NO_WAY
	if first != back && try(thing, self, first) || second != back && try(thing, self, second) || was != NO_WAY && try(thing, self, was) {
		return
	}
	from, step := int(random(0, 8)), 1 if random(0, 2) == 0 else 7
	for i in 0 ..< 8 {
		way := (from + i * step) % 8
		if way != back && try(thing, self, way) {
			return
		}
	}
	if !try(thing, self, back) {
		thing.way = NO_WAY // it cannot move at all
	}
}

// A shot is heard from sector to sector, wherever there is an opening. It gets through one line that dampens it, but
// not through two. DOOM Specs 4-3-1
noise_make :: proc "contextless" (from: i32) {
	@(static) waiting: [4096]i32
	now := i32(g_world.ticks)
	count := 1
	waiting[0] = from
	g_level.sectors[from].noise, g_level.sectors[from].noise_lines = now, 0
	for count > 0 {
		count -= 1
		here := waiting[count]
		sector := &g_level.sectors[here]
		for index in g_level.around[here] {
			line := &g_level.lines[index]
			if line.sectors[1] < 0 || .Two_Sided not_in line.flags {
				continue
			}
			if opening := line_opening(line); opening.top <= opening.bottom {
				continue
			}
			lines := sector.noise_lines + i32(.Blocks_Sound in line.flags)
			beyond := sector_beyond(line, here)
			other := &g_level.sectors[beyond]
			if lines > 1 || other.noise == now && other.noise_lines <= lines || count == len(waiting) {
				continue
			}
			other.noise, other.noise_lines = now, lines
			waiting[count] = beyond
			count += 1
		}
	}
}

// In a nightmare the dead come back to where they were at first.
monster_return :: proc "contextless" (thing: ^Thing, self: dsa.Handle) {
	if i32(g_world.ticks) - thing.died < RETURN_TIME || g_world.ticks % 32 != 0 || random(0, 256) > 4 {
		return
	}
	new, handle := thing_new(thing.kind, thing.start, ON_FLOOR)
	if handle == {} {
		return
	}
	new.angle, new.start_angle, new.ambush = thing.start_angle, thing.start_angle, thing.ambush
	new.flags -= {.Counts_As_Kill}
	if spot := spot_check(new, handle, new.at); !spot.ok {
		dsa.pool_remove(&g_things, handle)
		return
	}
	teleport_fog(thing.at)
	teleport_fog(new.at)
	dsa.pool_remove(&g_things, self)
}

// The end of an episode: once the last of its bosses is dead, something opens or it is over.
@(private="file")
boss_dies :: proc "contextless" (thing: ^Thing) {
	boss: Kind
	switch g_level.episode {
	case 1: boss = .Baron
	case 2: boss = .Cyberdemon
	case 3: boss = .Spider
	case 4: boss = .Cyberdemon if g_level.map_number == 6 else .Spider
	}
	if thing.kind != boss || g_level.map_number != 8 && !(g_level.episode == 4 && g_level.map_number == 6) {
		return
	}
	at := 0
	for other in dsa.pool_each(&g_things, &at) {
		if other.kind == boss && other.health > 0 {
			return
		}
	}
	switch {
	case g_level.episode == 1 || g_level.episode == 4 && g_level.map_number == 8: sectors_do(666, {does = .Floor, to = .Lowest_Floor, speed = 1})
	case g_level.episode == 4: sectors_do(666, {does = .Door_Open, speed = 8})
	case: level_exit(false)
	}
}
