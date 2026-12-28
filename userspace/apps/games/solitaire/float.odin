package solitaire

import "lib:draw"
import "lib:ipc"
import "lib:ui/app"
import "lib:ui/theme"

/*
Cards above the table: those that the pointer holds, and those that glide to their place after a move. They belong to
a pile already, which is drawn without them. When only they move, what was below them is put back and they are drawn
again, so that a move costs their own pixels and not those of the window.
*/

GLIDE_US :: 130_000 // our choice: for cards to get to their place
AUTO_US  :: 70_000 // our choice: when many go one after another
STEP_US  :: 16_000 // our choice: between two pictures

g_float: struct {
	spot:     Spot, // the first of the cards
	offset:   [2]int, // from their place
	from:     [2]int, // this at the start of the glide
	began_us: u64,
	long_us:  u64, // 0: the pointer holds them
	next_us:  u64, // when the next picture of it is due
}

@(private="file")
g_under: ipc.Buffer // what is below them in the window
@(private="file")
g_under_rect: draw.Rect
@(private="file")
g_scratch: ipc.Buffer

is_floating :: proc "contextless" () -> bool {
	return g_float.spot != NOWHERE
}

glide_start :: proc "contextless" (spot: Spot, from: [2]int, long_us: u64) {
	now := ipc.now_us()
	g_float = {spot, from, from, now, long_us, now + STEP_US}
}

// Fast at first. True once they are there.
glide_step :: proc "contextless" (now: u64) -> (ended: bool) {
	f := &g_float
	gone := now - f.began_us
	if gone >= f.long_us {
		f.spot = NOWHERE
		return true
	}
	f.next_us = now + STEP_US
	left := f32(f.long_us - gone) / f32(f.long_us)
	left *= left
	f.offset = {int(f32(f.from.x) * left), int(f32(f.from.y) * left)}
	return false
}

@(private="file")
float_rect :: proc "contextless" () -> draw.Rect {
	first := spot_rect(g_float.spot)
	last := spot_rect(top_of(g_float.spot.pile))
	return {first.x + g_float.offset.x, first.y + g_float.offset.y, last.x + last.w - first.x, last.y + last.h - first.y}
}

@(private="file")
cards_draw :: proc "contextless" (to: draw.Surface) {
	pile := &g_table.piles[g_float.spot.pile]
	edge, thick := theme.ACCENT if g_dragging else EDGE, 2 if g_dragging else 1
	for index in g_float.spot.index ..< pile.count {
		r := spot_rect({g_float.spot.pile, index})
		card_draw(to, r.x + g_float.offset.x, r.y + g_float.offset.y, pile.cards[index], true, r.h, edge, thick)
	}
}

// The last part of a whole picture
float_begin :: proc "contextless" (to: draw.Surface) {
	g_under_rect = draw.intersect(float_rect(), to.clip)
	under_keep(to)
	cards_draw(to)
}

@(private="file")
under_keep :: proc "contextless" (from: draw.Surface) {
	r := g_under_rect
	ipc.buffer_fit(&g_under, max(r.w * r.h, 1))
	draw.blit(draw.surface(g_under.pixels, r.w, r.w, r.h), 0, 0, from, r)
}

// Only they have moved since the last picture. False if the whole of it is needed.
float_draw :: proc "contextless" () -> bool {
	if new, ok := app.picture_begin(); new || !ok {
		return false
	}
	target := app.g_target
	old := g_under_rect
	next := draw.intersect(float_rect(), target.clip)
	all := draw.Rect{min(old.x, next.x), min(old.y, next.y), 0, 0}
	all.w = max(old.x + old.w, next.x + next.w) - all.x
	all.h = max(old.y + old.h, next.y + next.h) - all.y
	all = draw.intersect(all, target.clip)
	if draw.is_empty(old) || draw.is_empty(next) {
		return false
	}
	// Put together elsewhere, or the window could be shown without the cards.
	ipc.buffer_fit(&g_scratch, all.w * all.h)
	scratch := draw.surface(g_scratch.pixels, all.w, all.w, all.h)
	draw.blit(scratch, 0, 0, target, all)
	draw.blit(scratch, old.x - all.x, old.y - all.y, draw.surface(g_under.pixels, old.w, old.w, old.h), {0, 0, old.w, old.h})
	g_under_rect = {next.x - all.x, next.y - all.y, next.w, next.h}
	under_keep(scratch)
	g_under_rect = next
	g_float.offset -= {all.x, all.y}
	cards_draw(scratch)
	g_float.offset += {all.x, all.y}
	draw.blit(target, all.x, all.y, scratch, scratch.clip)
	app.picture_show(all.y, all.y + all.h)
	return true
}
