package mines

import "lib:encoding/ini"
import "lib:ipc"
import "lib:strconv"
import "lib:system/config"
import "lib:ui/app"

// The best time of each level that has a name, in milliseconds. 0: it was never won.

TIME_MOST :: 24 * 60 * 60 * 1000 // our choice: nothing in the file that is above it counts
RETRY_US  :: 2 * SECOND_US // our choice

g_scores_file: ^ipc.Files // of all games, each with a section of its own. nil: it was not given, and what we know lasts as long as the window
g_best: [len(LEVELS)]int
g_is_best: bool // the last game was
g_best_lost: bool // the file could not be written, and trying again soon would not help
g_best_us: u64 // when to try again to write them. 0: there is nothing to write

@(private="file", rodata)
KEYS := [len(LEVELS)]string{"beginner", "intermediate", "expert"}

best_load :: proc "contextless" () {
	g_scores_file = app.file_find("scores.ini")
	if g_scores_file != nil {
		text, _ := config.load(g_scores_file)
		best_read(text)
	}
}

// Takes over each time that is better than what is known, so nothing is lost in whichever order it is done.
best_read :: proc "contextless" (text: string) {
	r := ini.reader(text)
	for section, key, value in ini.next(&r) {
		if section != "mines" {
			continue
		}
		for name, i in KEYS {
			if key == name {
				time := int(ini.parse_i64(value) or_else 0)
				best_add(i, time)
			}
		}
	}
}

best_add :: proc "contextless" (level, time: int) -> bool {
	if time <= 0 || time > TIME_MOST || g_best[level] != 0 && time >= g_best[level] {
		return false
	}
	g_best[level] = time
	return true
}

// The game was won.
best_keep :: proc "contextless" () {
	g_is_best = g_level < len(LEVELS) && best_add(g_level, max(int((g_ended_us - g_begun_us) / 1000), 1))
	if g_is_best {
		best_save()
	}
}

best_save :: proc "contextless" () {
	g_best_us = 0
	if g_scores_file == nil {
		return
	}
	error := config.section_change(g_scores_file, "", "mines", best_put)
	g_best_lost = error != .None && error != .Busy
	if error == .Busy {
		g_best_us = ipc.now_us() + RETRY_US
	}
}

@(private="file")
best_put :: proc "contextless" (text: string, w: ^ini.Writer, data: rawptr) -> ini.Error {
	best_read(text)
	for time, i in g_best {
		if time > 0 {
			digits: [20]u8
			ini.put(w, "mines", KEYS[i], strconv.format_u64(&digits, u64(time))) or_return
		}
	}
	return .None
}
