package doom

import "lib:dsa"
import "lib:math"

// What the player holds: how it looks, and what it does when it is fired.

Weapon :: enum u8 {
	Fist,
	Pistol,
	Shotgun,
	Chaingun,
	Launcher,
	Plasma,
	Bfg,
	Chainsaw,
}

Weapon_State :: enum u8 {
	Up, // on its way up
	Ready,
	Fires,
	Down,
}

Weapon_Act :: enum u8 {
	None,
	Punch, Pistol, Shotgun, Chaingun, Rocket, Plasma, Bfg_Noise, Bfg, Saw,
	Flash,
	Again, // goes on from the start if the player still wants to
}

Weapon_Stage :: struct {
	letter: u8, // 0: it is not to be seen
	ticks:  i16,
	act:    Weapon_Act,
}

Weapon_Info :: struct {
	sprite, flash: string,
	ammo:          Ammo,
	uses:          i32, // of it
	ready:         []Weapon_Stage,
	fires:         []Weapon_Stage,
	flashes:       []Weapon_Stage,
}

@(rodata)
g_weapons := [Weapon]Weapon_Info {
	.Fist = {"PUNG", "", .None, 0, {{'A', 1, .None}}, {{'B', 4, .None}, {'C', 4, .Punch}, {'D', 5, .None}, {'C', 4, .None}, {'B', 5, .Again}}, nil},
	.Pistol = {"PISG", "PISF", .Bullets, 1, {{'A', 1, .None}}, {{'A', 4, .None}, {'B', 6, .Pistol}, {'C', 4, .None}, {'B', 5, .Again}}, {{'A', 7, .None}}},
	.Shotgun = {"SHTG", "SHTF", .Shells, 1, {{'A', 1, .None}},
		{{'A', 3, .None}, {'A', 7, .Shotgun}, {'B', 5, .None}, {'C', 5, .None}, {'D', 4, .None}, {'C', 5, .None}, {'B', 5, .None}, {'A', 3, .None}, {'A', 7, .Again}},
		{{'A', 4, .None}, {'B', 3, .None}}},
	.Chaingun = {"CHGG", "CHGF", .Bullets, 1, {{'A', 1, .None}}, {{'A', 4, .Chaingun}, {'B', 4, .Chaingun}, {'B', 1, .Again}}, {{'A', 5, .None}}},
	.Launcher = {"MISG", "MISF", .Rockets, 1, {{'A', 1, .None}}, {{'B', 8, .Flash}, {'B', 12, .Rocket}, {'B', 1, .Again}}, {{'A', 3, .None}, {'B', 4, .None}, {'C', 4, .None}, {'D', 4, .None}}},
	.Plasma = {"PLSG", "PLSF", .Cells, 1, {{'A', 1, .None}}, {{'A', 3, .Plasma}, {'A', 1, .Again}, {'B', 20, .None}}, {{'A', 4, .None}}},
	.Bfg = {"BFGG", "BFGF", .Cells, 40, {{'A', 1, .None}}, {{'A', 20, .Bfg_Noise}, {'B', 10, .Flash}, {'B', 10, .Bfg}, {'B', 20, .Again}}, {{'A', 11, .None}, {'B', 6, .None}}},
	.Chainsaw = {"SAWG", "", .None, 0, {{'C', 4, .None}, {'D', 4, .None}}, {{'A', 4, .Saw}, {'B', 4, .Saw}, {'B', 1, .Again}}, nil},
}

WEAPON_UP   :: 32.0
WEAPON_DOWN :: 128.0
WEAPON_STEP :: 6.0 // each tick

// Which is under a number: the fist gives way to the saw, but not if it is what makes one berserk
weapon_choose :: proc "contextless" (number: int) {
	p := &g_player
	weapon := Weapon(clamp(number, 1, 7) - 1)
	if weapon == .Fist && .Chainsaw in p.weapons && !(p.weapon == .Chainsaw && p.powers[.Berserk] > 0) {
		weapon = .Chainsaw
	}
	if weapon == .Chainsaw && p.weapon == .Chainsaw {
		weapon = .Fist
	}
	if weapon in p.weapons {
		p.next = weapon
	}
}

// The number of the next weapon that the player has, up or down, or 0
weapon_beside :: proc "contextless" (by: int) -> int {
	weapon := g_player.next
	number := int(weapon) + 1 if weapon != .Chainsaw else 1
	for {
		number += by
		if number < 1 || number > 7 {
			return 0
		}
		if Weapon(number - 1) in g_player.weapons {
			return number
		}
	}
}

@(private="file")
has_ammo :: proc "contextless" (weapon: Weapon) -> bool {
	info := &g_weapons[weapon]
	return info.ammo == .None || g_player.ammo[info.ammo] >= info.uses
}

// The best one that can still fire
@(private="file")
weapon_best :: proc "contextless" () -> Weapon {
	for weapon in ([7]Weapon{.Plasma, .Chaingun, .Shotgun, .Pistol, .Chainsaw, .Launcher, .Bfg}) {
		if weapon in g_player.weapons && has_ammo(weapon) {
			return weapon
		}
	}
	return .Fist
}

weapon_raise :: proc "contextless" () {
	p := &g_player
	p.weapon = p.next
	p.weapon_state, p.weapon_stage, p.weapon_y = .Up, 0, WEAPON_DOWN
	p.weapon_left = 1
	p.flash_stage, p.light = -1, 0
	if p.weapon == .Chainsaw {
		sound_everywhere(.SAWUP)
	}
}

weapon_lower :: proc "contextless" () {
	p := &g_player
	p.weapon_y = min(p.weapon_y + WEAPON_STEP, WEAPON_DOWN)
	p.flash_stage, p.light = -1, 0
	p.weapon_state, p.weapon_stage = .Down, 0
}

weapon_tick :: proc "contextless" (thing: ^Thing, command: ^Command) {
	p := &g_player
	info := &g_weapons[p.weapon]
	if p.flash_stage >= 0 {
		p.flash_left -= 1
		if p.flash_left <= 0 {
			p.flash_stage += 1
			if int(p.flash_stage) >= len(info.flashes) {
				p.flash_stage, p.light = -1, 0
			} else {
				p.flash_left = i32(info.flashes[p.flash_stage].ticks)
				p.light = 2
			}
		}
	}
	switch p.weapon_state {
	case .Up:
		p.weapon_y -= WEAPON_STEP
		if p.weapon_y <= WEAPON_UP {
			p.weapon_y, p.weapon_state, p.weapon_stage = WEAPON_UP, .Ready, 0
		}
	case .Down:
		p.weapon_y += WEAPON_STEP
		if p.weapon_y >= WEAPON_DOWN {
			weapon_raise()
		}
	case .Ready:
		if p.next != p.weapon {
			p.weapon_state, p.weapon_stage = .Down, 0
			return
		}
		if command.fires {
			fire_begin(thing)
			return
		}
		p.shots = 0
		p.weapon_left -= 1
		if p.weapon_left <= 0 {
			p.weapon_stage = (p.weapon_stage + 1) % i32(len(info.ready))
			p.weapon_left = i32(info.ready[p.weapon_stage].ticks)
			if p.weapon == .Chainsaw && p.weapon_stage == 0 {
				sound_everywhere(.SAWIDL)
			}
		}
	case .Fires:
		p.weapon_left -= 1
		if p.weapon_left > 0 {
			return
		}
		p.weapon_stage += 1
		if int(p.weapon_stage) >= len(info.fires) {
			p.weapon_state, p.weapon_stage, p.weapon_left = .Ready, 0, 1
			return
		}
		stage := info.fires[p.weapon_stage]
		p.weapon_left = i32(stage.ticks)
		if stage.act == .Again {
			if command.fires && p.next == p.weapon && has_ammo(p.weapon) {
				p.shots += 1
				fire_begin(thing)
			} else {
				if !has_ammo(p.weapon) {
					p.next = weapon_best()
				}
				p.shots = 0
			}
			return
		}
		weapon_act(thing, stage.act)
	}
}

@(private="file")
fire_begin :: proc "contextless" (thing: ^Thing) {
	p := &g_player
	if !has_ammo(p.weapon) {
		p.next = weapon_best()
		return
	}
	stage := g_weapons[p.weapon].fires[0]
	p.weapon_state, p.weapon_stage, p.weapon_left = .Fires, 0, i32(stage.ticks)
	thing_play(thing, p.thing, .Shoot)
	noise_make(thing.sector)
	weapon_act(thing, stage.act)
}

@(private="file")
weapon_act :: proc "contextless" (thing: ^Thing, act: Weapon_Act) {
	p := &g_player
	self := p.thing
	info := &g_weapons[p.weapon]
	switch act {
	case .None, .Again:
	case .Flash: flash()
	case .Punch, .Saw:
		damage := random(1, 11) * 2
		if act == .Punch && p.powers[.Berserk] > 0 {
			damage *= 10
		}
		angle := thing.angle + random_spread() * math.radians(f32(5.6))
		slope, target, there := aim(thing, self, angle, MELEE_RANGE)
		hit := shoot(thing, self, angle, MELEE_RANGE + (1 if act == .Saw else 0), slope, damage)
		if act == .Saw {
			sound_everywhere(.SAWHIT if hit else .SAWFUL)
		} else if hit {
			sound_everywhere(.PUNCH)
		}
		if other := dsa.pool_get(&g_things, target); hit && there && other != nil {
			thing.angle = math.angle_of(other.at - thing.at)
		}
	case .Pistol:
		p.ammo[.Bullets] -= 1
		flash()
		sound_everywhere(.PISTOL)
		pellets(thing, 1, 0 if p.shots == 0 else 5.6)
	case .Chaingun:
		if p.ammo[.Bullets] <= 0 {
			return
		}
		p.ammo[.Bullets] -= 1
		flash()
		sound_everywhere(.PISTOL)
		pellets(thing, 1, 0 if p.shots == 0 else 5.6)
	case .Shotgun:
		p.ammo[.Shells] -= 1
		flash()
		sound_everywhere(.SHOTGN)
		pellets(thing, 7, 5.6)
	case .Rocket:
		p.ammo[.Rockets] -= 1
		player_shot(thing, .Rocket)
	case .Plasma:
		p.ammo[.Cells] -= 1
		flash()
		player_shot(thing, .Plasma)
	case .Bfg_Noise: sound_everywhere(.BFG)
	case .Bfg:
		p.ammo[.Cells] -= info.uses
		player_shot(thing, .Bfg_Ball)
	}
}

@(private="file")
flash :: proc "contextless" () {
	p := &g_player
	if stages := g_weapons[p.weapon].flashes; len(stages) > 0 {
		p.flash_stage, p.flash_left, p.light = 0, i32(stages[0].ticks), 1
	}
}

// Nobody aims up and down: a shot finds what is ahead, or a little beside.
@(private="file")
player_aim :: proc "contextless" (thing: ^Thing) -> (slope, angle: f32) {
	for off in ([3]f32{0, 5.6, -5.6}) {
		at := thing.angle + math.radians(off)
		if up, _, ok := aim(thing, g_player.thing, at, 1024); ok {
			return up, at
		}
	}
	return 0, thing.angle
}

@(private="file")
pellets :: proc "contextless" (thing: ^Thing, count: int, spread: f32) {
	slope, _ := player_aim(thing)
	for _ in 0 ..< count {
		shoot(thing, g_player.thing, thing.angle + random_spread() * math.radians(spread), SHOT_RANGE, slope, 5 * random(1, 4))
	}
}

@(private="file")
player_shot :: proc "contextless" (thing: ^Thing, kind: Kind) {
	slope, angle := player_aim(thing)
	speed := g_kinds[kind].speed
	shot_start(thing, g_player.thing, kind, angle, slope * speed, speed)
}

// What the ball of the BFG does once it has burst: 40 rays from the player, each as strong as 15 shots
bfg_spray :: proc "contextless" (ball: ^Thing) {
	player := dsa.pool_get(&g_things, ball.target)
	if player == nil {
		return
	}
	for i in 0 ..< 40 {
		angle := ball.angle + math.radians(f32(i) * 90 / 40 - 45)
		_, target, ok := aim(player, ball.target, angle, 1024)
		if !ok {
			continue
		}
		other := dsa.pool_get(&g_things, target)
		thing_new(.Bfg_Glow, other.at, other.z + other.height / 4)
		damage := i32(0)
		for _ in 0 ..< 15 {
			damage += random(1, 9)
		}
		hurt(other, target, damage, ball.target, player.at)
	}
}

// -- How it looks --

@(private="file")
weapon_picture :: proc "contextless" (sprite: string, letter: u8) -> ^Lump {
	name: Name
	copy(name[:], sprite)
	name[4], name[5] = letter, '0'
	lump, _ := lump_find(&g_wad, string(name[:]))
	return lump
}

weapon_draw :: proc "contextless" (screen: ^Screen) {
	p := &g_player
	thing := dsa.pool_get(&g_things, p.thing)
	if thing == nil || p.weapon_y >= WEAPON_DOWN {
		return
	}
	info := &g_weapons[p.weapon]
	stages := info.fires if p.weapon_state == .Fires else info.ready
	letter := stages[clamp(int(p.weapon_stage), 0, len(stages) - 1)].letter
	x, y := f32(0), p.weapon_y
	if p.weapon_state == .Ready {
		turn := f32(g_world.ticks % 70) * (math.TAU / 70)
		x = p.bob * math.cos(turn)
		y += p.bob * abs(math.sin(turn))
	}
	light := g_level.sectors[thing.sector].light
	is_shadow := power_shines(.Invisibility) && p.powers[.Invisibility] > 0
	if lump := weapon_picture(info.sprite, letter); lump != nil {
		view_weapon_draw(screen, lump, x, y, light, false, is_shadow)
	}
	if p.flash_stage >= 0 && len(info.flashes) > 0 {
		if lump := weapon_picture(info.flash, info.flashes[min(int(p.flash_stage), len(info.flashes) - 1)].letter); lump != nil {
			view_weapon_draw(screen, lump, x, y, light, true, is_shadow)
		}
	}
}
