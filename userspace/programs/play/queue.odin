package play

import "lib:app"
import "lib:proto"
import "lib:ui"

// All files that can be played, in the order of their paths. The folders were given only to read.

TRACKS_MOST  :: 2048 // our choice, as the others
FOLDERS_MOST :: 512
ENTRIES_MOST :: 1 << 16 // that are looked at, in all folders together
NAMES_BYTES  :: 512 * 1024

Place :: struct {
	at, count: u32, // its path, in g_names
	given:     u32, // below which of those that the program was given
}

Track :: struct {
	using place: Place, // without a path: the file itself was given
	damaged:     bool, // it was tried in vain
}

g_tracks: [TRACKS_MOST]Track
g_track_count: int
g_folders: [FOLDERS_MOST]Place
g_folder_count: int
g_names: [NAMES_BYTES]u8
g_names_count: int
g_list: ui.List

path_of :: proc "contextless" (p: ^Place) -> string {
	return string(g_names[p.at:][:p.count])
}

queue_read :: proc "contextless" () {
	for given in 0 ..< app.g_folder_count {
		f := &app.g_folders[given].files
		if error := proto.fs_call(f, .Open); error != .None {
			g_message = proto.fs_error_text(error)
		} else if f.channel.is_directory {
			g_folders[g_folder_count] = {given = u32(given)}
			g_folder_count += 1
		} else {
			g_tracks[g_track_count] = {given = u32(given)}
			g_track_count += 1
		}
	}
	#assert(app.FOLDERS_MOST <= FOLDERS_MOST && app.FOLDERS_MOST <= TRACKS_MOST)

	// One folder can be read at a time, so those in it wait for their turn.
	left := ENTRIES_MOST
	for at := 0; at < g_folder_count; at += 1 {
		folder := g_folders[at]
		f := &app.g_folders[folder.given].files
		if error := proto.fs_call(f, .Open, path_of(&folder)); error != .None {
			g_message = proto.fs_error_text(error)
			continue
		}
		for ; left > 0 && proto.fs_call(f, .Next) == .None; left -= 1 {
			entry_add(&folder, f.channel)
		}
	}
	if left == 0 || g_folder_count == FOLDERS_MOST || g_track_count == TRACKS_MOST {
		g_message = "There are too many files for one list"
	}

	for gap := g_track_count / 2; gap > 0; gap /= 2 { // Shell's sort
		for i in gap ..< g_track_count {
			moved := g_tracks[i]
			j := i
			for ; j >= gap && track_before(&moved, &g_tracks[j - gap]); j -= gap {
				g_tracks[j] = g_tracks[j - gap]
			}
			g_tracks[j] = moved
		}
	}
	g_list.count = g_track_count
}

entry_add :: proc "contextless" (folder: ^Place, c: ^proto.Fs_Channel) {
	name := string(c.name[:min(c.name_count, proto.NAME_BYTES_MOST)])
	is_folder := bool(c.is_directory)
	if !is_folder && !ends(name, ".flac") && !ends(name, ".wav") {
		return
	}
	count := int(folder.count) + 1 + len(name)
	if count > proto.PATH_BYTES_MOST || g_names_count + count > len(g_names) {
		return
	}
	place := Place{at = u32(g_names_count), given = folder.given}
	if folder.count > 0 {
		g_names_count += copy(g_names[g_names_count:], path_of(folder))
		g_names[g_names_count] = '/'
		g_names_count += 1
	}
	g_names_count += copy(g_names[g_names_count:], name)
	place.count = u32(g_names_count) - place.at
	if is_folder && g_folder_count < FOLDERS_MOST {
		g_folders[g_folder_count] = place
		g_folder_count += 1
	} else if !is_folder && g_track_count < TRACKS_MOST {
		g_tracks[g_track_count] = {place = place}
		g_track_count += 1
	}
}

lower :: proc "contextless" (b: u8) -> u8 {
	return b + 32 if b >= 'A' && b <= 'Z' else b
}

ends :: proc "contextless" (name, with: string) -> bool {
	if len(name) < len(with) {
		return false
	}
	for i in 0 ..< len(with) {
		if lower(name[len(name) - len(with) + i]) != with[i] {
			return false
		}
	}
	return true
}

// By path, so that a folder stays together, without regard to case, and with 2 in front of 10.
track_before :: proc "contextless" (a, b: ^Track) -> bool {
	number :: proc "contextless" (text: string, at: ^int) -> (value: u64) {
		for at^ < len(text) && text[at^] >= '0' && text[at^] <= '9' {
			value = value * 10 + u64(text[at^] - '0') // which wraps if it is too long, and still sorts
			at^ += 1
		}
		return
	}
	if a.given != b.given {
		return a.given < b.given
	}
	x, y := path_of(a), path_of(b)
	i, j := 0, 0
	for i < len(x) && j < len(y) {
		if x[i] >= '0' && x[i] <= '9' && y[j] >= '0' && y[j] <= '9' {
			if v, w := number(x, &i), number(y, &j); v != w {
				return v < w
			}
			continue
		}
		p, q := lower(x[i]), lower(y[j])
		if p != q {
			return p == '/' || (q != '/' && p < q)
		}
		i += 1
		j += 1
	}
	return len(x) - i < len(y) - j
}

// The name of the file, without the folders.
track_name :: proc "contextless" (t: ^Track) -> string {
	path := path_of(t)
	if path == "" {
		folder := &app.g_folders[t.given]
		path = string(folder.root[:folder.root_count])
	}
	at := len(path)
	for at > 0 && path[at - 1] != '/' {
		at -= 1
	}
	return path[at:]
}

// What the file says it is, or else its name.
track_title :: proc "contextless" () -> string {
	if t := &g_source.decoder.title; g_ready && g_source.kind == .Flac && t.count > 0 {
		return string(t.bytes[:t.count])
	}
	return track_name(&g_tracks[g_now]) if g_track_count > 0 else "play"
}
