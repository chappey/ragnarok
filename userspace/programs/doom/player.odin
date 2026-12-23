package doom

import "lib:dsa"
import "lib:fmt"
import "lib:math"

// The one who plays: how it walks, what it carries and what it takes. Its place and health are those of a Thing.

VIEW_EYE :: 41.0 // above the floor

Skill :: enum u8 {
	Easiest,
	Easy,
	Normal,
	Hard,
	Nightmare,
}

Ammo :: enum u8 {
	Bullets,
	Shells,
	Rockets,
	Cells,
	None,
}

Power :: enum u8 {
	Invulnerability,
	Berserk,
	Invisibility,
	Suit,
	Map,
	Light,
}

Key_Item :: enum u8 {
	Blue_Card,
	Yellow_Card,
	Red_Card,
	Blue_Skull,
	Yellow_Skull,
	Red_Skull,
}

Player :: struct {
	thing:                     dsa.Handle,
	armor:                     i32,
	armor_kind:                i32, // 1 green, 2 blue
	ammo, ammo_most:           [Ammo]i32,
	weapons:                   bit_set[Weapon; u16],
	weapon, next:              Weapon,
	weapon_state:              Weapon_State,
	weapon_stage, weapon_left: i32,
	weapon_y:                  f32, // 32 is up, 128 is out of sight
	flash_stage, flash_left:   i32, // of the muzzle. Stage -1: none
	light:                     i32, // that the shot gives
	shots:                     i32, // one after another
	keys:                      bit_set[Key_Item; u8],
	powers:                    [Power]i32, // ticks that are left
	god:                       b32,
	walks:                     b32,
	bob:                       f32,
	dip:                       f32, // the speed of the eyes after a jump down
	view_height:               f32,
	red, gold:                 i32, // how much the screen shines so
	hurt_side, hurt_left:      i32, // where the last wound came from: 1 left, -1 right, 0 neither. Ticks that the face shows it
	secret_done:               b32, // the secret level of this episode
	grins:                     i32,
	killer:                    dsa.Handle,
	message:                   [64]u8,
	message_count:             i32,
	message_left:              i32,
}

g_player: Player

// What the player wants to do in a tick, whoever says so
Command :: struct {
	forward, side: f32, // from -1 to 1
	turn:          f32, // in radians, to the left
	runs:          bool,
	fires, uses:   bool,
	weapon:        int, // 1 to 7, or 0
}

player_new :: proc "contextless" () {
	g_player = {
		thing       = g_player.thing,
		secret_done = g_player.secret_done,
		ammo        = {.Bullets = 50, .Shells = 0, .Rockets = 0, .Cells = 0, .None = 0},
		ammo_most   = {.Bullets = 200, .Shells = 50, .Rockets = 50, .Cells = 300, .None = 0},
		weapons     = {.Fist, .Pistol},
		weapon      = .Pistol,
		next        = .Pistol,
		view_height = VIEW_EYE,
	}
}

// From one level to the next, keys and powers are lost.
player_leave :: proc "contextless" () {
	p := &g_player
	p.keys, p.powers = {}, {}
	p.red, p.gold, p.light, p.message_left = 0, 0, 0, 0
}

message_show :: proc "contextless" (text: string) {
	g_player.message_count = i32(copy(g_player.message[:], text))
	g_player.message_left = 4 * RATE
}

player_tick :: proc "contextless" (command: ^Command) {
	p := &g_player
	thing := dsa.pool_get(&g_things, p.thing)
	if thing == nil {
		return
	}
	p.message_left = max(p.message_left - 1, 0)
	p.red, p.gold = max(p.red - 1, 0), max(p.gold - 1, 0)
	p.grins, p.hurt_left = max(p.grins - 1, 0), max(p.hurt_left - 1, 0)
	if thing.health <= 0 {
		player_lie(thing, command)
		return
	}
	if thing.reaction > 0 {
		thing.reaction -= 1
	} else {
		player_walk(thing, command)
	}
	view_move(thing)
	sector_feel(thing)
	if command.weapon > 0 {
		weapon_choose(command.weapon)
	}
	if command.uses {
		use(thing, p.thing)
	}
	for &left, power in p.powers {
		if left > 0 && power != .Map && power != .Berserk {
			left -= 1
		}
	}
	thing.flags -= {.Shadow}
	if p.powers[.Invisibility] > 0 {
		thing.flags += {.Shadow}
	}
	weapon_tick(thing, command)
}

@(private="file")
player_walk :: proc "contextless" (thing: ^Thing, command: ^Command) {
	thing.angle = math.wrap(thing.angle + command.turn, math.TAU)
	forward := command.forward * (1.5625 if command.runs else 0.78125) // what a tick adds, our choice
	side := command.side * (1.25 if command.runs else 0.75)
	g_player.walks = forward != 0 || side != 0
	if thing.z > thing.floor && .Ghost not_in thing.flags {
		return // nobody walks in the air
	}
	ahead := math.from_angle(thing.angle)
	thing.velocity += ahead * forward + Vector2{ahead.y, -ahead.x} * side
	if g_player.walks && thing.sequence == .Stand {
		thing_play(thing, g_player.thing, .Walk)
	} else if !g_player.walks && thing.sequence == .Walk {
		thing_play(thing, g_player.thing, .Stand)
	}
}

// The eyes go up and down with each step, and down after a jump.
@(private="file")
view_move :: proc "contextless" (thing: ^Thing) {
	p := &g_player
	p.bob = min(math.dot(thing.velocity, thing.velocity) / 4, 16)
	p.view_height += p.dip
	if p.view_height > VIEW_EYE {
		p.view_height, p.dip = VIEW_EYE, 0
	}
	if p.view_height < VIEW_EYE / 2 {
		p.view_height, p.dip = VIEW_EYE / 2, max(p.dip, 1)
	}
	if p.view_height < VIEW_EYE {
		p.dip += 0.25
	}
}

player_camera :: proc "contextless" () -> (camera: Camera) {
	p := &g_player
	thing := dsa.pool_get(&g_things, p.thing)
	if thing == nil {
		return
	}
	bob := f32(0)
	if thing.z <= thing.floor && thing.health > 0 {
		bob = p.bob / 2 * math.sin(f32(g_world.ticks % 20) * (math.TAU / 20))
	}
	camera = {
		at     = thing.at,
		height = clamp(thing.z + p.view_height + bob, thing.floor + 4, thing.ceiling - 4),
		angle  = thing.angle,
		flash  = p.light * 16,
		fixed  = -1,
	}
	if power_shines(.Invulnerability) {
		camera.fixed = COLORMAP_INVERSE
	} else if power_shines(.Light) {
		camera.fixed = 0
	}
	return
}

// It flickers before it ends.
power_shines :: proc "contextless" (power: Power) -> bool {
	left := g_player.powers[power]
	return left > 4 * 32 || left & 8 != 0
}

// Dead: the eyes sink to the ground and turn to who did it.
@(private="file")
player_lie :: proc "contextless" (thing: ^Thing, command: ^Command) {
	p := &g_player
	p.view_height = max(p.view_height - 1, 6)
	p.bob, p.walks = 0, false
	weapon_lower()
	if killer := dsa.pool_get(&g_things, p.killer); killer != nil && p.killer != p.thing {
		off := math.angle_difference(thing.angle, math.angle_of(killer.at - thing.at))
		thing.angle += clamp(off, -0.09, 0.09)
	}
	if command.uses && i32(g_world.ticks) - thing.died > RATE {
		g_world.next = .Again
	}
}

// What the ground does. DOOM Specs 4-9-1
@(private="file")
sector_feel :: proc "contextless" (thing: ^Thing) {
	sector := &g_level.sectors[thing.sector]
	if thing.z != sector.floor {
		return
	}
	damage: i32
	switch sector.special {
	case 5:     damage = 10
	case 7:     damage = 5
	case 4, 16: damage = 20
	case 9:
		g_world.secrets += 1
		sector.special = 0
		message_show("A secret place!")
		sound_everywhere(.ITMBK)
		return
	case 11: // the end of E1M8, and no cheat stops it. DOOM Specs 4-3-2, note 11
		g_player.god = false
		if g_world.ticks % 32 == 0 {
			hurt(thing, g_player.thing, 20, {})
			if thing.health <= 10 {
				level_exit(false)
			}
		}
		return
	}
	if damage == 0 || g_world.ticks % 32 != 0 {
		return
	}
	if g_player.powers[.Suit] == 0 || damage == 20 && random(0, 256) < 5 {
		hurt(thing, g_player.thing, damage, {})
	}
}

// What is left of it for the body
player_hurt :: proc "contextless" (damage: i32, by: dsa.Handle) -> i32 {
	p := &g_player
	if damage < 1000 && (p.god || p.powers[.Invulnerability] > 0) {
		return 0
	}
	left := damage
	if p.armor > 0 {
		saved := min(damage / (3 if p.armor_kind == 1 else 2), p.armor)
		p.armor -= saved
		left -= saved
	}
	p.red = min(p.red + damage, 100)
	p.killer, p.hurt_side, p.hurt_left = by, 0, RATE
	if me, other := dsa.pool_get(&g_things, p.thing), dsa.pool_get(&g_things, by); me != nil && other != nil && other != me {
		off := math.angle_difference(me.angle, math.angle_of(other.at - me.at))
		p.hurt_side = 1 if off > math.PI / 4 else -1 if off < -math.PI / 4 else 0
	}
	return left
}

player_die :: proc "contextless" (by: dsa.Handle) {
	g_player.killer = by
}

// -- Keys --

player_has_key :: proc "contextless" (color: Key_Color) -> bool {
	keys := g_player.keys
	names := [Key_Color]string{.None = "", .Blue = "blue", .Yellow = "yellow", .Red = "red"}
	ok: bool
	switch color {
	case .None:   ok = true
	case .Blue:   ok = keys & {.Blue_Card, .Blue_Skull} != {}
	case .Yellow: ok = keys & {.Yellow_Card, .Yellow_Skull} != {}
	case .Red:    ok = keys & {.Red_Card, .Red_Skull} != {}
	}
	if !ok {
		text: [64]u8
		message_show(fmt.bprintf(text[:], "This needs a %s key", names[color]))
		sound_everywhere(.OOF)
	}
	return ok
}

// -- Items --

@(private="file", rodata)
g_clips := [Ammo]i32{.Bullets = 10, .Shells = 4, .Rockets = 1, .Cells = 20, .None = 0} // DOOM Specs 10-3

@(private="file")
ammo_give :: proc "contextless" (ammo: Ammo, clips: i32, half := false) -> bool {
	p := &g_player
	if ammo == .None || p.ammo[ammo] >= p.ammo_most[ammo] {
		return false
	}
	amount := g_clips[ammo] * clips
	if half {
		amount = max(amount / 2, 1)
	}
	if g_world.skill == .Easiest || g_world.skill == .Nightmare {
		amount *= 2
	}
	had := p.ammo[ammo]
	p.ammo[ammo] = min(had + amount, p.ammo_most[ammo])
	if had == 0 && (p.weapon == .Fist || p.weapon == .Pistol && ammo != .Bullets) {
		#partial switch ammo {
		case .Bullets: p.next = .Chaingun if .Chaingun in p.weapons else .Pistol
		case .Shells:  p.next = .Shotgun if .Shotgun in p.weapons else p.next
		case .Rockets: p.next = .Launcher if .Launcher in p.weapons else p.next
		case .Cells:   p.next = .Plasma if .Plasma in p.weapons else p.next
		}
	}
	return true
}

@(private="file")
weapon_give :: proc "contextless" (weapon: Weapon, dropped: bool) -> bool {
	p := &g_player
	took := ammo_give(g_weapons[weapon].ammo, 1 if dropped else 2)
	if weapon not_in p.weapons {
		p.weapons += {weapon}
		p.next = weapon
		p.grins = 2 * RATE
		took = true
	}
	return took
}

@(private="file")
health_give :: proc "contextless" (thing: ^Thing, amount, most: i32) -> bool {
	if thing.health >= most {
		return false
	}
	thing.health = min(thing.health + amount, most)
	return true
}

@(private="file")
armor_give :: proc "contextless" (kind: i32) -> bool {
	if g_player.armor >= kind * 100 {
		return false
	}
	g_player.armor, g_player.armor_kind = kind * 100, kind
	return true
}

@(private="file")
power_give :: proc "contextless" (power: Power, seconds: i32) -> bool {
	if power == .Map && g_player.powers[.Map] > 0 {
		return false
	}
	g_player.powers[power] = max(seconds, 1) * RATE
	return true
}

item_take :: proc "contextless" (thing, item: ^Thing, handle: dsa.Handle) {
	if thing.health <= 0 || item.z > thing.z + thing.height || item.z < thing.z - 8 {
		return
	}
	p := &g_player
	dropped := .Dropped in item.flags
	took := true
	noise := Noise.ITEMUP
	text: string
	#partial switch item.kind {
	case .Health_Bonus:
		thing.health = min(thing.health + 1, 200)
		text = "A health bonus"
	case .Armor_Bonus:
		p.armor = min(p.armor + 1, 200)
		p.armor_kind = max(p.armor_kind, 1)
		text = "An armor bonus"
	case .Stimpack: took, text = health_give(thing, 10, 100), "A stimpack"
	case .Medikit:  text, took = "A medikit, just in time" if thing.health < 25 else "A medikit", health_give(thing, 25, 100)
	case .Soulsphere:
		thing.health = min(thing.health + 100, 200)
		text, noise = "Supercharge!", .GETPOW
	case .Green_Armor: took, text = armor_give(1), "Armor"
	case .Blue_Armor:  took, text = armor_give(2), "Heavy armor!"
	case .Clip:        took, text = ammo_give(.Bullets, 1, dropped), "A clip"
	case .Clip_Box:    took, text = ammo_give(.Bullets, 5), "A box of bullets"
	case .Shells:      took, text = ammo_give(.Shells, 1), "Four shells"
	case .Shell_Box:   took, text = ammo_give(.Shells, 5), "A box of shells"
	case .Rocket_Item: took, text = ammo_give(.Rockets, 1), "A rocket"
	case .Rocket_Box:  took, text = ammo_give(.Rockets, 5), "A box of rockets"
	case .Cell:        took, text = ammo_give(.Cells, 1), "An energy cell"
	case .Cell_Pack:   took, text = ammo_give(.Cells, 5), "A pack of energy cells"
	case .Backpack:
		if p.ammo_most[.Bullets] == 200 {
			for &most in p.ammo_most {
				most *= 2
			}
		}
		for ammo in Ammo.Bullets ..= Ammo.Cells {
			ammo_give(ammo, 1)
		}
		text = "A backpack full of ammo!"
	case .Chainsaw:   took, text, noise = weapon_give(.Chainsaw, false), "A chainsaw! Go and find some meat", .WPNUP
	case .Shotgun:    took, text, noise = weapon_give(.Shotgun, dropped), "A shotgun!", .WPNUP
	case .Chaingun:   took, text, noise = weapon_give(.Chaingun, dropped), "A chaingun!", .WPNUP
	case .Launcher:   took, text, noise = weapon_give(.Launcher, false), "A rocket launcher!", .WPNUP
	case .Plasma_Gun: took, text, noise = weapon_give(.Plasma, false), "A plasma gun!", .WPNUP
	case .Bfg:        took, text, noise = weapon_give(.Bfg, false), "The BFG 9000! Oh, yes", .WPNUP
	case .Blue_Card, .Yellow_Card, .Red_Card, .Blue_Skull, .Yellow_Skull, .Red_Skull:
		key := Key_Item(int(item.kind) - int(Kind.Blue_Card))
		took = key not_in p.keys
		p.keys += {key}
		names := [Key_Item]string {
			.Blue_Card = "A blue card", .Yellow_Card = "A yellow card", .Red_Card = "A red card",
			.Blue_Skull = "A blue skull", .Yellow_Skull = "A yellow skull", .Red_Skull = "A red skull",
		}
		text = names[key]
	case .Invulnerability: took, text, noise = power_give(.Invulnerability, 30), "Nothing can hurt you!", .GETPOW
	case .Invisibility:    took, text, noise = power_give(.Invisibility, 60), "You are hard to see", .GETPOW
	case .Radiation_Suit:  took, text, noise = power_give(.Suit, 60), "A radiation suit", .GETPOW
	case .Light_Visor:     took, text, noise = power_give(.Light, 120), "A light visor", .GETPOW
	case .Computer_Map:    took, text, noise = power_give(.Map, 1), "A map of all of it", .GETPOW
	case .Berserk:
		power_give(.Berserk, 1)
		thing.health = max(thing.health, 100)
		p.next = .Fist
		text, noise = "Berserk!", .GETPOW
	case: return
	}
	if !took {
		return
	}
	if .Counts_As_Item in item.flags {
		g_world.items += 1
	}
	message_show(text)
	p.gold = min(p.gold + 6, 24)
	sound_everywhere(noise)
	dsa.pool_remove(&g_things, handle)
}
