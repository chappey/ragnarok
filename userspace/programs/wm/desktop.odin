package wm

import "lib:proto"
import "lib:sys"

// Tells whoever drives the desktop from outside what windows there are, and wakes them. There is nobody unless
// the machine has a channel to its host (Services 24.6). What the pictures cost is told to whoever has the
// telemetry, and wakes nobody: the telling should not change what is measured. Services 5.14

g_desktop: ^proto.Desktop // nil: nobody wants to know
g_desktop_peer: sys.Handle
g_desktop_told: proto.Desktop_State
g_counters: ^proto.Desktop // nil: there was no memory for it
g_counted: proto.Desktop_State // but for the windows, which are made anew
g_counters_new: bool

desktop_tell :: proc "contextless" () {
	if g_desktop == nil && !g_counters_new {
		return
	}
	#assert(proto.DESKTOP_WINDOWS == WINDOWS && u32(proto.Workspace.Scratchpad) == SCRATCH && u32(proto.Workspace.Minimized) == MINIMIZED)
	@(static) now: proto.Desktop_State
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
			workspace = .Overlay if i == g_overlay else proto.Workspace(g_where[i]),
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
	if g_desktop != nil && now != g_desktop_told {
		g_desktop_told = now
		proto.desktop_write(g_desktop, &now)
		sys.event_raise(g_desktop_peer)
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
		proto.desktop_write(g_counters, c)
	}
}
