#+vet !unused-procedures
/*
What the user can choose for the whole desktop, as it is in 1:/settings.ini. Only the window manager reads that
file. It hands what a program needs to its window, where `follow` takes it from. Services 39
*/
package lib_settings // the program settings is there too, and no two packages can have one name

import "lib:fmt"
import "lib:ini"
import "lib:ipc"
import "lib:keys"
import "lib:theme"

Settings :: struct {
	theme:           theme.Name,
	wallpaper:       [ipc.NAME_BYTES_MOST + 32]u8, // such as "0:/WALLPAPERS/AURORA.PNG"; empty: the one of the system
	wallpaper_count: int,
	font_percent:    int, // of the size that suits the screen
	bar_bottom:      bool, // or else it is at the top
	small_float:     bool, // windows that need little room are above the tiles
	repeat_first_ms: int,
	repeat_next_ms:  int,
	mouse_percent:   int, // how far the pointer goes
	utc_offset_min:  int,
	hour_24:         bool,
	seconds:         bool, // in the clock of the bar
	capture:         Capture,
	bookmarks_bar:   bool, // of `browse`, which alone changes it
	guide:           Guide,
	lock:            Lock,
	opens:           Opens,
}

OPENS_MOST :: 32 // our choice, as are the next two
OPEN_ENDING_BYTES :: 12
OPEN_APP_BYTES    :: 16

// Which apps the user has chosen for files with an ending, in place of the usual ones. See lib:opener
Opens :: struct {
	items: [OPENS_MOST]Open,
	count: int,
}

Open :: struct {
	ending: [OPEN_ENDING_BYTES]u8, // without its point, in small letters. The rest are zeroes
	app:    [OPEN_APP_BYTES]u8, // the same way
}

open_text :: proc "contextless" (bytes: []u8) -> string {
	count := 0
	for count < len(bytes) && bytes[count] != 0 {
		count += 1
	}
	return string(bytes[:count])
}

// Only letters and digits, so that nothing in the file can be taken for something else.
@(private)
open_name :: proc "contextless" (into: []u8, text: string) -> bool {
	if text == "" || len(text) > len(into) {
		return false
	}
	for i in 0 ..< len(text) {
		c := text[i]
		c += 'a' - 'A' if c >= 'A' && c <= 'Z' else 0
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9') {
			return false
		}
		into[i] = c
	}
	return true
}

// The app for that ending from now on. "": the usual one. False if it cannot be kept.
open_set :: proc "contextless" (o: ^Opens, ending, app: string) -> bool {
	one: Open
	if !open_name(one.ending[:], ending) || app != "" && !open_name(one.app[:], app) {
		return false
	}
	for &item, i in o.items[:o.count] {
		if item.ending != one.ending {
			continue
		}
		if app != "" {
			item = one
			return true
		}
		copy(o.items[i:], o.items[i + 1:o.count])
		o.count -= 1
		o.items[o.count] = {}
		return true
	}
	if app == "" {
		return true
	}
	if o.count == len(o.items) {
		return false
	}
	o.items[o.count] = one
	o.count += 1
	return true
}

// What opens the lock of the screen. Only a person changes it, in the file itself.
Lock :: struct {
	passphrase: [128]u8, // plain, as the disk is. One that is longer counts up to here
	count:      int, // 0: any key opens it
}

// Only the program `guide` changes it.
Guide :: struct {
	visible:   bool,
	tour_done: bool,
}

// How `record` records. Only that program changes it.
Capture :: struct {
	fps:       int, // at most
	rows_most: int,
	quality:   int, // of each JPEG
	replay_s:  int, // what is kept in memory
	pointer:   bool,
	gain_db:   int, // of the sound in the file
	countdown: bool, // three seconds before a recording
}

DEFAULT :: Settings { // our choice, all of them
	font_percent    = 100,
	small_float     = true,
	repeat_first_ms = 400,
	repeat_next_ms  = 33,
	mouse_percent   = 100,
	capture         = {fps = 20, rows_most = 1080, quality = 75, replay_s = 30, pointer = true},
	bookmarks_bar   = true,
	guide           = {visible = true},
}

// The least and the most of each number. Our choice, but for the zones from -12:00 to +14:00.
FONT_PERCENT  :: [2]int{100, 200}
REPEAT_FIRST  :: [2]int{100, 2000}
REPEAT_NEXT   :: [2]int{10, 500}
MOUSE_PERCENT :: [2]int{10, 500}
UTC_OFFSET    :: [2]int{-12 * 60, 14 * 60}
FPS           :: [2]int{1, 60}
ROWS_MOST     :: [2]int{120, 1080}
QUALITY       :: [2]int{20, 95}
REPLAY_S      :: [2]int{5, 60}
GAIN_DB       :: [2]int{-20, 20}

@(private)
g_themes := [theme.Name]string{.Dark = "dark", .Light = "light", .Contrast = "contrast"}

// Whatever is missing, out of its range or not understood stays as it is without a file.
read :: proc "contextless" (text: string) -> Settings {
	s := DEFAULT
	r := ini.reader(text)
	for {
		section, key, value := ini.next(&r) or_break
		switch section {
		case "appearance":
			switch key {
			case "theme":
				for name, i in g_themes {
					if name == value {
						s.theme = i
					}
				}
			case "wallpaper": wallpaper_set(&s, value)
			case "bar_position":
				if value == "top" || value == "bottom" {
					s.bar_bottom = value == "bottom"
				}
			case "font_scale":
				if percent, ok := scale_parse(value); ok {
					number_set(&s.font_percent, percent, FONT_PERCENT)
				}
			}
		case "windows":
			switch key {
			case "small_float": s.small_float = ini.parse_bool(value) or_else s.small_float
			}
		case "input":
			switch key {
			case "repeat_delay_ms":   number_read(&s.repeat_first_ms, value, REPEAT_FIRST)
			case "repeat_rate_ms":    number_read(&s.repeat_next_ms, value, REPEAT_NEXT)
			case "mouse_sensitivity": number_read(&s.mouse_percent, value, MOUSE_PERCENT)
			}
		case "clock":
			switch key {
			case "utc_offset_min": number_read(&s.utc_offset_min, value, UTC_OFFSET)
			case "hour_24":        s.hour_24 = ini.parse_bool(value) or_else s.hour_24
			case "clock_seconds":  s.seconds = ini.parse_bool(value) or_else s.seconds
			}
		case "capture":
			switch key {
			case "fps":            number_read(&s.capture.fps, value, FPS)
			case "max_height":     number_read(&s.capture.rows_most, value, ROWS_MOST)
			case "jpeg_quality":   number_read(&s.capture.quality, value, QUALITY)
			case "replay_seconds": number_read(&s.capture.replay_s, value, REPLAY_S)
			case "pointer":        s.capture.pointer = ini.parse_bool(value) or_else s.capture.pointer
			case "gain_db":        number_read(&s.capture.gain_db, value, GAIN_DB)
			case "countdown":      s.capture.countdown = ini.parse_bool(value) or_else s.capture.countdown
			}
		case "browse":
			switch key {
			case "bookmarks_bar": s.bookmarks_bar = ini.parse_bool(value) or_else s.bookmarks_bar
			}
		case "guide":
			switch key {
			case "visible":   s.guide.visible = ini.parse_bool(value) or_else s.guide.visible
			case "tour_done": s.guide.tour_done = ini.parse_bool(value) or_else s.guide.tour_done
			}
		case "open": open_set(&s.opens, key, value)
		case "lock":
			switch key {
			case "passphrase":
				s.lock = {}
				s.lock.count = copy(s.lock.passphrase[:], value)
				for s.lock.count < len(value) && s.lock.count > 0 && (s.lock.passphrase[s.lock.count - 1] == ' ' || s.lock.passphrase[s.lock.count - 1] >= 0x80) {
					s.lock.count -= 1 // or `write` would refuse what the cut has left
				}
			}
		}
	}
	return s
}

// The whole file, with all that can be in it.
write :: proc "contextless" (s: ^Settings, into: []u8) -> (count: int, error: ini.Error) {
	w := ini.Writer{into = into}
	buffer: [24]u8
	ini.put_comment(&w, "Written by the system, which keeps no other lines. Services 39") or_return
	ini.put(&w, "appearance", "theme", g_themes[s.theme]) or_return
	ini.put(&w, "appearance", "wallpaper", wallpaper_text(s)) or_return
	ini.put(&w, "appearance", "font_scale", scale_text(buffer[:], s.font_percent)) or_return
	ini.put(&w, "appearance", "bar_position", "bottom" if s.bar_bottom else "top") or_return
	ini.put(&w, "windows", "small_float", "true" if s.small_float else "false") or_return
	ini.put(&w, "input", "repeat_delay_ms", fmt.bprintf(buffer[:], "%i", s.repeat_first_ms)) or_return
	ini.put(&w, "input", "repeat_rate_ms", fmt.bprintf(buffer[:], "%i", s.repeat_next_ms)) or_return
	ini.put(&w, "input", "mouse_sensitivity", fmt.bprintf(buffer[:], "%i", s.mouse_percent)) or_return
	ini.put(&w, "clock", "utc_offset_min", fmt.bprintf(buffer[:], "%i", s.utc_offset_min)) or_return
	ini.put(&w, "clock", "hour_24", "true" if s.hour_24 else "false") or_return
	ini.put(&w, "clock", "clock_seconds", "true" if s.seconds else "false") or_return
	ini.put(&w, "capture", "fps", fmt.bprintf(buffer[:], "%i", s.capture.fps)) or_return
	ini.put(&w, "capture", "max_height", fmt.bprintf(buffer[:], "%i", s.capture.rows_most)) or_return
	ini.put(&w, "capture", "jpeg_quality", fmt.bprintf(buffer[:], "%i", s.capture.quality)) or_return
	ini.put(&w, "capture", "replay_seconds", fmt.bprintf(buffer[:], "%i", s.capture.replay_s)) or_return
	ini.put(&w, "capture", "pointer", "true" if s.capture.pointer else "false") or_return
	sign := "-" if s.capture.gain_db < 0 else ""
	ini.put(&w, "capture", "gain_db", fmt.bprintf(buffer[:], "%s%i", sign, abs(s.capture.gain_db))) or_return
	ini.put(&w, "capture", "countdown", "true" if s.capture.countdown else "false") or_return
	ini.put(&w, "browse", "bookmarks_bar", "true" if s.bookmarks_bar else "false") or_return
	ini.put(&w, "guide", "visible", "true" if s.guide.visible else "false") or_return
	ini.put(&w, "guide", "tour_done", "true" if s.guide.tour_done else "false") or_return
	for &o in s.opens.items[:s.opens.count] {
		ini.put(&w, "open", open_text(o.ending[:]), open_text(o.app[:])) or_return
	}
	ini.put(&w, "lock", "passphrase", string(s.lock.passphrase[:s.lock.count])) or_return
	return w.count, .None
}

// What the file has, or as without one if it is not there.
load :: proc "contextless" (file: ^ipc.Files, path := "") -> (s: Settings, error: ipc.Fs_Error) {
	@(static) text: [ini.BYTES_MOST]u8
	count := 0
	if error = ipc.fs_call(file, .Open, path); error == .None {
		count, error = ipc.fs_load(file, text[:])
	}
	return read(string(text[:count])), .None if error == .Not_Found else error
}

/*
Puts a new file in place of the old one, all of it or nothing. Several programs write it, each only its `part`: what the
others have written meanwhile is read again, and nobody can write it between that and the end.
*/
save :: proc "contextless" (file: ^ipc.Files, s: ^Settings, part: enum {Desktop, Capture, Browse, Guide, Opens}, path := "") -> ipc.Fs_Error {
	ipc.fs_call(file, .Create, path) or_return
	there, error := load(file, path)
	if error == .None {
		switch part {
		case .Desktop: s.capture, s.bookmarks_bar, s.guide, s.lock, s.opens = there.capture, there.bookmarks_bar, there.guide, there.lock, there.opens
		case .Capture:
			there.capture = s.capture
			s^ = there
		case .Browse:
			there.bookmarks_bar = s.bookmarks_bar
			s^ = there
		case .Guide:
			there.guide = s.guide
			s^ = there
		case .Opens:
			there.opens = s.opens
			s^ = there
		}
		count, wrong := write(s, file.channel.data.bytes[:])
		file.channel.count = u32(count)
		error = ipc.fs_call(file, .Write) if wrong == .None else .Refused
	}
	end := ipc.fs_call(file, .Keep if error == .None else .Forget)
	return end if error == .None else error
}

// One that is too long is not taken.
wallpaper_set :: proc "contextless" (s: ^Settings, path: string) {
	if len(path) <= len(s.wallpaper) {
		s.wallpaper = {}
		s.wallpaper_count = copy(s.wallpaper[:], path)
	}
}

wallpaper_text :: proc "contextless" (s: ^Settings) -> string {
	return string(s.wallpaper[:s.wallpaper_count])
}

@(private)
number_read :: proc "contextless" (to: ^int, text: string, range: [2]int) {
	if value, ok := ini.parse_i64(text); ok {
		number_set(to, int(value), range)
	}
}

@(private)
number_set :: proc "contextless" (to: ^int, value: int, range: [2]int) {
	if value >= range[0] && value <= range[1] {
		to^ = value
	}
}

// "1", "1.5" or "1.25" in percent
@(private)
scale_parse :: proc "contextless" (text: string) -> (percent: int, ok: bool) {
	whole, digits := fmt.read_u64(text)
	rest := text[digits:]
	if digits == 0 || digits > 3 || (rest != "" && (rest[0] != '.' || len(rest) < 2 || len(rest) > 3)) {
		return
	}
	part := u64(0)
	if rest != "" {
		part = fmt.parse_u64(rest[1:]) or_return
		part *= 10 if len(rest) == 2 else 1
	}
	return int(whole * 100 + part), true
}

@(private)
scale_text :: proc "contextless" (buffer: []u8, percent: int) -> string {
	if percent % 100 == 0 {
		return fmt.bprintf(buffer, "%i", percent / 100)
	}
	tenths, rest := percent % 100 / 10, percent % 10
	return fmt.bprintf(buffer, "%i.%i", percent / 100, tenths) if rest == 0 else fmt.bprintf(buffer, "%i.%i%i", percent / 100, tenths, rest)
}

// What a program needs to know of them.
preferences :: proc "contextless" (s: ^Settings) -> ipc.Preferences {
	return {
		theme           = u32(s.theme),
		repeat_first_ms = u32(s.repeat_first_ms),
		repeat_next_ms  = u32(s.repeat_next_ms),
		utc_offset_min  = i32(s.utc_offset_min),
		hour_24         = b32(s.hour_24),
	}
}

// Takes over what the window manager told this window, which can change at any time. True if all has to be drawn
// again. lib:app does this for its programs.
follow :: proc "contextless" (typing: ^keys.State) -> bool {
	p := ipc.window_preferences()
	typing.repeat_first_us = u64(clamp(p.repeat_first_ms, 0, 10_000)) * 1000
	typing.repeat_next_us = u64(clamp(p.repeat_next_ms, 0, 10_000)) * 1000
	name := theme.Name(p.theme) if p.theme <= u32(max(theme.Name)) else .Dark
	if name == theme.g_name && theme.FG != theme.BG { // both 0: none was set
		return false
	}
	theme.set(name)
	ipc.window_repaint()
	return true
}
