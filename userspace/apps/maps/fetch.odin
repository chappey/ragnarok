package maps

import "base:intrinsics"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:ui/app"

/*
Tiles from the server of OpenStreetMap, as its policy asks: only those in sight, few at a time, with a name that says who
asks, and asked for again only once the server's own time for them is over.
https://operations.osmfoundation.org/policies/tiles/ and Services 51.15
*/

STREAM_URL        :: "https://tile.openstreetmap.org/"
STREAM_AGENT      :: "RagnarokMaps/1.0 (+https://github.com/chappey/ragnarok)"
STREAM_CREDIT     :: "© OpenStreetMap contributors"
STREAM_LICENSE    :: "https://www.openstreetmap.org/copyright"
STREAM_ABOUT      :: "Open Database License: openstreetmap.org/copyright  Mistakes: openstreetmap.org/fixthemap"
STREAM_LEVEL_MOST :: 19 // the last one that the server has
FETCHES_MOST      :: 4 // our choice: at the same time
FETCH_BYTES_MOST  :: 256 * 1024 // our choice: some ten times a usual one
ANSWER_US         :: u64(30_000_000) // our choice: for one part of an answer
SETTLE_US         :: u64(120_000) // our choice: a map that still moves asks for nothing
RETRY_FIRST_US    :: u64(2_000_000) // our choice: twice as long after each failure, up to the next one
RETRY_MOST_US     :: u64(60_000_000)
FRESH_USUAL       :: i64(7 * 24 * 3600) // if the server does not say, as the policy asks
FRESH_MOST        :: i64(30 * 24 * 3600) // our choice

Fetch :: struct {
	net:         ipc.Net,
	tile:        Tile,
	busy:        bool,
	leaving:     bool, // it is not wanted any more, and the service has yet to hear of it
	unchanged:   bool, // 304: what we have is right
	since_us:    u64,
	fresh_until: i64,
	tag:         Tag,
	count:       int,
	bytes:       [FETCH_BYTES_MOST]u8,
}

g_fetches: [FETCHES_MOST]Fetch
g_fetch_count: int
g_streams: bool // what is not in the folder comes from the server
g_failed: bool // the last one that was asked for did not come
g_refused: u32 // the status with which the server wants no more of us, until the user asks for all again
g_retry_us: u64
g_retry_wait_us: u64
g_moved_us: u64 // when the view last changed
@(private = "file")
g_seen_view: View

// Takes the network, if there is one, on as many channels as it gets.
stream_open :: proc "contextless" () {
	if app.g_net == nil {
		return
	}
	g_fetches[0].net = {channel = app.g_net, peer = app.g_net_peer}
	g_fetch_count = 1
	for g_fetch_count < FETCHES_MOST {
		app.g_net = nil
		if ipc.request(.Net) != .None {
			break
		}
		for app.g_net == nil { // it is on its way
			app.messages_read()
			if app.g_net == nil {
				ipc.wake_wait()
			}
		}
		g_fetches[g_fetch_count].net = {channel = app.g_net, peer = app.g_net_peer}
		g_fetch_count += 1
	}
}

// Whether the network is known to be away. init tells a program that the window manager opened how it is.
is_offline :: proc "contextless" () -> bool {
	s := ipc.g_start
	is_told := ipc.name_text(&s.audio_status) != ""
	return g_streams && (g_failed || is_told && ipc.name_text(&s.net_status) == "")
}

stream_again :: proc "contextless" () {
	g_failed, g_refused, g_retry_us, g_retry_wait_us = false, 0, 0, 0
}

tile_is_fetched :: proc "contextless" (tile: Tile) -> bool {
	for &f in g_fetches[:g_fetch_count] {
		if f.busy && !f.leaving && f.tile == tile {
			return true
		}
	}
	return false
}

// Takes what came, forgets what went out of sight, and asks for what is missing. True if there is something new to show.
fetch_step :: proc "contextless" (v: View) -> (news: bool) {
	if !g_streams {
		return
	}
	now := ipc.now_us()
	if v != g_seen_view {
		g_seen_view, g_moved_us = v, now
	}
	for &f in g_fetches[:g_fetch_count] {
		if f.leaving {
			if intrinsics.atomic_load(&f.net.channel.turn) != .Requested {
				f.leaving, f.busy = false, false
			}
			continue
		}
		if f.busy && !in_sight(v, f.tile) {
			fetch_leave(&f)
			continue
		}
		for f.busy && !f.leaving && ipc.net_answered(&f.net) {
			f.since_us = now
			news |= answer_take(&f)
		}
		if f.busy && !f.leaving && now > f.since_us + ANSWER_US {
			fetch_leave(&f)
			fetch_failed()
			news = true
		}
	}
	if g_refused != 0 || now < g_retry_us || now < g_moved_us + SETTLE_US {
		return
	}
	for &f in g_fetches[:g_fetch_count] {
		if f.busy {
			continue
		}
		if g_failed && fetches_busy() { // one is enough to find out whether it works again
			break
		}
		tile := wanted_next(v) or_break
		fetch_begin(&f, tile, now)
		news = true // the dots
	}
	return
}

// When fetch_step should run again though nothing has come, or 0.
fetch_due :: proc "contextless" (v: View) -> (due: u64) {
	if !g_streams {
		return
	}
	for &f in g_fetches[:g_fetch_count] {
		if f.busy && !f.leaving && (due == 0 || f.since_us + ANSWER_US < due) {
			due = f.since_us + ANSWER_US + 1
		}
	}
	if _, wants := wanted_next(v); wants && g_refused == 0 {
		if next := max(g_retry_us, g_moved_us + SETTLE_US); next > ipc.now_us() && (due == 0 || next < due) {
			due = next
		}
	}
	return
}

@(private = "file")
fetches_busy :: proc "contextless" () -> bool {
	for &f in g_fetches[:g_fetch_count] {
		if f.busy {
			return true
		}
	}
	return false
}

@(private = "file")
in_sight :: proc "contextless" (v: View, tile: Tile) -> bool {
	tiles := tiles_in(v)
	for other in tiles_next(&tiles) {
		if other == tile {
			return true
		}
	}
	return false
}

// Of those in sight, the nearest to the middle: first what is not there at all, and then what is too old.
@(private = "file")
wanted_next :: proc "contextless" (v: View) -> (best: Tile, ok: bool) {
	nearest := max(int)
	tiles := tiles_in(v)
	for tile, r in tiles_next(&tiles) {
		i := cache_find(&g_cache, tile)
		if i < 0 || g_cache.slots[i].state != .Awaited && !g_cache.slots[i].is_old || tile_is_fetched(tile) {
			continue
		}
		away := [2]int{r.x + r.w / 2, r.y + r.h / 2} - v.size / 2
		distance := away.x * away.x + away.y * away.y
		if g_cache.slots[i].is_old {
			distance += 1 << 40
		}
		if distance < nearest {
			best, nearest, ok = tile, distance, true
		}
	}
	return
}

@(private = "file")
fetch_begin :: proc "contextless" (f: ^Fetch, tile: Tile, now: u64) {
	f.tile, f.busy, f.unchanged, f.count, f.since_us = tile, true, false, 0, now
	url: [96]u8
	count := copy(url[:], STREAM_URL)
	count += len(tile_path(url[count:], tile))
	fields: [256]u8
	used := copy(fields[:], "User-Agent: " + STREAM_AGENT + "\r\nAccept: image/png\r\n")
	// https://www.rfc-editor.org/rfc/rfc9110.html#section-13.1.2: only if there still is the picture that it is about
	i, slot := store_find(tile), cache_find(&g_cache, tile)
	if i >= 0 && slot >= 0 && g_cache.slots[slot].is_old && g_records[i].tag.count > 0 {
		used += copy(fields[used:], "If-None-Match: ")
		used += copy(fields[used:], tag_text(&g_records[i].tag))
		used += copy(fields[used:], "\r\n")
	}
	ipc.http_ask(&f.net, .Get, string(url[:count]), string(fields[:used]))
}

@(private = "file")
fetch_leave :: proc "contextless" (f: ^Fetch) {
	ipc.net_ask(&f.net, .Cancel)
	f.leaving = true
}

@(private = "file")
fetch_failed :: proc "contextless" () {
	g_failed = true
	g_retry_wait_us = clamp(g_retry_wait_us * 2, RETRY_FIRST_US, RETRY_MOST_US)
	g_retry_us = ipc.now_us() + g_retry_wait_us
}

@(private = "file")
answer_take :: proc "contextless" (f: ^Fetch) -> (news: bool) {
	data := ipc.net_data(&f.net)
	#partial switch f.net.channel.response {
	case .Head:
		if !head_take(f, string(data), f.net.channel.status) {
			fetch_leave(f)
			return true
		}
	case .Body:
		if f.count + len(data) > len(f.bytes) {
			slot_set(f.tile, .Unreadable)
			fetch_leave(f)
			return true
		}
		f.count += copy(f.bytes[f.count:], data)
	case .End:
		f.busy = false
		g_failed, g_retry_wait_us = false, 0
		tile_arrived(f)
		return true
	case .Failed:
		f.busy = false
		fetch_failed()
		return true
	}
	ipc.net_ask(&f.net, .More)
	return
}

// False if there is no picture to come.
@(private = "file")
head_take :: proc "contextless" (f: ^Fetch, head: string, status: u32) -> bool {
	switch status { // https://www.rfc-editor.org/rfc/rfc9110.html#section-15
	case 200:
	case 304: f.unchanged = true
	case 404, 410:
		slot_set(f.tile, .Missing)
		return false
	case 400 ..< 500:
		g_refused = status
		return false
	case:
		fetch_failed()
		return false
	}
	f.fresh_until = ipc.now_unix() + fresh_seconds(head)
	at := 0
	f.tag = {}
	if tag, there := ipc.http_field(head, "ETag", &at); there && len(tag) <= len(f.tag.bytes) {
		f.tag.count = u8(copy(f.tag.bytes[:], tag))
	}
	return true
}

// How long the server says that it stays right. https://www.rfc-editor.org/rfc/rfc9111.html#section-4.2
fresh_seconds :: proc "contextless" (head: string) -> i64 {
	NAME :: "max-age="
	at := 0
	how, _ := ipc.http_field(head, "Cache-Control", &at)
	begins := strings.find_fold(how, NAME)
	if begins < 0 {
		return FRESH_USUAL
	}
	seconds, digits := strconv.read_u64(how[begins + len(NAME):])
	if digits == 0 {
		return FRESH_USUAL
	}
	at = 0
	old, _ := ipc.http_field(head, "Age", &at)
	age, _ := strconv.read_u64(old)
	return clamp(i64(min(seconds, 1 << 40)) - i64(min(age, 1 << 40)), 0, FRESH_MOST)
}

@(private = "file")
tile_arrived :: proc "contextless" (f: ^Fetch) {
	slot := cache_find(&g_cache, f.tile)
	if f.unchanged {
		if slot >= 0 {
			g_cache.slots[slot].is_old = false
		}
		store_renew(folder(), f.tile, f.fresh_until)
		return
	}
	if slot < 0 {
		return
	}
	was_there := g_cache.slots[slot].is_old
	count := copy(g_file[:], f.bytes[:f.count]) // the decoder overwrites what it reads, and the file gets the bytes as they came
	state := tile_decode(g_file[:count], tile_pixels(slot))
	g_cache.slots[slot].state, g_cache.slots[slot].is_old = state, false
	if state == .Ready {
		store_put(folder(), f.tile, f.bytes[:f.count], f.fresh_until, f.tag)
	} else if was_there { // the old one is still in the folder, but its pixels are gone
		g_cache.slots[slot] = {}
	}
}

@(private = "file")
slot_set :: proc "contextless" (tile: Tile, state: State) {
	if i := cache_find(&g_cache, tile); i >= 0 {
		if g_cache.slots[i].is_old {
			g_cache.slots[i].is_old = false // what is on show is better than nothing
		} else {
			g_cache.slots[i].state = state
		}
	}
}
