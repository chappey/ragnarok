package record

import "lib:ipc"
import "lib:strings"
import "lib:system/launch"
import "lib:system/registry"
import "lib:ui"
import "lib:ui/app"

CLIPS_MOST   :: 256 // our choice. Of more, the newest
ENTRIES_MOST :: 4096 // our choice: looked at in the folder, as a damaged one may have no end

Clip :: struct {
	name:     ipc.Record_Name,
	size:     u64,
	modified: i64,
}

g_clips: ui.List
g_clip: [CLIPS_MOST]Clip // the newest first

clips_read :: proc "contextless" () {
	f := g_videos[0]
	g_clips.count = 0
	room_read()
	if ipc.fs_call(f, .Open) != .None {
		return
	}
	for _ in 0 ..< ENTRIES_MOST {
		if ipc.fs_call(f, .Next) != .None {
			break
		}
		c := f.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if c.is_directory || !strings.ends_fold(name, ".mkv") {
			continue
		}
		at := g_clips.count
		for at > 0 && g_clip[at - 1].modified < c.modified {
			at -= 1
		}
		if at == CLIPS_MOST {
			continue
		}
		g_clips.count = min(g_clips.count + 1, CLIPS_MOST)
		for i := g_clips.count - 1; i > at; i -= 1 {
			g_clip[i] = g_clip[i - 1]
		}
		clip := &g_clip[at]
		clip.size, clip.modified = c.size, c.modified
		clip.name.count = u32(copy(clip.name.bytes[:], name))
	}
	g_clips.picked = clamp(g_clips.picked, 0, max(g_clips.count - 1, 0))
}

// Plays it in a window of its own, which can also cut a part out of it.
clip_open :: proc "contextless" () {
	if g_clips.picked >= g_clips.count {
		return
	}
	ipc.run_begin(registry.app_find("play").grants if app.g_sound != nil else {})
	ipc.run_add("play")
	fits := ipc.run_give(g_videos[0], name_text(&g_clip[g_clips.picked].name), read_only = true)
	fits &&= ipc.run_give(g_videos[0], "", folder = true)
	ipc.run_end()
	if !fits {
		g_message = "The path is too long"
	} else if wrong := launch.refusal("play", ipc.request(.Run)); wrong != "" {
		g_message = wrong
	}
}