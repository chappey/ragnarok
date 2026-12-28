package doom

import "lib:dsa"
import "lib:fmt"

// The status bar and all that is written on the screen. Where everything belongs is from looking at the game.

lump_draw :: proc "contextless" (screen: ^Screen, x, y: int, name: string) -> bool {
	lump := lump_find(&g_wad, name) or_return
	picture := picture_open(lump) or_return
	picture_draw(screen, x, y, &picture)
	return true
}

lump_width :: proc "contextless" (name: string) -> int {
	if lump, found := lump_find(&g_wad, name); found {
		if picture, ok := picture_open(lump); ok {
			return picture.width
		}
	}
	return 0
}

// -- Text in the small letters of the game --

LETTER_SPACE  :: 4
LETTER_HEIGHT :: 8

@(private="file")
letter_open :: proc "contextless" (c: u8) -> (picture: Picture, ok: bool) {
	c := c
	if c >= 'a' && c <= 'z' {
		c -= 32
	}
	if c <= ' ' || c > '_' {
		return
	}
	name: [16]u8
	return picture_open(lump_find(&g_wad, fmt.bprintf(name[:], "STCFN0%i", int(c))) or_return)
}

text_width :: proc "contextless" (text: string) -> (width: int) {
	for i in 0 ..< len(text) {
		letter, ok := letter_open(text[i])
		width += letter.width if ok else LETTER_SPACE
	}
	return
}

text_put :: proc "contextless" (screen: ^Screen, x, y: int, text: string) {
	at := x
	for i in 0 ..< len(text) {
		if letter, ok := letter_open(text[i]); ok {
			picture_draw(screen, at, y, &letter)
			at += letter.width
		} else {
			at += LETTER_SPACE
		}
	}
}

text_center :: proc "contextless" (screen: ^Screen, y: int, text: string) {
	text_put(screen, (WIDTH - text_width(text)) / 2, y, text)
}

// Digits that end at x. `font` is what their lumps begin with.
number_put :: proc "contextless" (screen: ^Screen, x, y: int, font: string, value: int) {
	at, left := x, max(value, 0)
	for {
		name: [16]u8
		digit := fmt.bprintf(name[:], "%s%i", font, left % 10)
		at -= lump_width(digit)
		lump_draw(screen, at, y, digit)
		left /= 10
		if left == 0 {
			return
		}
	}
}

// -- The status bar --

hud_draw :: proc "contextless" (screen: ^Screen) {
	p := &g_player
	thing := dsa.pool_get(&g_things, p.thing)
	if thing == nil {
		return
	}
	lump_draw(screen, 0, VIEW_HEIGHT, "STBAR")
	if ammo := g_weapons[p.weapon].ammo; ammo != .None {
		number_put(screen, 44, 171, "STTNUM", int(p.ammo[ammo]))
	}
	number_put(screen, 90, 171, "STTNUM", int(thing.health))
	lump_draw(screen, 90, 171, "STTPRCNT")
	number_put(screen, 221, 171, "STTNUM", int(p.armor))
	lump_draw(screen, 221, 171, "STTPRCNT")

	lump_draw(screen, 104, VIEW_HEIGHT, "STARMS")
	for weapon in Weapon.Pistol ..= Weapon.Bfg {
		i := int(weapon) - 1
		name: [16]u8
		lump_draw(screen, 111 + i % 3 * 12, 172 + i / 3 * 10, fmt.bprintf(name[:], "%s%i", "STYSNUM" if weapon in p.weapons else "STGNUM", i + 2))
	}
	for row in 0 ..< 3 {
		card, skull := Key_Item(row), Key_Item(row + 3)
		if card in p.keys || skull in p.keys {
			name: [16]u8
			lump_draw(screen, 239, 171 + row * 10, fmt.bprintf(name[:], "STKEYS%i", row + 3 if skull in p.keys else row))
		}
	}
	for ammo, row in ([4]Ammo{.Bullets, .Shells, .Rockets, .Cells}) {
		number_put(screen, 288, 173 + row * 6, "STYSNUM", int(p.ammo[ammo]))
		number_put(screen, 314, 173 + row * 6, "STYSNUM", int(p.ammo_most[ammo]))
	}
	face_draw(screen, thing)
}

@(private="file")
face_draw :: proc "contextless" (screen: ^Screen, thing: ^Thing) {
	p := &g_player
	pain := clamp((100 - int(thing.health)) / 20, 0, 4)
	name: [16]u8
	face: string
	switch {
	case thing.health <= 0:                            face = "STFDEAD0"
	case bool(p.god) || p.powers[.Invulnerability] > 0: face = "STFGOD0"
	case p.grins > 0:                                  face = fmt.bprintf(name[:], "STFEVL%i", pain)
	case p.red > 20:                                   face = fmt.bprintf(name[:], "STFOUCH%i", pain)
	case p.hurt_left > 0 && p.hurt_side > 0:           face = fmt.bprintf(name[:], "STFTL%i0", pain)
	case p.hurt_left > 0 && p.hurt_side < 0:           face = fmt.bprintf(name[:], "STFTR%i0", pain)
	case p.hurt_left > 0 || p.shots > 10:              face = fmt.bprintf(name[:], "STFKILL%i", pain)
	case:
		// It looks around, half a second each way.
		looks := [8]int{1, 0, 1, 2, 1, 1, 2, 0}
		face = fmt.bprintf(name[:], "STFST%i%i", pain, looks[g_world.ticks / 17 % 8])
	}
	lump_draw(screen, 143, VIEW_HEIGHT, face)
}

message_draw :: proc "contextless" (screen: ^Screen) {
	if g_player.message_left > 0 {
		text_put(screen, 0, 0, string(g_player.message[:g_player.message_count]))
	}
}

// Red when hurt, golden with something new, green in the suit. DOOM Specs 8-1
palette_now :: proc "contextless" () -> ^Palette {
	index := 0
	p := &g_player
	if g_state == .Level {
		switch {
		case p.red > 0:                                        index = 1 + int(min((p.red + 7) / 8, 7))
		case p.gold > 0:                                       index = 9 + int(min((p.gold + 7) / 8, 3))
		case p.powers[.Suit] > 0 && power_shines(.Suit):       index = 13
		}
	}
	return &g_palettes[index if index < len(g_palettes) else 0]
}
