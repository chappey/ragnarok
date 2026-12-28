package doom

import "lib:dsa"
import "lib:draw"
import "lib:ui/game"
import "lib:math"

// The map of what the player has seen, or of everything with the computer's own.

g_map_is_open: bool
@(private="file")
g_map_follows: bool = true
@(private="file")
g_map_at: Vector2
@(private="file")
g_map_scale: f32 = 0.12 // pixels for each unit

map_open :: proc "contextless" () {
	g_map_is_open, g_map_follows = false, true
}

// Tab opens it. Then + and - change its size, and F lets go of the player so that the arrows move it.
map_tick :: proc "contextless" () {
	if game.was_pressed(.Tab) || game.was_pressed(game.Pad.Select) {
		g_map_is_open = !g_map_is_open
	}
	if !g_map_is_open {
		return
	}
	if game.is_down(.Equals) {
		g_map_scale = min(g_map_scale * 1.04, 2)
	}
	if game.is_down(.Minus) {
		g_map_scale = max(g_map_scale / 1.04, 0.02)
	}
	if game.was_pressed(.F) {
		g_map_follows = !g_map_follows
		message_show("The map follows you" if g_map_follows else "The map stays: move it with the arrows")
	}
	if player := dsa.pool_get(&g_things, g_player.thing); g_map_follows && player != nil {
		g_map_at = player.at
	} else {
		g_map_at += Vector2{game.axis(.Left, .Right), game.axis(.Down, .Up)} * (4 / g_map_scale)
	}
}

// True if the arrows move the map and not the player
map_has_arrows :: proc "contextless" () -> bool {
	return g_map_is_open && !g_map_follows
}

map_draw :: proc "contextless" (canvas: draw.Surface) {
	WALL    :: 0xFC0000
	STEP    :: 0xBC7848
	CEILING :: 0xFCFC00
	UNSEEN  :: 0x6C6C6C
	to := draw.clipped(canvas, {0, 0, WIDTH, VIEW_HEIGHT})
	for &line in g_level.lines {
		if .Not_On_Map in line.flags {
			continue
		}
		color: u32 = WALL
		if .Mapped not_in line.flags {
			if g_player.powers[.Map] == 0 {
				continue
			}
			color = UNSEEN
		} else if line.sectors[1] >= 0 && .Secret not_in line.flags {
			a, b := &g_level.sectors[line.sectors[0]], &g_level.sectors[line.sectors[1]]
			if a.floor != b.floor {
				color = STEP
			} else if a.ceiling != b.ceiling {
				color = CEILING
			} else {
				continue
			}
		}
		draw.line(to, on_map(line.a), on_map(line.b), color)
	}
	if player := dsa.pool_get(&g_things, g_player.thing); player != nil {
		ahead := math.from_angle(player.angle) * (6 / g_map_scale)
		tip, end := player.at + ahead, player.at - ahead
		draw.line(to, on_map(end), on_map(tip), 0xFFFFFF)
		for turn in ([2]f32{2.5, -2.5}) {
			draw.line(to, on_map(tip), on_map(tip + math.rotate(ahead, turn)), 0xFFFFFF)
		}
	}
}

@(private="file")
on_map :: proc "contextless" (p: Vector2) -> [2]int {
	off := (p - g_map_at) * g_map_scale
	return {WIDTH / 2 + int(math.floor(off.x)), VIEW_HEIGHT / 2 - int(math.floor(off.y))}
}
