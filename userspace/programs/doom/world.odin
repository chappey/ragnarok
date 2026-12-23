package doom

import "lib:dsa"
import "lib:math"

// The level that is played, one tick at a time. What changes in it holds no pointers. See save.odin

Next :: enum u8 {
	Here, // it goes on
	Again, // the player died
	Exit,
	Exit_Secret,
}

World :: struct {
	skill:                  Skill,
	next:                   Next,
	ticks:                  int, // since the level began
	random:                 math.Random,
	kills, kills_total:     int,
	items, items_total:     int,
	secrets, secrets_total: int,
}

g_world: World

// `fresh` is for a new game, and after a death: the player has nothing but a pistol. So has one who died on the way
// out of the last level.
level_open :: proc "contextless" (episode, map_number: int, skill: Skill, seed: u64, fresh: bool) {
	is_fresh := fresh || !player_lives()
	health := i32(100)
	if thing := dsa.pool_get(&g_things, g_player.thing); thing != nil && !is_fresh {
		health = thing.health
	}
	level_load(episode, map_number)
	level_look()
	g_world = {skill = skill, random = {seed}}
	things_open()
	specials_open()
	if is_fresh {
		player_new()
	} else {
		player_leave()
		dsa.pool_get(&g_things, g_player.thing).health = health
	}
	g_player.killer = {}
	g_player.view_height, g_player.dip = VIEW_EYE, 0
	g_player.next = g_player.weapon
	weapon_raise()
}

// What a level looks and sounds like, apart from what is in it
level_look :: proc "contextless" () {
	view_level_new()
	sky := Name{'S', 'K', 'Y', u8('0' + g_level.episode), 0, 0, 0, 0}
	index := texture_find(sky)
	if index == 0 {
		index = texture_find(name_of("SKY1"))
	}
	g_sky = texture_get(index) if index != 0 else nil
	map_open()
	text: [16]u8
	music_start(level_song(text[:]))
}

level_exit :: proc "contextless" (secret: bool) {
	g_world.next = .Exit_Secret if secret else .Exit
}

world_tick :: proc "contextless" (command: ^Command) {
	player_tick(command)
	things_tick()
	specials_tick()
	g_world.ticks += 1
}

world_draw :: proc "contextless" (screen: ^Screen) {
	textures_turn(g_world.ticks)
	view_draw(screen, player_camera())
	weapon_draw(screen)
}
