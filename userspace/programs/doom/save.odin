package doom

import "base:intrinsics"
import "lib:app"
import "lib:ipc"

/*
Saved games: everything that changes in a level, one piece after another as it is in memory. That works because none
of it has a pointer. It only fits the same WAD and the same version of this program, and both are checked.
*/

SLOTS      :: 6
SAVE_BYTES :: 8 * 1024 * 1024 // our choice

Save_Header :: struct {
	magic:               [8]u8,
	sizes:               u64, // a sum of what each piece is made of
	wad:                 u64, // a sum of its directory
	sum:                 u64, // of all that follows the header
	count:               u64, // bytes of that
	episode, map_number: i32,
	skill:               i32,
	seconds:             i32,
}

@(private="file")
g_memory: []u8
@(private="file")
MAGIC :: "RAGDOOM1"

// Of each slot. A `count` of 0: nothing is there that fits.
g_slots: [SLOTS]Save_Header

can_save :: proc "contextless" () -> bool {
	return app.g_folder_count > 1 && app.g_folders[1].files.writable
}

// FNV-1a: http://www.isthe.com/chongo/tech/comp/fnv/
@(private="file")
sum_add :: proc "contextless" (sum: u64, bytes: []u8) -> u64 {
	sum := sum
	for c in bytes {
		sum = (sum ~ u64(c)) * 0x100000001b3
	}
	return sum
}

@(private="file")
SUM_START :: 0xcbf29ce484222325

@(private="file")
bytes_of :: proc "contextless" (value: ^$T) -> []u8 {
	return ([^]u8)(value)[:size_of(T)]
}

@(private="file")
bytes_of_all :: proc "contextless" (values: []$T) -> []u8 {
	return ([^]u8)(raw_data(values))[:len(values) * size_of(T)]
}

@(private="file")
pieces :: proc "contextless" () -> [10][]u8 {
	return {
		bytes_of(&g_world), bytes_of(&g_player), bytes_of(&g_things), bytes_of(&g_movers), bytes_of(&g_buttons), bytes_of(&g_lights),
		bytes_of(&g_light_count), bytes_of_all(g_level.sectors), bytes_of_all(g_level.sides), bytes_of_all(g_level.lines),
	}
}

@(private="file")
header_now :: proc "contextless" () -> (header: Save_Header) {
	copy(header.magic[:], MAGIC)
	header.sizes = SUM_START
	for size in ([?]int{size_of(World), size_of(Player), size_of(Thing), size_of(Mover), size_of(Light), size_of(Sector), size_of(Side), size_of(Line), len(Kind), len(Noise)}) {
		header.sizes = (header.sizes ~ u64(size)) * 0x100000001b3
	}
	header.wad = SUM_START
	for &lump in g_wad.lumps {
		size := len(lump.bytes)
		header.wad = sum_add(sum_add(header.wad, lump.name[:]), bytes_of(&size))
	}
	return
}

@(private="file")
slot_path :: proc "contextless" (slot: int) -> string {
	@(static) path: [9]u8
	copy(path[:], "doom0.sav")
	path[4] = u8('1' + slot)
	return string(path[:])
}

// What is in each slot, for the menu
slots_look :: proc "contextless" () {
	g_slots = {}
	if app.g_folder_count < 2 {
		return
	}
	files := &app.g_folders[1].files
	now := header_now()
	for &slot, i in g_slots {
		header: Save_Header
		if ipc.fs_call(files, .Open, slot_path(i)) != .None {
			continue
		}
		if count, error := ipc.fs_load(files, bytes_of(&header)); error != .None || count < size_of(header) {
			continue
		}
		if header.magic == now.magic && header.sizes == now.sizes && header.wad == now.wad && header.count <= SAVE_BYTES {
			slot = header
		}
	}
}

// `wrong` says why it did not work.
game_save :: proc "contextless" (slot: int) -> (wrong: string) {
	if !can_save() {
		return "There is no folder to save in"
	}
	save_memory()
	header := header_now()
	at := size_of(Save_Header)
	for piece in pieces() {
		if len(piece) > len(g_memory) - at {
			return "The game is too large to save"
		}
		at += copy(g_memory[at:], piece)
	}
	header.count = u64(at - size_of(Save_Header))
	header.sum = sum_add(SUM_START, g_memory[size_of(Save_Header):at])
	header.episode, header.map_number = i32(g_level.episode), i32(g_level.map_number)
	header.skill, header.seconds = i32(g_world.skill), i32(g_world.ticks / RATE)
	copy(g_memory, bytes_of(&header))

	files := &app.g_folders[1].files
	error := ipc.fs_call(files, .Create, slot_path(slot))
	if error == .None {
		for from := 0; error == .None; {
			count := copy(files.channel.data.bytes[:], g_memory[from:at])
			files.channel.count = u32(count)
			error = ipc.fs_call(files, .Write)
			from += count
			if count < ipc.FILE_BYTES {
				break
			}
		}
		end := ipc.fs_call(files, .Keep if error == .None else .Forget)
		error = end if error == .None else error
	}
	return ipc.fs_error_text(error)
}

game_load :: proc "contextless" (slot: int) -> (wrong: string) {
	if app.g_folder_count < 2 {
		return "There is no folder with games"
	}
	save_memory()
	files := &app.g_folders[1].files
	if error := ipc.fs_call(files, .Open, slot_path(slot)); error != .None {
		return ipc.fs_error_text(error)
	}
	count, error := ipc.fs_load(files, g_memory)
	if error != .None {
		return ipc.fs_error_text(error)
	}
	BAD :: "This game is damaged, or from another WAD"
	if count < size_of(Save_Header) {
		return BAD
	}
	header := intrinsics.unaligned_load((^Save_Header)(raw_data(g_memory)))
	now := header_now()
	body := g_memory[size_of(Save_Header):count]
	if header.magic != now.magic || header.sizes != now.sizes || header.wad != now.wad || header.count != u64(len(body)) ||
	   header.sum != sum_add(SUM_START, body) || !level_exists(int(header.episode), int(header.map_number)) {
		return BAD
	}
	level_load(int(header.episode), int(header.map_number))
	total := 0
	for piece in pieces() {
		total += len(piece)
	}
	if total != len(body) {
		return BAD // it cannot be, as it is the same WAD
	}
	at := 0
	for piece in pieces() {
		at += copy(piece, body[at:])
	}
	level_look()
	return ""
}

@(private="file")
save_memory :: proc "contextless" () {
	if g_memory == nil {
		g_memory = ipc.memory_new(SAVE_BYTES)[:SAVE_BYTES]
	}
}
