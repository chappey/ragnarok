package wm

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

// Tells whoever drives the desktop from outside what windows there are, and wakes them. There is nobody unless
// the machine has a channel to its host ([doc:services/24-bridge#24] (24.6)). What the pictures cost is told to whoever
// has the telemetry, and wakes nobody: the telling should not change what is measured. [doc:services/05-wm#5] (5.14)

g_remotes: [3]Remote // one over the channel to the host, one over the network, and one for the mesh
g_counters: ^ipc.Desktop // nil: there was no memory for it
g_counted: ipc.Desktop_State // but for the windows, which are made anew
g_counters_new: bool

Remote :: struct {
	id:           u32,
	shared:       ^ipc.Remote, // nil: a free row
	region, peer: sys.Handle,
	told:         ipc.Desktop_State,
}

ROOM_KEEP :: ipc.EVENTS_MOST - HOLD_KEYS // for what else comes, and so that all the rest can be held

// Tells whoever types from outside how much the window with the keys can take, as they are much faster than a person.
room_tell :: proc "contextless" () {
	room := u64(ipc.EVENTS_MOST - ROOM_KEEP)
	switch w := key_window(); {
	case g_hold.step == .Spent:         room = ipc.ROOM_NEVER
	case holds():                       room = u64(HOLD_KEYS - g_hold.count)
	case g_menu != .None || g_lock.on:  // they are for us
	case w >= 0:
		e := &g_windows[w].shared.events
		used := intrinsics.atomic_load(&e.pushed) - intrinsics.atomic_load(&e.popped)
		room -= min(used, room)
	}
	for r in g_remotes {
		if r.shared != nil {
			intrinsics.atomic_store(&r.shared.room, r.shared.events.popped << ipc.ROOM_BITS | room)
		}
	}
}

desktop_tell :: proc "contextless" () {
	anybody := g_counters_new
	for r in g_remotes {
		anybody ||= r.shared != nil
	}
	if !anybody {
		return
	}
	#assert(ipc.DESKTOP_WINDOWS == WINDOWS && u32(ipc.Workspace.Scratchpad) == SCRATCH && u32(ipc.Workspace.Minimized) == MINIMIZED)
	@(static) now: ipc.Desktop_State
	now = {width = u32(g_screen.w), height = u32(g_screen.h)}
	for w, i in g_windows {
		if w.shared == nil {
			continue
		}
		r := g_rect[i]
		to := &now.windows[now.count]
		now.count += 1
		to^ = {
			id        = w.id,
			workspace = .Overlay if i == g_overlay else ipc.Workspace(g_where[i]),
			focused   = i == key_window(),
			x         = i32(r.x),
			y         = i32(r.y),
			width     = u32(r.w),
			height    = u32(r.h),
			title     = w.shared.title,
		}
		to.title_count = min(w.shared.title_count, len(to.title))
		for &c, at in to.title { // what is behind it is nobody's business
			c = 0 if at >= int(to.title_count) else c
		}
		ascii_keep(to.title[:to.title_count])
	}
	for &r in g_remotes {
		if r.shared != nil && now != r.told {
			r.told = now
			ipc.desktop_write(&r.shared.desktop, &now)
			sys.event_raise(r.peer)
		}
	}
	if g_counters != nil && g_counters_new {
		g_counters_new = false
		c := &g_counted
		c.width, c.height, c.count, c.windows = now.width, now.height, now.count, now.windows
		at := 0
		for w in g_windows {
			if w.shared != nil {
				to := &c.windows[at]
				to.title, to.title_count = {}, 0 // a title can name a file, which is not for them
				to.cost = w.shared.cost
				at += 1
			}
		}
		ipc.desktop_write(g_counters, c)
	}
}
