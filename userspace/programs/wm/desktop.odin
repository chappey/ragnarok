package wm

import "base:intrinsics"
import "lib:proto"
import "lib:sys"

// Tells whoever drives the desktop from outside what windows there are. There is nobody unless the machine
// has a channel to its host. Services 24.6

g_desktop: ^proto.Desktop // nil: nobody wants to know
g_desktop_peer: sys.Handle
g_desktop_told: proto.Desktop_State

desktop_tell :: proc "contextless" () {
	if g_desktop == nil {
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
	if now == g_desktop_told {
		return
	}
	g_desktop_told = now
	version := intrinsics.atomic_load(&g_desktop.version) | 1
	intrinsics.atomic_store(&g_desktop.version, version)
	g_desktop.now = now
	intrinsics.atomic_store(&g_desktop.version, version + 1)
	sys.event_raise(g_desktop_peer)
}
