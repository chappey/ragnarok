package wm

import "lib:draw"
import "lib:ipc"

// The monitors: side by side, each a part of the one picture that is the screen, with a workspace and a bar of its own.
// One of them has the keys, and what we show above the windows comes up there. [doc:services/05-wm#5] (5.24)

MONITORS :: ipc.MONITORS_MOST

Monitor :: struct {
	rect:      Rect, // on the screen
	workspace: int, // that it shows, never one of the two above the others
}

g_monitors: [MONITORS]Monitor
g_monitor_count: int
g_monitor: int // the one with the keys. It shows g_workspace_under

monitor_rect :: proc "contextless" () -> Rect {
	return g_monitors[g_monitor].rect
}

// Takes on what init says. A new one shows the first workspace that no other one does.
monitors_follow :: proc "contextless" (s: ^ipc.Screen) {
	count := clamp(int(s.monitor_count), 1, MONITORS)
	for i in 0 ..< count {
		m, part := &g_monitors[i], s.monitors[i]
		m.rect = draw.intersect(g_screen, {int(part.x), int(part.y), int(part.width), int(part.height)})
		if i >= g_monitor_count && i > 0 {
			m.workspace = 0
			for monitor_showing(m.workspace, i) >= 0 {
				m.workspace += 1
			}
		}
	}
	g_monitor_count = count
	if g_monitor >= count {
		monitor_go(0)
	}
}

// The monitor that shows a workspace, or -1. The two above the others are where the keys are.
monitor_showing :: proc "contextless" (workspace: int, count := MONITORS) -> int {
	if workspace >= WORKSPACES {
		return g_monitor if workspace == g_workspace else -1
	}
	for m, i in g_monitors[:min(count, max(g_monitor_count, 1))] {
		if m.workspace == workspace {
			return i
		}
	}
	return -1
}

// The one that a workspace is on, or would come up on
monitor_for :: proc "contextless" (workspace: int) -> ^Monitor {
	at := monitor_showing(workspace)
	return &g_monitors[at if at >= 0 else g_monitor]
}

monitor_at :: proc "contextless" (p: [2]int) -> int {
	for m, i in g_monitors[:g_monitor_count] {
		if p.x >= m.rect.x && p.x < m.rect.x + m.rect.w {
			return i
		}
	}
	return g_monitor
}

// Moves the keys to another monitor. What was above the workspace of the old one goes away.
monitor_go :: proc "contextless" (to: int) {
	if to == g_monitor {
		return
	}
	border := key_window()
	focus_leave()
	above := g_workspace != g_workspace_under
	g_monitor = to
	g_workspace_under = g_monitors[to].workspace
	g_workspace = g_workspace_under
	focus_enter()
	if above {
		arrange()
	}
	border_dirty(border)
	border_dirty(key_window())
	toasts_fit()
}

// The same from the keyboard: the pointer goes along, or its next step would take the keys back.
monitor_step :: proc "contextless" (by: int) {
	if g_monitor_count > 1 && g_overlay < 0 {
		monitor_go((g_monitor + g_monitor_count + by) % g_monitor_count)
		pointer_follow()
	}
}

pointer_follow :: proc "contextless" () {
	if r := monitor_rect(); !draw.contains(r, g_pointer) {
		pointer_move({r.x + r.w / 2, r.y + r.h / 2})
	}
}

// Moves a window to what the next monitor shows, and the keys with it.
window_carry :: proc "contextless" (w, by: int) {
	if w >= 0 && g_monitor_count > 1 {
		to := (g_monitor + g_monitor_count + by) % g_monitor_count
		window_send(w, g_monitors[to].workspace)
		monitor_go(to)
		focus_go(w)
		pointer_follow()
	}
}

// Whether the pointer can reach the windows of a workspace: it is on show, and nothing hides it.
workspace_reached :: proc "contextless" (workspace: int) -> bool {
	return workspace == g_workspace || workspace != g_workspace_under && monitor_showing(workspace) >= 0
}
