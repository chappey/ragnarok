package play

import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:ui"

// All files that can be played, in the order of their paths. The folders were given only to read.

TRACKS_MOST  :: 2048 // our choice, as the others
FOLDERS_MOST :: 512
ENTRIES_MOST :: 1 << 16 // that are looked at, in all folders together
NAMES_BYTES  :: 512 * 1024
ENDINGS      :: ".mp3 .flac .wav .mkv"

Path :: struct {
	at, count: u32, // its path, in g_names
	given:     u32, // below which of those that the program was given
}

Track :: struct {
	using place: Path, // without a path: the file itself was given
	title:       Path, // that a playlist gives it
	damaged:     bool, // it was tried in vain
}

g_tracks: [TRACKS_MOST]Track
g_track_count: int
g_folders: [FOLDERS_MOST]Path
g_folder_count: int
g_names: [NAMES_BYTES]u8
g_names_count: int
g_list: ui.List
g_replaced: bool // by what was dropped or chosen, so the arguments do not count any more

path_of :: proc "contextless" (p: ^Path) -> string {
	return string(g_names[p.at:][:p.count])
}

queue_read :: proc "contextless" () {
	defer order_make()
	if name := playlist_name(); name != "" && !g_replaced && app.g_folder_count > 0 {
		if last := &app.g_folders[app.g_folder_count - 1].files; last.writable && app.g_folder_count > 1 {
			g_clips = last
		}
		playlist_read(name)
		return
	}
	for given in 0 ..< app.g_folder_count {
		f := &app.g_folders[given].files
		if f.writable && given == app.g_folder_count - 1 { // all others are only to read
			g_clips = f
			continue
		}
		if error := ipc.fs_call(f, .Open); error != .None {
			g_message = ipc.fs_error_text(error)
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
		if error := ipc.fs_call(f, .Open, path_of(&folder)); error != .None {
			g_message = ipc.fs_error_text(error)
			continue
		}
		for ; left > 0 && ipc.fs_call(f, .Next) == .None; left -= 1 {
			if !entry_add(&folder, f.channel) {
				g_message = "Not all files found room, or their paths are too long"
			}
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

// False if there is no room for it.
entry_add :: proc "contextless" (folder: ^Path, c: ^ipc.Fs_Channel) -> bool {
	name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
	is_folder := bool(c.is_directory)
	if !is_folder && !fmt.ends_fold(name, ".mp3") && !fmt.ends_fold(name, ".flac") && !fmt.ends_fold(name, ".wav") && !fmt.ends_fold(name, ".mkv") {
		return true
	}
	count := int(folder.count) + 1 + len(name)
	if count > ipc.PATH_BYTES_MOST || g_names_count + count > len(g_names) {
		return false
	}
	place := Path{at = u32(g_names_count), given = folder.given}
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
	return true
}

// By path, so that a folder stays together, without regard to case, and with 2 in front of 10.
track_before :: proc "contextless" (a, b: ^Track) -> bool {
	if a.given != b.given {
		return a.given < b.given
	}
	return fmt.before_natural(path_of(a), path_of(b))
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

// What the file says it is, or the playlist, or else its name.
track_title :: proc "contextless" () -> string {
	if g_track_count > 0 && g_tracks[g_now].title.count > 0 {
		return path_of(&g_tracks[g_now].title)
	}
	if title, _, _ := track_tags(); title != "" {
		return title
	}
	return track_name(&g_tracks[g_now]) if g_track_count > 0 else "play"
}

// What the file says about itself, if it is open and says anything.
track_tags :: proc "contextless" () -> (title, artist, album: string) {
	if s := &g_source; g_ready {
		#partial switch s.format {
		case .Flac:
			d := &s.decoder
			return string(d.title.bytes[:d.title.count]), string(d.artist.bytes[:d.artist.count]), string(d.album.bytes[:d.album.count])
		case .Mp3:
			d := &s.mp3
			return string(d.title.bytes[:d.title.count]), string(d.artist.bytes[:d.artist.count]), string(d.album.bytes[:d.album.count])
		}
	}
	return
}
