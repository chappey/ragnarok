package launcher

import "lib:encoding/ini"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:system/config"

// Which apps the user opens, how often and when last, in a file of the user. They stand in a strip at the top, and
// come first among those that fit equally well.

RECENT_FILE  :: "launcher_recent.ini"
RECENT_MOST  :: 32 // our choice: more than there are apps
STRIP_MOST   :: 6 // our choice
LAUNCHES_ALL :: 400 // our choice: from there on each counts half, so that old habits fade
HOUR         :: 3600 // seconds

@(private = "file")
Recent :: struct {
	name:     string,
	launches: u64,
	last:     i64, // Unix seconds
}

@(private = "file")
g_recent: [RECENT_MOST]Recent
@(private = "file")
g_recent_count: int
g_strip: [STRIP_MOST]int // items
g_strip_count: int
g_strip_at := -1 // the one that is picked. -1: something in the list is

recent_read :: proc "contextless" () {
	if at := home(); at != nil {
		text, _ := config.load(&at.files, RECENT_FILE)
		recent_take(text)
		strip_make()
	}
}

// The names stay where they are in the text.
@(private = "file")
recent_take :: proc "contextless" (text: string) {
	g_recent_count = 0
	r := ini.reader(text)
	for section, key, value in ini.next(&r) {
		if section != "recent" || g_recent_count == RECENT_MOST {
			continue
		}
		launches, digits := strconv.read_u64(value)
		if digits == 0 || digits == len(value) || value[digits] != ' ' {
			continue
		}
		if last, ok := ini.parse_i64(value[digits + 1:]); ok {
			g_recent[g_recent_count] = {key, min(launches, LAUNCHES_ALL), last}
			g_recent_count += 1
		}
	}
}

// How much an app is in use: launches count for more if the last one was not long ago. Our choice
@(private = "file")
habit :: proc "contextless" (r: ^Recent, now: i64) -> int {
	age, points := now - r.last, int(r.launches) * 4
	switch {
	case age < HOUR:          return points * 4
	case age < 24 * HOUR:     return points * 2
	case age < 7 * 24 * HOUR: return points
	}
	return points / 4
}

@(private = "file")
strip_make :: proc "contextless" () {
	now := ipc.now_unix()
	for &r in g_recent[:g_recent_count] {
		for &item, index in g_items[:g_item_count] {
			if item.tab != .Apps || item.folder != 0 || !strings.equal_fold(item_name(&item), r.name) {
				continue
			}
			item.habit = habit(&r, now)
			at := g_strip_count
			for at > 0 && g_items[g_strip[at - 1]].habit < item.habit {
				at -= 1
			}
			if at < STRIP_MOST {
				g_strip_count = min(g_strip_count + 1, STRIP_MOST)
				copy(g_strip[at + 1:g_strip_count], g_strip[at:])
				g_strip[at] = index
			}
			break
		}
	}
}

// Before the app is opened. If it cannot be written, only the habit is lost.
recent_add :: proc "contextless" (name: string) {
	files := home()
	if files == nil || !files.writable {
		return
	}
	name := name
	config.change(&files.files, RECENT_FILE, proc "contextless" (text: string, w: ^ini.Writer, data: rawptr) -> ini.Error {
		name := (^string)(data)^
		recent_take(text) // another launcher may have written it
		at, oldest, all := -1, 0, u64(0)
		for r, i in g_recent[:g_recent_count] {
			at = i if r.name == name else at
			oldest = i if r.last < g_recent[oldest].last else oldest
			all += r.launches
		}
		if at < 0 {
			at = oldest
			if g_recent_count < RECENT_MOST {
				at = g_recent_count
				g_recent_count += 1
			}
			g_recent[at] = {name = name}
		}
		g_recent[at].launches += 1
		g_recent[at].last = ipc.now_unix()
		ini.put_comment(w, "What the launcher opened: how often, and when last. It can be deleted") or_return
		for r in g_recent[:g_recent_count] {
			launches := r.launches / 2 if all >= LAUNCHES_ALL else r.launches
			value: [48]u8
			if launches > 0 {
				ini.put(w, "recent", r.name, fmt.bprintf(value[:], "%i %i", launches, r.last)) or_return
			}
		}
		return .None
	}, &name)
}
