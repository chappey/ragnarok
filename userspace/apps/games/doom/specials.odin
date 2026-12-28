package doom

import "lib:dsa"
import "lib:math"

/*
Doors, lifts, floors that move, lights and all else that lines and sectors do. What each number means is in the table,
in the words of DOOM Specs 4-3-2 and 4-9-1.
*/

By :: enum u8 {
	Nothing,
	Walk, // over it
	Switch, // use it
	Door, // use it, and it is about the sector behind the line itself
	Shot, // hit it
}

Does :: enum u8 {
	None,
	Door, // opens, rests, closes
	Door_Open,
	Door_Close,
	Door_Close_Open, // closes, rests, opens
	Floor,
	Ceiling,
	Lift, // goes down, rests, goes up
	Stairs,
	Donut,
	Swing, // a floor that goes up and down until it is stopped
	Swing_Stop,
	Crusher, // a ceiling that does
	Crusher_Stop,
	Light,
	Blink,
	Teleport,
	Exit,
	Exit_Secret,
	Scroll,
}

To :: enum u8 {
	Nowhere,
	Floor, // of the sector itself
	Floor_And_8,
	Lowest_Floor, // of those around it, as are the following ones
	Highest_Floor,
	Highest_Floor_And_8,
	Next_Floor,
	Lowest_Ceiling,
	Lowest_Ceiling_Less_8,
	Highest_Ceiling,
	Up_24,
	Up_32,
	Up_512,
	Up_Texture, // by the height of the lowest texture below the lines around it
	Dark, // light levels
	Bright,
	Lowest_Light,
	Highest_Light,
}

Change :: enum u8 {
	None,
	Trigger, // the floor becomes one like that in front of the line
	Trigger_Rest, // and does what that one does
	Numeric, // like that of the first neighbor at the height where it arrives
}

Special :: struct {
	by:       By,
	again:    bool, // more than once
	does:     Does,
	to:       To,
	speed:    f32,
	key:      Key_Color,
	monsters: bool, // they can do it as well
	only_monsters: bool,
	crushes:  bool,
	change:   Change,
}

Key_Color :: enum u8 {
	None,
	Blue,
	Yellow,
	Red,
}

SLOW  :: 1.0 // ways in a tick
DOOR  :: 2.0
FAST  :: 4.0
BLAZE :: 8.0

DOOR_REST  :: 150 // ticks, 4 seconds
CLOSE_REST :: 30 * RATE
LIFT_REST  :: 3 * RATE

@(rodata)
g_specials := [142]Special {
	48  = {does = .Scroll},
	1   = {by = .Door, again = true, does = .Door, speed = DOOR, monsters = true},
	26  = {by = .Door, again = true, does = .Door, speed = DOOR, key = .Blue},
	27  = {by = .Door, again = true, does = .Door, speed = DOOR, key = .Yellow},
	28  = {by = .Door, again = true, does = .Door, speed = DOOR, key = .Red},
	31  = {by = .Door, does = .Door_Open, speed = DOOR},
	32  = {by = .Door, does = .Door_Open, speed = DOOR, key = .Blue},
	33  = {by = .Door, does = .Door_Open, speed = DOOR, key = .Red},
	34  = {by = .Door, does = .Door_Open, speed = DOOR, key = .Yellow},
	46  = {by = .Shot, again = true, does = .Door_Open, speed = DOOR, monsters = true},
	117 = {by = .Door, again = true, does = .Door, speed = BLAZE},
	118 = {by = .Door, does = .Door_Open, speed = BLAZE},
	4   = {by = .Walk, does = .Door, speed = DOOR, monsters = true},
	29  = {by = .Switch, does = .Door, speed = DOOR},
	90  = {by = .Walk, again = true, does = .Door, speed = DOOR},
	63  = {by = .Switch, again = true, does = .Door, speed = DOOR},
	2   = {by = .Walk, does = .Door_Open, speed = DOOR},
	103 = {by = .Switch, does = .Door_Open, speed = DOOR},
	86  = {by = .Walk, again = true, does = .Door_Open, speed = DOOR},
	61  = {by = .Switch, again = true, does = .Door_Open, speed = DOOR},
	3   = {by = .Walk, does = .Door_Close, speed = DOOR},
	50  = {by = .Switch, does = .Door_Close, speed = DOOR},
	75  = {by = .Walk, again = true, does = .Door_Close, speed = DOOR},
	42  = {by = .Switch, again = true, does = .Door_Close, speed = DOOR},
	16  = {by = .Walk, does = .Door_Close_Open, speed = DOOR},
	76  = {by = .Walk, again = true, does = .Door_Close_Open, speed = DOOR},
	108 = {by = .Walk, does = .Door, speed = BLAZE},
	111 = {by = .Switch, does = .Door, speed = BLAZE},
	105 = {by = .Walk, again = true, does = .Door, speed = BLAZE},
	114 = {by = .Switch, again = true, does = .Door, speed = BLAZE},
	109 = {by = .Walk, does = .Door_Open, speed = BLAZE},
	112 = {by = .Switch, does = .Door_Open, speed = BLAZE},
	106 = {by = .Walk, again = true, does = .Door_Open, speed = BLAZE},
	115 = {by = .Switch, again = true, does = .Door_Open, speed = BLAZE},
	110 = {by = .Walk, does = .Door_Close, speed = BLAZE},
	113 = {by = .Switch, does = .Door_Close, speed = BLAZE},
	107 = {by = .Walk, again = true, does = .Door_Close, speed = BLAZE},
	116 = {by = .Switch, again = true, does = .Door_Close, speed = BLAZE},
	133 = {by = .Switch, does = .Door_Open, speed = BLAZE, key = .Blue},
	99  = {by = .Switch, again = true, does = .Door_Open, speed = BLAZE, key = .Blue},
	135 = {by = .Switch, does = .Door_Open, speed = BLAZE, key = .Red},
	134 = {by = .Switch, again = true, does = .Door_Open, speed = BLAZE, key = .Red},
	137 = {by = .Switch, does = .Door_Open, speed = BLAZE, key = .Yellow},
	136 = {by = .Switch, again = true, does = .Door_Open, speed = BLAZE, key = .Yellow},
	40  = {by = .Walk, does = .Ceiling, to = .Highest_Ceiling, speed = SLOW},
	41  = {by = .Switch, does = .Ceiling, to = .Floor, speed = SLOW},
	43  = {by = .Switch, again = true, does = .Ceiling, to = .Floor, speed = SLOW},
	44  = {by = .Walk, does = .Ceiling, to = .Floor_And_8, speed = SLOW},
	49  = {by = .Switch, does = .Ceiling, to = .Floor_And_8, speed = SLOW},
	72  = {by = .Walk, again = true, does = .Ceiling, to = .Floor_And_8, speed = SLOW},
	10  = {by = .Walk, does = .Lift, speed = FAST, monsters = true},
	21  = {by = .Switch, does = .Lift, speed = FAST},
	88  = {by = .Walk, again = true, does = .Lift, speed = FAST, monsters = true},
	62  = {by = .Switch, again = true, does = .Lift, speed = FAST},
	121 = {by = .Walk, does = .Lift, speed = BLAZE},
	122 = {by = .Switch, does = .Lift, speed = BLAZE},
	120 = {by = .Walk, again = true, does = .Lift, speed = BLAZE},
	123 = {by = .Switch, again = true, does = .Lift, speed = BLAZE},
	119 = {by = .Walk, does = .Floor, to = .Next_Floor, speed = SLOW},
	128 = {by = .Walk, again = true, does = .Floor, to = .Next_Floor, speed = SLOW},
	18  = {by = .Switch, does = .Floor, to = .Next_Floor, speed = SLOW},
	69  = {by = .Switch, again = true, does = .Floor, to = .Next_Floor, speed = SLOW},
	22  = {by = .Walk, does = .Floor, to = .Next_Floor, speed = SLOW / 2, change = .Trigger},
	95  = {by = .Walk, again = true, does = .Floor, to = .Next_Floor, speed = SLOW / 2, change = .Trigger},
	20  = {by = .Switch, does = .Floor, to = .Next_Floor, speed = SLOW / 2, change = .Trigger},
	68  = {by = .Switch, again = true, does = .Floor, to = .Next_Floor, speed = SLOW / 2, change = .Trigger},
	47  = {by = .Shot, does = .Floor, to = .Next_Floor, speed = SLOW / 2, change = .Trigger},
	5   = {by = .Walk, does = .Floor, to = .Lowest_Ceiling, speed = SLOW},
	91  = {by = .Walk, again = true, does = .Floor, to = .Lowest_Ceiling, speed = SLOW},
	101 = {by = .Switch, does = .Floor, to = .Lowest_Ceiling, speed = SLOW},
	64  = {by = .Switch, again = true, does = .Floor, to = .Lowest_Ceiling, speed = SLOW},
	24  = {by = .Shot, does = .Floor, to = .Lowest_Ceiling, speed = SLOW},
	130 = {by = .Walk, does = .Floor, to = .Next_Floor, speed = FAST},
	131 = {by = .Switch, does = .Floor, to = .Next_Floor, speed = FAST},
	129 = {by = .Walk, again = true, does = .Floor, to = .Next_Floor, speed = FAST},
	132 = {by = .Switch, again = true, does = .Floor, to = .Next_Floor, speed = FAST},
	56  = {by = .Walk, does = .Floor, to = .Lowest_Ceiling_Less_8, speed = SLOW, crushes = true},
	94  = {by = .Walk, again = true, does = .Floor, to = .Lowest_Ceiling_Less_8, speed = SLOW, crushes = true},
	55  = {by = .Switch, does = .Floor, to = .Lowest_Ceiling_Less_8, speed = SLOW, crushes = true},
	65  = {by = .Switch, again = true, does = .Floor, to = .Lowest_Ceiling_Less_8, speed = SLOW, crushes = true},
	58  = {by = .Walk, does = .Floor, to = .Up_24, speed = SLOW},
	92  = {by = .Walk, again = true, does = .Floor, to = .Up_24, speed = SLOW},
	15  = {by = .Switch, does = .Floor, to = .Up_24, speed = SLOW / 2, change = .Trigger},
	66  = {by = .Switch, again = true, does = .Floor, to = .Up_24, speed = SLOW / 2, change = .Trigger},
	59  = {by = .Walk, does = .Floor, to = .Up_24, speed = SLOW, change = .Trigger_Rest},
	93  = {by = .Walk, again = true, does = .Floor, to = .Up_24, speed = SLOW, change = .Trigger_Rest},
	14  = {by = .Switch, does = .Floor, to = .Up_32, speed = SLOW / 2, change = .Trigger},
	67  = {by = .Switch, again = true, does = .Floor, to = .Up_32, speed = SLOW / 2, change = .Trigger},
	140 = {by = .Switch, does = .Floor, to = .Up_512, speed = SLOW},
	30  = {by = .Walk, does = .Floor, to = .Up_Texture, speed = SLOW},
	96  = {by = .Walk, again = true, does = .Floor, to = .Up_Texture, speed = SLOW},
	38  = {by = .Walk, does = .Floor, to = .Lowest_Floor, speed = SLOW},
	23  = {by = .Switch, does = .Floor, to = .Lowest_Floor, speed = SLOW},
	82  = {by = .Walk, again = true, does = .Floor, to = .Lowest_Floor, speed = SLOW},
	60  = {by = .Switch, again = true, does = .Floor, to = .Lowest_Floor, speed = SLOW},
	37  = {by = .Walk, does = .Floor, to = .Lowest_Floor, speed = SLOW, change = .Numeric},
	84  = {by = .Walk, again = true, does = .Floor, to = .Lowest_Floor, speed = SLOW, change = .Numeric},
	19  = {by = .Walk, does = .Floor, to = .Highest_Floor, speed = SLOW},
	102 = {by = .Switch, does = .Floor, to = .Highest_Floor, speed = SLOW},
	83  = {by = .Walk, again = true, does = .Floor, to = .Highest_Floor, speed = SLOW},
	45  = {by = .Switch, again = true, does = .Floor, to = .Highest_Floor, speed = SLOW},
	36  = {by = .Walk, does = .Floor, to = .Highest_Floor_And_8, speed = FAST},
	71  = {by = .Switch, does = .Floor, to = .Highest_Floor_And_8, speed = FAST},
	98  = {by = .Walk, again = true, does = .Floor, to = .Highest_Floor_And_8, speed = FAST},
	70  = {by = .Switch, again = true, does = .Floor, to = .Highest_Floor_And_8, speed = FAST},
	9   = {by = .Switch, does = .Donut, speed = SLOW / 2},
	8   = {by = .Walk, does = .Stairs, speed = SLOW / 4},
	7   = {by = .Switch, does = .Stairs, speed = SLOW / 4},
	100 = {by = .Walk, does = .Stairs, speed = FAST, crushes = true},
	127 = {by = .Switch, does = .Stairs, speed = FAST, crushes = true},
	53  = {by = .Walk, does = .Swing, speed = SLOW},
	54  = {by = .Walk, does = .Swing_Stop},
	87  = {by = .Walk, again = true, does = .Swing, speed = SLOW},
	89  = {by = .Walk, again = true, does = .Swing_Stop},
	6   = {by = .Walk, does = .Crusher, speed = 2 * SLOW, crushes = true},
	25  = {by = .Walk, does = .Crusher, speed = SLOW, crushes = true},
	73  = {by = .Walk, again = true, does = .Crusher, speed = SLOW, crushes = true},
	77  = {by = .Walk, again = true, does = .Crusher, speed = 2 * SLOW, crushes = true},
	57  = {by = .Walk, does = .Crusher_Stop},
	74  = {by = .Walk, again = true, does = .Crusher_Stop},
	141 = {by = .Walk, does = .Crusher, speed = SLOW, crushes = true},
	11  = {by = .Switch, does = .Exit},
	51  = {by = .Switch, does = .Exit_Secret},
	52  = {by = .Walk, does = .Exit},
	124 = {by = .Walk, does = .Exit_Secret},
	39  = {by = .Walk, does = .Teleport, monsters = true},
	97  = {by = .Walk, again = true, does = .Teleport, monsters = true},
	125 = {by = .Walk, does = .Teleport, monsters = true, only_monsters = true},
	126 = {by = .Walk, again = true, does = .Teleport, monsters = true, only_monsters = true},
	35  = {by = .Walk, does = .Light, to = .Dark},
	104 = {by = .Walk, does = .Light, to = .Lowest_Light},
	12  = {by = .Walk, does = .Light, to = .Highest_Light},
	13  = {by = .Walk, does = .Light, to = .Bright},
	79  = {by = .Walk, again = true, does = .Light, to = .Dark},
	80  = {by = .Walk, again = true, does = .Light, to = .Highest_Light},
	81  = {by = .Walk, again = true, does = .Light, to = .Bright},
	17  = {by = .Walk, does = .Blink},
	138 = {by = .Switch, again = true, does = .Light, to = .Bright},
	139 = {by = .Switch, again = true, does = .Light, to = .Dark},
}

// A floor or ceiling on its way
Mover :: struct {
	sector:       i32,
	does:         Does,
	is_ceiling:   b32,
	crushes:      b32,
	way:          f32, // 1 up, -1 down, 0 it rests
	next_way:     f32, // after that
	rest, left:   i32, // ticks
	speed:        f32,
	low, high:    f32,
	stopped:      b32,
	changes:      b32, // once it is there
	flat, special: i32,
}

MOVERS_MOST :: 1024 // our choice
g_movers: dsa.Pool(Mover, MOVERS_MOST)

// A switch that goes back by itself
Button :: struct {
	side:    i32,
	part:    i32, // upper, middle, lower
	texture: i32,
	left:    i32,
}
g_buttons: [32]Button

// A light that changes
Light :: struct {
	sector:     i32,
	kind:       i32, // DOOM Specs 4-9-1
	low, high:  i32,
	left:       i32,
	dark, lit:  i32, // ticks
	way:        i32,
}

LIGHTS_MOST :: 1024 // our choice
g_lights: [LIGHTS_MOST]Light
g_light_count: int

// -- What sets it off --

special_of :: proc "contextless" (line: ^Line) -> ^Special {
	return &g_specials[line.special if line.special > 0 && line.special < len(g_specials) else 0]
}

line_cross :: proc "contextless" (line: ^Line, from_side: int, thing: ^Thing, self: dsa.Handle) {
	special := special_of(line)
	is_player := thing.kind == .Player
	if special.by != .Walk || !is_player && !special.monsters || is_player && special.only_monsters {
		return
	}
	done := teleport(line, from_side, thing, self) if special.does == .Teleport else line_do(line, special)
	if done && !special.again {
		line.special = 0
	}
}

line_use :: proc "contextless" (line: ^Line, side: int, thing: ^Thing, self: dsa.Handle) -> bool {
	special := special_of(line)
	is_player := thing.kind == .Player
	if side != 0 || !is_player && (!special.monsters || special.by != .Door || .Secret in line.flags) {
		return false
	}
	if special.by != .Door && special.by != .Switch {
		return false
	}
	if special.key != .None && !player_has_key(special.key) {
		return false
	}
	if special.by == .Door {
		return door_use(line, special, is_player)
	}
	done := line_do(line, special)
	if done {
		switch_turn(line, special)
		if !special.again {
			line.special = 0
		}
	}
	return done
}

line_shot :: proc "contextless" (line: ^Line, by: dsa.Handle) {
	special := special_of(line)
	if special.by != .Shot || by != g_player.thing && !special.monsters {
		return
	}
	if line_do(line, special) {
		switch_turn(line, special)
		if !special.again {
			line.special = 0
		}
	}
}

@(private="file")
switch_turn :: proc "contextless" (line: ^Line, special: ^Special) {
	index := line.sides[0]
	side := &g_level.sides[index]
	for texture, part in ([3]^i32{&side.upper, &side.middle, &side.lower}) {
		name := g_textures[texture^].name
		if name[0] != 'S' || name[1] != 'W' || name[2] != '1' && name[2] != '2' {
			continue
		}
		name[2] = '3' - name[2] + '0' // the other one of the pair
		other := texture_find(name)
		if other == 0 {
			continue
		}
		if special.again {
			for &button in g_buttons {
				if button.left == 0 || button.side == index && button.part == i32(part) {
					button = {index, i32(part), texture^ if button.left == 0 else button.texture, RATE}
					break
				}
			}
		}
		texture^ = other
		break
	}
	sound_at(.SWTCHX if special.does == .Exit || special.does == .Exit_Secret else .SWTCHN, line_middle(line))
}

line_middle :: proc "contextless" (line: ^Line) -> Vector2 {
	return (line.a + line.b) / 2
}

// The sector behind a line. Whoever uses a door that moves turns it around.
@(private="file")
door_use :: proc "contextless" (line: ^Line, special: ^Special, is_player: bool) -> bool {
	sector := line.sectors[1]
	if sector < 0 {
		return false
	}
	at := 0
	for mover in dsa.pool_each(&g_movers, &at) {
		if mover.sector != sector {
			continue
		}
		if special.does != .Door || mover.does != .Door {
			return false
		}
		if mover.way < 0 {
			mover.way = 1
			sound_sector(.DOROPN, sector)
		} else if is_player {
			mover.way = -1
			sound_sector(.DORCLS, sector)
		} else {
			return false
		}
		return true
	}
	if g_level.sectors[sector].mover {
		return false
	}
	door_new(sector, special)
	if !special.again {
		line.special = 0
	}
	return true
}

// For all sectors with that tag
sectors_do :: proc "contextless" (tag: i32, special: Special) {
	line := Line{tag = tag, sides = -1, sectors = -1}
	special := special
	line_do(&line, &special)
}

@(private="file")
line_do :: proc "contextless" (line: ^Line, special: ^Special) -> (done: bool) {
	#partial switch special.does {
	case .None, .Scroll, .Teleport: return false
	case .Exit:
		level_exit(false)
		return true
	case .Exit_Secret:
		level_exit(true)
		return true
	}
	for &sector, i in g_level.sectors {
		if sector.tag != line.tag {
			continue
		}
		index := i32(i)
		#partial switch special.does {
		case .Light:
			sector.light = light_around(index, special.to)
			done = true
			continue
		case .Blink:
			light_new(index, 3)
			done = true
			continue
		case .Swing_Stop, .Crusher_Stop:
			done |= mover_stop(index, .Swing if special.does == .Swing_Stop else .Crusher, true)
			continue
		case .Swing, .Crusher:
			if mover_stop(index, special.does, false) {
				done = true
				continue
			}
		}
		if sector.mover || sector.stays {
			continue
		}
		done = true
		#partial switch special.does {
		case .Door, .Door_Open, .Door_Close, .Door_Close_Open: door_new(index, special)
		case .Floor:  floor_new(index, line, special)
		case .Stairs: stairs_new(index, special)
		case .Donut:  donut_new(index, special)
		case .Ceiling:
			to := sector.floor + (8 if special.to == .Floor_And_8 else 0)
			if special.to == .Highest_Ceiling {
				to = around(index, .Highest_Ceiling, sector.ceiling)
			}
			mover_new({sector = index, does = .Ceiling, is_ceiling = true, way = 1 if to > sector.ceiling else -1, speed = special.speed, low = to, high = to})
		case .Lift:
			mover_new({sector = index, does = .Lift, way = -1, speed = special.speed, rest = LIFT_REST, low = min(around(index, .Lowest_Floor, sector.floor), sector.floor), high = sector.floor})
			sound_sector(.PSTART, index)
		case .Swing:
			low := min(around(index, .Lowest_Floor, sector.floor), sector.floor)
			high := max(around(index, .Highest_Floor, sector.floor), sector.floor)
			mover_new({sector = index, does = .Swing, way = 1 if random(0, 2) == 0 else -1, speed = special.speed, rest = LIFT_REST, low = low, high = high})
			sound_sector(.PSTART, index)
		case .Crusher:
			mover_new({sector = index, does = .Crusher, is_ceiling = true, crushes = true, way = -1, speed = special.speed, low = sector.floor + 8, high = sector.ceiling})
		}
	}
	return
}

// -- Where to --

// Of all sectors around one. `own` is what it is if there are none.
@(private="file")
around :: proc "contextless" (sector: i32, what: To, own: f32) -> f32 {
	result: f32
	found := false
	for index in g_level.around[sector] {
		beyond := sector_beyond(&g_level.lines[index], sector)
		if beyond < 0 || beyond == sector {
			continue
		}
		other := &g_level.sectors[beyond]
		value := other.floor
		better := false
		#partial switch what {
		case .Lowest_Floor:  better = value < result
		case .Highest_Floor: better = value > result
		case .Next_Floor:
			if value <= own {
				continue
			}
			better = value < result
		case .Lowest_Ceiling:
			value = other.ceiling
			better = value < result
		case .Highest_Ceiling:
			value = other.ceiling
			better = value > result
		}
		if !found || better {
			result, found = value, true
		}
	}
	return result if found else own
}

@(private="file")
light_around :: proc "contextless" (sector: i32, to: To) -> i32 {
	own := g_level.sectors[sector].light
	low, high := own, i32(0)
	for index in g_level.around[sector] {
		if beyond := sector_beyond(&g_level.lines[index], sector); beyond >= 0 {
			low = min(low, g_level.sectors[beyond].light)
			high = max(high, g_level.sectors[beyond].light)
		}
	}
	#partial switch to {
	case .Bright:        return 255
	case .Dark:          return 35
	case .Highest_Light: return high
	}
	return low
}

@(private="file")
texture_shortest :: proc "contextless" (sector: i32) -> f32 {
	result := 128
	for index in g_level.around[sector] {
		for side in g_level.lines[index].sides {
			if side >= 0 && g_level.sides[side].lower != 0 {
				result = min(result, g_textures[g_level.sides[side].lower].height)
			}
		}
	}
	return f32(result)
}

// -- New ones --

@(private="file")
mover_new :: proc "contextless" (mover: Mover) {
	if _, ok := dsa.pool_add(&g_movers, mover); ok {
		g_level.sectors[mover.sector].mover = true
	}
}

// Stops one, or sets one going that was stopped. False if there is none.
@(private="file")
mover_stop :: proc "contextless" (sector: i32, does: Does, stop: bool) -> (done: bool) {
	at := 0
	for mover in dsa.pool_each(&g_movers, &at) {
		if mover.sector == sector && mover.does == does && bool(mover.stopped) != stop {
			mover.stopped = b32(stop)
			done = true
		}
	}
	return
}

@(private="file")
door_new :: proc "contextless" (index: i32, special: ^Special) {
	sector := &g_level.sectors[index]
	closes := special.does == .Door_Close || special.does == .Door_Close_Open
	high := sector.ceiling if closes else around(index, .Lowest_Ceiling, sector.ceiling) - 4
	mover_new({
		sector = index, does = special.does, is_ceiling = true, way = -1 if closes else 1, speed = special.speed, low = sector.floor, high = high,
		rest = CLOSE_REST if special.does == .Door_Close_Open else DOOR_REST,
	})
	fast := special.speed >= BLAZE
	if closes {
		sound_sector(.BDCLS if fast else .DORCLS, index)
	} else if sector.ceiling != high {
		sound_sector(.BDOPN if fast else .DOROPN, index)
	}
}

@(private="file")
floor_new :: proc "contextless" (index: i32, line: ^Line, special: ^Special) {
	sector := &g_level.sectors[index]
	to := sector.floor
	#partial switch special.to {
	case .Lowest_Floor:          to = min(around(index, .Lowest_Floor, to), to)
	case .Highest_Floor:         to = around(index, .Highest_Floor, to)
	case .Highest_Floor_And_8:
		to = around(index, .Highest_Floor, to)
		if to != sector.floor {
			to += 8
		}
	case .Next_Floor:            to = around(index, .Next_Floor, to)
	case .Lowest_Ceiling:        to = min(around(index, .Lowest_Ceiling, sector.ceiling), sector.ceiling)
	case .Lowest_Ceiling_Less_8: to = min(around(index, .Lowest_Ceiling, sector.ceiling), sector.ceiling) - 8
	case .Up_24:                 to += 24
	case .Up_32:                 to += 32
	case .Up_512:                to += 512
	case .Up_Texture:            to += texture_shortest(index)
	}
	mover := Mover{sector = index, does = .Floor, way = 1 if to > sector.floor else -1, speed = special.speed, low = to, high = to, crushes = b32(special.crushes)}
	switch special.change {
	case .None:
	case .Trigger, .Trigger_Rest:
		if line.sectors[0] >= 0 {
			model := &g_level.sectors[line.sectors[0]]
			sector.floor_flat = model.floor_flat
			sector.special = model.special if special.change == .Trigger_Rest else 0
			sector.stays = b32(special.change == .Trigger)
		}
	case .Numeric:
		mover.changes, mover.flat, mover.special = true, sector.floor_flat, sector.special
		for number in g_level.around[index] {
			beyond := sector_beyond(&g_level.lines[number], index)
			if beyond >= 0 && g_level.sectors[beyond].floor == to {
				mover.flat, mover.special = g_level.sectors[beyond].floor_flat, g_level.sectors[beyond].special
				break
			}
		}
	}
	mover_new(mover)
}

// From step to step, as long as the floor looks the same. DOOM Specs 4-3-2, note 14
@(private="file")
stairs_new :: proc "contextless" (first: i32, special: ^Special) {
	rise := f32(16 if special.crushes else 8)
	here := first
	to := g_level.sectors[first].floor
	flat := g_level.sectors[first].floor_flat
	for {
		to += rise
		mover_new({sector = here, does = .Floor, way = 1 if to > g_level.sectors[here].floor else -1, speed = special.speed, low = to, high = to, crushes = b32(special.crushes)})
		next := i32(-1)
		for index in g_level.around[here] {
			line := &g_level.lines[index]
			if .Two_Sided not_in line.flags || line.sectors[0] != here || line.sectors[1] < 0 {
				continue
			}
			other := &g_level.sectors[line.sectors[1]]
			if other.floor_flat != flat {
				continue
			}
			if other.mover {
				to += 0 // it was moved already, as part of these stairs or of something else
				continue
			}
			next = line.sectors[1]
			break
		}
		if next < 0 {
			return
		}
		here = next
	}
}

// A pillar goes down and the ring around it up, both to the height of what is outside. Note 12
@(private="file")
donut_new :: proc "contextless" (pillar: i32, special: ^Special) {
	if len(g_level.around[pillar]) == 0 {
		return
	}
	ring := sector_beyond(&g_level.lines[g_level.around[pillar][0]], pillar)
	if ring < 0 {
		return
	}
	for index in g_level.around[ring] {
		line := &g_level.lines[index]
		outside := sector_beyond(line, ring)
		if outside < 0 || outside == pillar || line.sectors[1] == pillar {
			continue
		}
		model := g_level.sectors[outside]
		to := model.floor
		mover_new({sector = ring, does = .Floor, way = 1 if to > g_level.sectors[ring].floor else -1, speed = special.speed, low = to, high = to, changes = true, flat = model.floor_flat})
		own := &g_level.sectors[pillar]
		mover_new({sector = pillar, does = .Floor, way = 1 if to > own.floor else -1, speed = special.speed, low = to, high = to})
		return
	}
}

// -- Moving --

// Sets the height, and what stands there follows. True if something has less room now and does not fit: then all is
// as before, unless it crushes.
@(private="file")
plane_move :: proc "contextless" (index: i32, is_ceiling: bool, to: f32, crushes: bool) -> (blocked: bool) {
	sector := &g_level.sectors[index]
	height := &sector.ceiling if is_ceiling else &sector.floor
	was := height^
	height^ = to
	if things_fit(index, crushes) {
		return false
	}
	if !crushes {
		height^ = was
		things_fit(index, false)
	}
	return true
}

@(private="file")
things_fit :: proc "contextless" (sector: i32, crushes: bool) -> (fit: bool) {
	fit = true
	box := g_level.boxes[sector]
	at := 0
	for thing, handle in dsa.pool_each(&g_things, &at) {
		if !math.box_touches_box(box, box_of(thing.at, thing.radius)) || .Ghost in thing.flags {
			continue
		}
		on_floor := thing.z == thing.floor
		had := thing.ceiling - thing.floor
		room := spot_lines(thing, thing.at, true)
		thing.floor, thing.ceiling, thing.low = room.floor, room.ceiling, room.low
		if on_floor && .Hangs not_in thing.flags {
			thing.z = thing.floor
		} else if thing.z + thing.height > thing.ceiling || .Hangs in thing.flags {
			thing.z = thing.ceiling - thing.height
		}
		// What was stuck before, here or next to it, does not hold up anything.
		if thing.ceiling - thing.floor >= min(thing.height, had) {
			continue
		}
		switch {
		case .Corpse in thing.flags && thing.kind != .Player:
			if thing.kind != .Mess {
				thing.kind = .Mess // nothing is left but blood
				thing.flags -= {.Solid}
				thing.height, thing.radius = 0, 0
				thing_play(thing, handle, .Stand)
				sound_at(.SLOP, thing.at)
			}
		case .Dropped in thing.flags: dsa.pool_remove(&g_things, handle)
		case .Shootable in thing.flags:
			fit = false
			if crushes && g_world.ticks % 4 == 0 {
				hurt(thing, handle, 10, {})
				blood, _ := thing_new(.Blood, thing.at, thing.z + thing.height / 2)
				blood.velocity = {random_spread(), random_spread()} * 16
			}
		}
	}
	return
}

movers_tick :: proc "contextless" () {
	at := 0
	for mover, handle in dsa.pool_each(&g_movers, &at) {
		if mover.stopped {
			continue
		}
		sector := &g_level.sectors[mover.sector]
		if mover.way == 0 {
			mover.left -= 1
			if mover.left > 0 {
				continue
			}
			mover.way = mover.next_way
			#partial switch mover.does {
			case .Door:            sound_sector(.BDCLS if mover.speed >= BLAZE else .DORCLS, mover.sector)
			case .Door_Close_Open: sound_sector(.DOROPN, mover.sector)
			case .Lift, .Swing:    sound_sector(.PSTART, mover.sector)
			}
		}
		now := sector.ceiling if mover.is_ceiling else sector.floor
		goal := mover.high if mover.way > 0 else mover.low
		speed := mover.speed
		there := false
		to := now + mover.way * speed
		if (goal - to) * mover.way <= 0 {
			to, there = goal, true
		}
		if plane_move(mover.sector, bool(mover.is_ceiling), to, bool(mover.crushes)) {
			#partial switch mover.does {
			case .Door:
				if mover.way < 0 {
					mover.way = 1
					sound_sector(.DOROPN, mover.sector)
				}
			case .Lift, .Swing:
				mover.way = -mover.way
				sound_sector(.PSTART, mover.sector)
			}
			if !mover.crushes {
				continue
			}
		}
		if !there {
			if mover.does == .Floor || mover.does == .Ceiling || mover.does == .Crusher {
				if g_world.ticks % 8 == 0 {
					sound_sector(.STNMOV, mover.sector)
				}
			}
			continue
		}
		done := true
		#partial switch mover.does {
		case .Door:            done = !mover_rest(mover, mover.way > 0, -1)
		case .Door_Close_Open: done = !mover_rest(mover, mover.way < 0, 1)
		case .Lift:
			sound_sector(.PSTOP, mover.sector)
			done = !mover_rest(mover, mover.way < 0, 1)
		case .Swing:
			sound_sector(.PSTOP, mover.sector)
			done = !mover_rest(mover, true, -mover.way)
		case .Crusher:
			mover.way = -mover.way
			done = false
		case .Floor:
			sound_sector(.PSTOP, mover.sector)
			if mover.changes {
				sector.floor_flat, sector.special = mover.flat, mover.special
			}
		}
		if done {
			sector.mover = false
			dsa.pool_remove(&g_movers, handle)
		}
	}
}

@(private="file")
mover_rest :: proc "contextless" (mover: ^Mover, rests: bool, next: f32) -> bool {
	if rests {
		mover.way, mover.next_way, mover.left = 0, next, mover.rest
	}
	return rests
}

// -- Teleports --

teleport :: proc "contextless" (line: ^Line, from_side: int, thing: ^Thing, self: dsa.Handle) -> bool {
	if from_side != 0 {
		return false // so that one can walk out of it
	}
	target: ^Thing
	at := 0
	for other in dsa.pool_each(&g_things, &at) {
		if other.kind == .Teleport_Target && g_level.sectors[other.sector].tag == line.tag && (target == nil || other.sector < target.sector) {
			target = other
		}
	}
	if target == nil {
		return false
	}
	// Whoever is there makes room, for the player at least.
	at = 0
	for other, handle in dsa.pool_each(&g_things, &at) {
		apart := math.abs_each(other.at - target.at)
		if .Shootable not_in other.flags || handle == self || max(apart.x, apart.y) >= other.radius + thing.radius {
			continue
		}
		if thing.kind != .Player {
			return false
		}
		hurt(other, handle, 10000, self)
	}
	from := thing.at
	thing.at = target.at
	thing.sector = sector_at(thing.at)
	room := spot_lines(thing, thing.at, true)
	thing.floor, thing.ceiling, thing.low = room.floor, room.ceiling, room.low
	thing.z, thing.velocity, thing.rise = room.floor, 0, 0
	thing.angle = target.angle
	teleport_fog(from)
	teleport_fog(thing.at + math.from_angle(thing.angle) * 20)
	if thing.kind == .Player {
		thing.reaction = 18 // ticks in which it stands still
		g_player.view_height = VIEW_EYE
	}
	return true
}

// -- Lights, and what a sector does by itself --

@(private="file")
light_new :: proc "contextless" (sector, kind: i32) {
	if g_light_count == LIGHTS_MOST {
		return
	}
	s := &g_level.sectors[sector]
	light := Light{sector = sector, kind = kind, high = s.light, low = light_around(sector, .Lowest_Light), left = 1, way = -1}
	switch kind {
	case 1:         light.dark, light.lit = 8, 64
	case 2, 4, 12:  light.dark, light.lit = 15, 5
	case 3, 13:     light.dark, light.lit = 35, 5
	case 17:        light.low += 16
	}
	if light.low == light.high && kind != 1 && kind != 8 && kind != 17 {
		light.low = 0
	}
	if kind == 2 || kind == 3 || kind == 4 {
		light.left = random(1, 9)
	}
	g_lights[g_light_count] = light
	g_light_count += 1
}

lights_tick :: proc "contextless" () {
	for &light in g_lights[:g_light_count] {
		sector := &g_level.sectors[light.sector]
		if light.kind == 8 {
			sector.light += light.way * 8
			if sector.light <= light.low || sector.light >= light.high {
				sector.light = clamp(sector.light, light.low, light.high)
				light.way = 1 if sector.light == light.low else -1
			}
			continue
		}
		light.left -= 1
		if light.left > 0 {
			continue
		}
		if light.kind == 17 {
			sector.light = max(light.high - random(0, 4) * 16, light.low)
			light.left = 4
			continue
		}
		is_lit := sector.light == light.high
		sector.light = light.low if is_lit else light.high
		light.left = light.dark if is_lit else light.lit
		if light.kind == 1 {
			light.left = random(1, int(light.left) + 1)
		}
	}
}

specials_open :: proc "contextless" () {
	g_movers, g_buttons, g_light_count = {}, {}, 0
	for &sector, i in g_level.sectors {
		index := i32(i)
		switch sector.special {
		case 1, 2, 3, 4, 8, 12, 13, 17: light_new(index, sector.special)
		case 9:  g_world.secrets_total += 1
		case 10:
			mover_new({sector = index, does = .Door_Close, is_ceiling = true, next_way = -1, left = 30 * RATE, speed = DOOR, low = sector.floor, high = sector.ceiling})
		case 14:
			mover_new({sector = index, does = .Door, is_ceiling = true, next_way = 1, left = 300 * RATE, speed = DOOR, rest = DOOR_REST, low = sector.floor, high = around(index, .Lowest_Ceiling, sector.ceiling) - 4})
		}
	}
}

specials_tick :: proc "contextless" () {
	movers_tick()
	lights_tick()
	for &line in g_level.lines {
		if line.special == 48 {
			g_level.sides[line.sides[0]].offset.x += 1
		}
	}
	for &button in g_buttons {
		if button.left == 0 {
			continue
		}
		button.left -= 1
		if button.left == 0 {
			side := &g_level.sides[button.side]
			switch button.part {
			case 0: side.upper = button.texture
			case 1: side.middle = button.texture
			case 2: side.lower = button.texture
			}
			sound_sector(.SWTCHN, side.sector)
		}
	}
}
