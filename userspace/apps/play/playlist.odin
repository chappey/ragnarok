package play

import "lib:ipc"
import "lib:math"
import "lib:strings"
import "lib:system/registry"
import "lib:ui/app"

/*
Playlists, and what follows what.

M3U as in RFC 8216 (August 2017), HTTP Live Streaming, as far as it is older than that: lines that are blank, begin
with # or name a file (4.1), and the tags EXTM3U (4.3.1.1) and EXTINF (4.3.2.1), from which only the title is taken.
A name is a path from the folder that the playlist is in, and not a URI: nothing in it is decoded. All other tags are
comments here. Names that lead out of that folder, absolute ones and those of other machines are left out.
https://www.rfc-editor.org/rfc/rfc8216.html#section-4.1
*/

PLAYLIST_BYTES :: 256 * 1024 // our choice

Repeat :: enum {
	Off,
	All,
	One,
}

g_repeat: Repeat
g_shuffled: bool
g_order: [TRACKS_MOST]u16 // the tracks as they follow each other
g_random: math.Random
g_empties: int // how many tracks, one after another, ended without a sound

#assert(TRACKS_MOST <= 1 << 16)

// The name of the playlist behind the folder that it is in, or "".
playlist_name :: proc "contextless" () -> string {
	at := 0
	for word in ipc.arg_next(&at) {
		if registry.is_playlist(word) && !strings.contains_byte(word, '/') {
			return word
		}
	}
	return ""
}

playlist_read :: proc "contextless" (name: string) {
	@(static) text: [PLAYLIST_BYTES]u8
	f := &app.g_folders[0].files
	if error := ipc.fs_call(f, .Open, name); error != .None {
		g_message = ipc.fs_error_text(error)
		return
	}
	if f.channel.is_directory || f.channel.size > PLAYLIST_BYTES {
		g_message = "Not a playlist, or larger than 256 KiB"
		return
	}
	count, error := ipc.fs_load(f, text[:f.channel.size])
	if error != .None {
		g_message = ipc.fs_error_text(error)
		return
	}
	rest := string(text[:count])
	if strings.starts_fold(rest, "\uFEFF") { // which there must not be, but is
		rest = rest[len("\uFEFF"):]
	}
	left_out := 0
	title := ""
	for rest != "" {
		end := 0
		for end < len(rest) && rest[end] != '\n' {
			end += 1
		}
		line := rest[:end]
		rest = rest[min(end + 1, len(rest)):]
		line = trimmed(line)
		if line == "" {
			continue
		}
		if line[0] == '#' {
			// #EXTINF:<duration>,[<title>]. RFC 8216, 4.3.2.1
			TAG :: "#EXTINF:"
			if len(line) > len(TAG) && line[:len(TAG)] == TAG {
				title = ""
				for i in len(TAG) ..< len(line) {
					if line[i] == ',' {
						title = trimmed(line[i + 1:])
						break
					}
				}
			}
			continue
		}
		if !entry_name(line, title) {
			left_out += 1
		}
		title = ""
	}
	g_list.count = g_track_count
	if left_out > 0 {
		g_message = "Some of the playlist is left out, as it is not in its folder"
	}
}

@(private = "file")
trimmed :: proc "contextless" (text: string) -> string {
	text := text
	for len(text) > 0 && text[len(text) - 1] <= ' ' {
		text = text[:len(text) - 1]
	}
	for len(text) > 0 && text[0] <= ' ' {
		text = text[1:]
	}
	return text
}

// Adds what a line names. False if it cannot be in the folder.
@(private = "file")
entry_name :: proc "contextless" (line, title: string) -> bool {
	if g_track_count == TRACKS_MOST || len(line) > ipc.PATH_BYTES_MOST || g_names_count + len(line) + len(title) > len(g_names) {
		return false
	}
	path := g_names[g_names_count:][:len(line)]
	copy(path, line)
	for &c in path { // as Windows writes it
		c = '/' if c == '\\' else c
	}
	if len(path) > 2 && path[0] == '.' && path[1] == '/' {
		path = path[2:]
	}
	if !ipc.path_is_below(string(path)) || strings.contains_byte(string(path), ':') {
		return false
	}
	at := g_names_count + len(line) - len(path)
	g_names_count += len(line)
	t := Track{place = {at = u32(at), count = u32(len(path))}, title = {at = u32(g_names_count), count = u32(len(title))}}
	g_names_count += copy(g_names[g_names_count:], title)
	g_tracks[g_track_count] = t
	g_track_count += 1
	return true
}

// -- What follows --

order_make :: proc "contextless" () {
	order := g_order[:g_track_count]
	for &track, i in order {
		track = u16(i)
	}
	if !g_shuffled || g_track_count < 2 {
		return
	}
	if g_random.state == 0 {
		g_random.state = ipc.now_us() ~ u64(ipc.now_unix()) << 20
	}
	order[0], order[g_now] = order[g_now], order[0] // what plays now stays, and all others follow
	for i := len(order) - 1; i > 1; i -= 1 { // Fisher and Yates
		j := math.random_int(&g_random, 1, i + 1)
		order[i], order[j] = order[j], order[i]
	}
}

// The track behind another one, or in front of it.
order_step :: proc "contextless" (from, way: int) -> (next: int, ok: bool) {
	at := 0
	for track, i in g_order[:g_track_count] {
		if int(track) == from {
			at = i
		}
	}
	at += way
	if at < 0 || at >= g_track_count {
		if g_repeat != .All || g_track_count == 0 {
			return
		}
		at = 0 if way > 0 else g_track_count - 1
	}
	return int(g_order[at]), true
}

shuffle_toggle :: proc "contextless" () {
	g_shuffled = !g_shuffled
	order_make()
}

repeat_step :: proc "contextless" () {
	g_repeat = Repeat((int(g_repeat) + 1) % len(Repeat))
}
