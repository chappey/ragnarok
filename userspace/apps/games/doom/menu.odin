package doom

import "lib:fmt"
import "lib:ui/game"

// The menu, over whatever else is on the screen. The game waits meanwhile.

Page :: enum u8 {
	Closed,
	Main,
	Episode,
	Skill,
	Options,
	Load,
	Save,
	Help,
	Quit,
	Note, // one line, until a key is pressed
}

g_page: Page
@(private="file")
g_row: int
@(private="file")
g_episode: int
@(private="file")
g_note: string

g_mouse_speed: int = 6 // of 15

@(private="file")
g_stick_rests: bool // it has been in the middle since it last counted

@(private="file")
Item :: struct {
	lump, text: string, // the text is for a WAD that has no such lump
}

@(private="file", rodata)
g_main := []Item{{"M_NGAME", "New game"}, {"M_OPTION", "Options"}, {"M_LOADG", "Load game"}, {"M_SAVEG", "Save game"}, {"M_RDTHIS", "Help"}, {"M_QUITG", "Quit"}}
@(private="file", rodata)
g_episodes := []Item{{"M_EPI1", "Episode 1"}, {"M_EPI2", "Episode 2"}, {"M_EPI3", "Episode 3"}, {"M_EPI4", "Episode 4"}}
@(private="file", rodata)
g_skills := []Item{{"M_JKILL", "Easiest"}, {"M_ROUGH", "Easy"}, {"M_HURT", "Normal"}, {"M_ULTRA", "Hard"}, {"M_NMARE", "Nightmare"}}
@(private="file", rodata)
g_options := []Item{{"M_SFXVOL", "Sound"}, {"M_MUSVOL", "Music"}, {"M_MSENS", "Mouse"}, {"M_ENDGAM", "End game"}}

ROW_HEIGHT :: 16

menu_open :: proc "contextless" (page: Page) {
	if g_page == .Closed {
		g_stick_rests = false // the player may still be walking with it
	}
	g_page, g_row = page, 0
	#partial switch page {
	case .Closed, .Note:
	case .Skill:       g_row = 2
	case .Load, .Save: slots_look()
	}
	sound_everywhere(.SWTCHX if page == .Closed else .SWTCHN)
}

@(private="file")
note_open :: proc "contextless" (text: string) {
	g_note = text
	menu_open(.Note)
}

@(private="file")
row_count :: proc "contextless" () -> int {
	#partial switch g_page {
	case .Main:    return len(g_main)
	case .Skill:   return len(g_skills)
	case .Options: return len(g_options)
	case .Load, .Save: return SLOTS
	case .Episode:
		for i in 0 ..< len(g_episodes) {
			if !level_exists(i + 1, 1) {
				return i
			}
		}
		return len(g_episodes)
	}
	return 0
}

// The left stick as four keys: one press each time that it is pushed.
@(private="file")
stick_push :: proc "contextless" () -> (push: [2]int) {
	stick := game.stick(.Left)
	far := max(abs(stick.x), abs(stick.y))
	if far < 0.3 { // our choice, as is what follows
		g_stick_rests = true
	} else if far > 0.6 && g_stick_rests {
		g_stick_rests = false
		if abs(stick.x) > abs(stick.y) {
			push.x = 1 if stick.x > 0 else -1
		} else {
			push.y = 1 if stick.y > 0 else -1
		}
	}
	return
}

menu_tick :: proc "contextless" () {
	push := stick_push()
	yes := game.was_pressed(.Enter) || game.was_pressed(.Space) || game.was_pressed(game.Pad.South)
	if game.was_pressed(game.Pad.Start) {
		menu_open(.Closed)
		return
	}
	if game.was_pressed(.Escape) || game.was_pressed(game.Pad.East) {
		#partial switch g_page {
		case .Episode, .Options, .Load, .Save, .Help, .Quit: menu_open(.Main)
		case .Skill: menu_open(.Episode if level_exists(2, 1) else .Main)
		case: menu_open(.Closed)
		}
		return
	}
	#partial switch g_page {
	case .Help, .Note:
		if yes {
			menu_open(.Closed)
		}
		return
	case .Quit:
		if yes || game.was_pressed(.Y) {
			game.quit()
		} else if game.was_pressed(.N) {
			menu_open(.Closed)
		}
		return
	}
	count := max(row_count(), 1)
	was := g_row
	if game.was_pressed(.Down) || game.was_pressed(game.Pad.Pad_Down) || push.y > 0 {
		g_row = (g_row + 1) % count
	}
	if game.was_pressed(.Up) || game.was_pressed(game.Pad.Pad_Up) || push.y < 0 {
		g_row = (g_row + count - 1) % count
	}
	if g_row != was {
		sound_everywhere(.PSTOP)
	}
	if g_page == .Options && g_row < 3 {
		by := int(game.was_pressed(game.Key.Right) || game.was_pressed(game.Pad.Pad_Right) || push.x > 0) -
		      int(game.was_pressed(game.Key.Left) || game.was_pressed(game.Pad.Pad_Left) || push.x < 0)
		if by != 0 {
			setting := [?]^int{&g_noise_volume, &g_music_volume, &g_mouse_speed}[g_row]
			setting^ = clamp(setting^ + by, 0, 15)
			music_volume_set()
			sound_everywhere(.STNMOV)
		}
	}
	if yes {
		row_take()
	}
}

@(private="file")
row_take :: proc "contextless" () {
	#partial switch g_page {
	case .Main:
		switch g_row {
		case 0: menu_open(.Episode if level_exists(2, 1) else .Skill)
			g_episode = 1
		case 1: menu_open(.Options)
		case 2: menu_open(.Load)
		case 3:
			switch {
			case g_state != .Level || !player_lives(): note_open("There is no game to save")
			case !can_save():                          note_open("There is no folder to save in")
			case:                                      menu_open(.Save)
			}
		case 4: menu_open(.Help)
		case 5: menu_open(.Quit)
		}
	case .Episode:
		g_episode = g_row + 1
		menu_open(.Skill)
	case .Skill:
		skill := Skill(g_row)
		menu_open(.Closed)
		game_begin(g_episode, 1, skill)
	case .Options:
		if g_row == 3 {
			title_open()
			menu_open(.Closed)
		}
	case .Load:
		if g_slots[g_row].count == 0 {
			sound_everywhere(.OOF)
			return
		}
		if wrong := game_load(g_row); wrong != "" {
			note_open(wrong)
			return
		}
		g_state = .Level
		menu_open(.Closed)
	case .Save:
		if wrong := game_save(g_row); wrong != "" {
			note_open(wrong)
			return
		}
		menu_open(.Closed)
		message_show("The game is saved")
	}
}

// -- How it looks --

menu_draw :: proc "contextless" (screen: ^Screen) {
	#partial switch g_page {
	case .Closed: return
	case .Main:
		lump_draw(screen, 94, 2, "M_DOOM")
		items_draw(screen, 97, 64, g_main)
	case .Episode:
		lump_draw(screen, 54, 38, "M_EPISOD")
		items_draw(screen, 48, 63, g_episodes[:row_count()])
	case .Skill:
		lump_draw(screen, 96, 14, "M_NEWG")
		lump_draw(screen, 54, 38, "M_SKILL")
		items_draw(screen, 48, 63, g_skills)
	case .Options:
		lump_draw(screen, 108, 15, "M_OPTTTL")
		for item, i in g_options {
			y := 50 + i * 2 * ROW_HEIGHT
			item_draw(screen, 80, y, item)
			if i < 3 {
				slider_draw(screen, 80, y + ROW_HEIGHT, [?]int{g_noise_volume, g_music_volume, g_mouse_speed}[i])
			}
		}
		skull_draw(screen, 80, 50 + g_row * 2 * ROW_HEIGHT)
	case .Load, .Save:
		lump_draw(screen, 72, 28, "M_LOADG" if g_page == .Load else "M_SAVEG")
		for slot, i in g_slots {
			text: [64]u8
			line := "Empty"
			if slot.count > 0 {
				line = fmt.bprintf(text[:], "E%iM%i   %s   %i:%i%i", slot.episode, slot.map_number, g_skills[clamp(slot.skill, 0, 4)].text, slot.seconds / 60, slot.seconds % 60 / 10, slot.seconds % 10)
			}
			slot_draw(screen, 80, 54 + i * ROW_HEIGHT, line)
		}
		skull_draw(screen, 80, 50 + g_row * ROW_HEIGHT)
	case .Help:
		screen^ = {}
		lines := [?]string {
			"Arrows  walk and turn", "Mouse  turn. Super lets go of it", "W A S D  walk and step aside", "Shift  run", "Control or left button  fire", "Space or E  open and press",
			"1 to 7  weapons", "Tab  map", "Escape  menu",
		}
		text_center(screen, 20, "How to play")
		for line, i in lines {
			text_put(screen, 60, 46 + i * 14, line)
		}
	case .Quit:
		text_center(screen, 90, "Do you really want to leave?")
		text_center(screen, 104, "Y: yes    N: no")
	case .Note: text_center(screen, 96, g_note)
	}
}

@(private="file")
item_draw :: proc "contextless" (screen: ^Screen, x, y: int, item: Item) {
	if !lump_draw(screen, x, y, item.lump) {
		text_put(screen, x, y + 4, item.text)
	}
}

@(private="file")
items_draw :: proc "contextless" (screen: ^Screen, x, y: int, items: []Item) {
	for item, i in items {
		item_draw(screen, x, y + i * ROW_HEIGHT, item)
	}
	skull_draw(screen, x, y + g_row * ROW_HEIGHT)
}

@(private="file")
skull_draw :: proc "contextless" (screen: ^Screen, x, y: int) {
	lump_draw(screen, x - 32, y - 5, "M_SKULL1" if game.ticks() / 8 % 2 == 0 else "M_SKULL2")
}

@(private="file")
slider_draw :: proc "contextless" (screen: ^Screen, x, y, value: int) {
	lump_draw(screen, x, y, "M_THERML")
	for i in 0 ..< 16 {
		lump_draw(screen, x + 8 + i * 8, y, "M_THERMM")
	}
	lump_draw(screen, x + 8 + 16 * 8, y, "M_THERMR")
	lump_draw(screen, x + 8 + value * 8, y, "M_THERMO")
}

@(private="file")
slot_draw :: proc "contextless" (screen: ^Screen, x, y: int, text: string) {
	lump_draw(screen, x - 8, y + 7, "M_LSLEFT")
	for i in 0 ..< 24 {
		lump_draw(screen, x + i * 8, y + 7, "M_LSCNTR")
	}
	lump_draw(screen, x + 24 * 8, y + 7, "M_LSRGHT")
	text_put(screen, x, y, text)
}
