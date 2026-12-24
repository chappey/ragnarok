package browse

import "lib:html"
import "lib:ipc"
import "lib:page"

/*
Moving the page, or a box in it, over a few pictures, so that the eye can follow. Where it goes is known from the start,
and more of the same adds to that. Once it is there, nothing wakes the program any more. Services 65.20
*/

@(private = "file")
SETTLE_US :: f32(45_000) // our choice: what is left after that is a third
@(private = "file")
FRAME_US  :: u64(16_000) // our choice

g_glide: struct {
	is_on:    bool,
	box:      html.Id, // what moves, or 0 for the page
	at, goal: [2]f32,
	last_us:  u64, // 0: not a step yet
}

// Where the page will be.
glide_goal :: proc "contextless" () -> [2]int {
	return {int(g_glide.goal.x), int(g_glide.goal.y)} if g_glide.is_on && g_glide.box == 0 else g_scroll
}

glide_by :: proc "contextless" (by: [2]int) {
	from := glide_goal()
	to := page_clamp(from + by)
	if to == g_scroll && !g_glide.is_on {
		return
	}
	if g_glide.box != 0 || !g_glide.is_on {
		glide_finish()
		g_glide = {at = {f32(g_scroll.x), f32(g_scroll.y)}}
	}
	g_glide.goal = {f32(to.x), f32(to.y)}
	glide_go()
}

// Moves the box with that frame, or with 0 the innermost one at the pointer that still can. False if none does.
glide_box :: proc "contextless" (frame: u16, at: [2]f32, by: [2]f32) -> bool {
	was := g_glide
	if was.is_on && was.box == 0 {
		return false // the page moves already, and goes on also when a box comes by below the pointer
	}
	glide_finish() // what comes adds to where it was going to
	before := g_page.scrolls
	if frame != 0 {
		page.scroll_frame(g_page, frame, by)
	} else {
		page.scroll_at(g_page, at.x, at.y, by)
	}
	for &one, i in g_page.scrolls {
		if one == before[i] {
			continue
		}
		g_glide = {box = one.node, goal = one.at}
		g_glide.at = was.at if was.is_on && was.box == one.node else before[i].at if before[i].node == one.node else {}
		glide_go()
		return true
	}
	g_glide = was // it is at its end: let it get there
	return was.is_on
}

@(private = "file")
glide_go :: proc "contextless" () {
	g := &g_glide
	hints_end()
	for size, i in ([2]int{g_view.w, g_view.h}) { // a long way only shows its end, or all pictures on it would be asked for
		most := 1.5 * f32(max(size, 1))
		g.at[i] = clamp(g.at[i], g.goal[i] - most, g.goal[i] + most)
	}
	if !g.is_on {
		g.is_on, g.last_us = true, 0
		glide_step(ipc.now_us()) // so that a key is seen to do something at once
	}
}

glide_step :: proc "contextless" (now: u64) {
	g := &g_glide
	if !g.is_on || g.last_us != 0 && now < g.last_us + FRAME_US {
		return
	}
	passed := f32(min(now - g.last_us, 100_000) if g.last_us != 0 else FRAME_US) / SETTLE_US
	g.last_us = now
	g.at += (g.goal - g.at) * (1 - 1 / (1 + passed + passed * passed / 2)) // near enough to 1 - e^-passed
	if abs(g.goal.x - g.at.x) < 1 && abs(g.goal.y - g.at.y) < 1 {
		glide_finish()
		pointer_look()
		return
	}
	glide_put()
}

@(private = "file")
glide_put :: proc "contextless" () {
	g := &g_glide
	g_view_due = true
	if g.box == 0 {
		g_scroll = page_clamp({int(g.at.x + 0.5), int(g.at.y + 0.5)})
		return
	}
	for &one in g_page.scrolls {
		if one.node == g.box {
			one.at = g.at
			page.look(g_page, g_page.view)
			return
		}
	}
	g.is_on = false
}

// Goes there at once.
glide_finish :: proc "contextless" () {
	if g_glide.is_on {
		g_glide.at = g_glide.goal
		glide_put()
		g_glide.is_on = false
	}
}

// Stays where it is, as something else decides now.
glide_stop :: proc "contextless" () {
	g_glide.is_on = false
}

// The page around it has changed, and the same text is that much further down.
glide_shift :: proc "contextless" (down: int) {
	if g_glide.is_on && g_glide.box == 0 {
		g_glide.at.y += f32(down)
		goal := page_clamp({int(g_glide.goal.x), int(g_glide.goal.y) + down})
		g_glide.goal = {f32(goal.x), f32(goal.y)}
	}
}

glide_due :: proc "contextless" () -> u64 {
	return g_glide.last_us + FRAME_US if g_glide.is_on else 0
}
