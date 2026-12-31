package wm

import "base:intrinsics"
import "lib:encoding/ini"
import "lib:ipc"
import "lib:system/settings"
import "lib:ui/theme"

// What the user has chosen, from the one file that we can read. We never wait for its volume: a request goes out,
// and its response is looked at when we wake for it. [doc:services/39-settings-file#39], [doc:security#3] (3.8)

SETTINGS_AGAIN_US :: u64(250_000) // our choice: no program can have us read more often

g_settings := settings.DEFAULT
g_settings_file: ipc.Files
g_settings_step: enum {
	Idle,
	Open,
	Read,
}
g_settings_wish: bool // to read it, again
g_settings_there: bool // they are those of the user
g_settings_next_us: u64 // not before this
g_settings_size: int

settings_open :: proc "contextless" (m: ^ipc.Message) {
	if g_settings_file.channel != nil {
		ipc.connection_drop(m)
		return
	}
	g_settings_file = ipc.files_open(m)
	g_settings_step, g_settings_wish = .Idle, true
}

// The volume is gone. What was read stays.
settings_left :: proc "contextless" (id: u32) {
	if g_settings_file.channel != nil && g_settings_file.id == id {
		ipc.files_close(&g_settings_file)
		g_settings_step = .Idle
	}
}

settings_look :: proc "contextless" (now: u64) {
	f := &g_settings_file
	if f.channel == nil || (g_settings_step != .Idle && ipc.fs_busy(f)) {
		return
	}
	switch g_settings_step {
	case .Idle:
		if g_settings_wish && now >= g_settings_next_us {
			g_settings_wish, g_settings_next_us = false, now + SETTINGS_AGAIN_US
			if ipc.fs_begin(f, .Open) == .None {
				g_settings_step = .Open
			}
		}
	case .Open:
		g_settings_step = .Idle
		size := intrinsics.volatile_load(&f.channel.size)
		#partial switch ipc.fs_end(f) {
		case .Not_Found:
			// Programs that replace a file by removing it first leave a moment without it. That must not open the lock.
			if !lock_needs_key() {
				settings_apply(settings.DEFAULT)
			}
		case .None:
			if f.channel.is_directory || size > ini.BYTES_MOST {
				return
			}
			g_settings_size = int(size)
			f.channel.offset, f.channel.count = 0, ipc.FILE_BYTES
			if ipc.fs_begin(f, .Read) == .None {
				g_settings_step = .Read
			}
		}
	case .Read:
		g_settings_step = .Idle
		count := int(min(intrinsics.volatile_load(&f.channel.count), ipc.FILE_BYTES))
		if ipc.fs_end(f) == .None && count == g_settings_size {
			@(static) text: [ini.BYTES_MOST]u8 // our copy, as the service can still write there
			copy(text[:], f.channel.data.bytes[:count])
			settings_apply(settings.read(string(text[:count])))
		}
	}
}
#assert(ini.BYTES_MOST <= ipc.FILE_BYTES)

// From here on it is the offset of now, also if it comes from a city. Before new settings are compared with the old ones.
zone_fit :: proc "contextless" (s: ^settings.Settings) -> (new: bool) {
	offset := settings.offset_at(s, ipc.now_unix())
	new = offset != s.utc_offset_min
	s.utc_offset_min = offset
	return
}

// Summer time begins or ends.
zone_look :: proc "contextless" () {
	if zone_fit(&g_settings) {
		arrange() // which tells the windows
	}
}

settings_apply :: proc "contextless" (new: settings.Settings) {
	new := new
	zone_fit(&new)
	old, first := g_settings, !g_settings_there
	g_agenda.fails = 0
	g_settings, g_settings_there = new, true
	lock_tell()
	if new == old {
		if first { // the lock waits for them
			lock_fit()
		}
		return
	}
	theme.set(new.theme)
	g_typing.repeat_first_us, g_typing.repeat_next_us = u64(new.repeat_first_ms) * 1000, u64(new.repeat_next_ms) * 1000
	g_known = {} // so that all is worked out and drawn again
	lock_fit()
	if new.wallpaper != old.wallpaper {
		request_add({op = .Backdrop})
	}
}

// Percent of a way of the mouse. What is lost is kept for the next step, so that slow ones count.
mouse_scale :: proc "contextless" (x, y: i16) -> (i16, i16) {
	@(static) rest: [2]int
	way := [2]int{int(x), int(y)} * g_settings.mouse_percent + rest
	whole := way / 100
	rest = way - whole * 100
	return i16(clamp(whole.x, int(min(i16)), int(max(i16)))), i16(clamp(whole.y, int(min(i16)), int(max(i16))))
}
