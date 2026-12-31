package page

import "lib:draw"
import "lib:math"

/*
Elements that share a space: what is nearer to the eye hides what is behind it, whatever comes first in the page. Each of them
is flat, and what lies on both sides of the plane of another one is cut in two there. Then all can be drawn from the back to
the front: a tree of planes, as in Fuchs, Kedem and Naylor, On Visible Surface Generation by A Priori Tree Structures.
https://www.w3.org/TR/css-transforms-2/#3d-rendering-contexts
*/

@(private)
PIECES_MOST    :: 96 // our choice, like the next two: of all such spaces within each other. What is more is not cut
@(private = "file")
CORNERS_MOST   :: 12
@(private = "file")
CUTS_MOST      :: 8
@(private = "file")
NEAR           :: 0.05 // pixels. What is not further from a plane lies in it

// A part of what one element shows without a stop
@(private)
Piece :: struct {
	first, last:  int, // in the list of what to draw
	frame:        u16,
	next:         i16, // in the same list, or -1
	corner_count: u8,
	cut_count:    u8,
	corners:      [CORNERS_MOST][3]f32, // as it is seen: the eye looks down from above, along z
	cuts:         [CUTS_MOST][3]f32, // a, b, c: a * x + b * y + c is not below 0 for what belongs to it
	normal:       [3]f32,
	off:          f32, // of its plane from 0, along that
}

@(private = "file")
List :: struct {
	first, last: i16,
}

@(private = "file")
Scene :: struct {
	p:            ^Page,
	to:           draw.Surface,
	from, corner: [2]int,
	depth:        int,
}

// Draws all from `first` on that is in that space, and gives where in the list it ends.
@(private)
scene_paint :: #force_no_inline proc "contextless" (p: ^Page, to: draw.Surface, from, corner: [2]int, first, last: int, effect, scene: u16, depth: int) -> (end: int) {
	start := p.piece_count
	defer p.piece_count = start
	list := List{-1, -1}
	has_room := true
	for end = first; end < last; {
		frame := effect_below(p, p.outs[end].frame, effect)
		if frame == effect || p.frames[frame].scene != scene {
			break
		}
		from_ := end
		for end < last && effect_below(p, p.outs[end].frame, effect) == frame {
			end += 1
		}
		if p.frames[frame].is_away {
			continue
		}
		if has_room = has_room && p.piece_count < PIECES_MOST; !has_room { // then the rest is as if it was in front
			continue
		}
		piece := &p.pieces[p.piece_count]
		piece^ = {first = from_, last = end, frame = frame, next = -1}
		if piece_open(p, piece) {
			list_add(p, &list, i16(p.piece_count))
			p.piece_count += 1
		}
	}
	s := Scene{p, to, from, corner, depth}
	pieces_paint(&s, list)
	if !has_room {
		done := p.pieces[p.piece_count - 1].last if p.piece_count > start else first
		for at := max(done, first); at < end; {
			frame, from_ := effect_below(p, p.outs[at].frame, effect), at
			for at < end && effect_below(p, p.outs[at].frame, effect) == frame {
				at += 1
			}
			group_paint(p, to, from, corner, from_, at, frame, depth)
		}
	}
	return
}

@(private = "file")
list_add :: proc "contextless" (p: ^Page, list: ^List, number: i16) {
	p.pieces[number].next = -1
	if list.first < 0 {
		list.first = number
	} else {
		p.pieces[list.last].next = number
	}
	list.last = number
}

// Finds out where it is. False if nothing of it can be seen.
@(private = "file")
piece_open :: proc "contextless" (p: ^Page, piece: ^Piece) -> bool {
	BEHIND :: 1e-3 // our choice: what is nearer to the eye than that is cut off
	area, _ := run_area(p, piece.first, piece.last, piece.frame, FAR) or_return
	m := painted_space(p, piece.frame)
	before: [4]f32
	for i in 0 ..= 4 {
		x := area.x + (area.w if i & 3 == 1 || i & 3 == 2 else 0)
		y := area.y + (area.h if i & 3 >= 2 else 0)
		at: [4]f32
		for &v, row in at {
			v = m[row] * x + m[4 + row] * y + m[12 + row]
		}
		add: [2][4]f32
		count := 0
		if i > 0 && (at.w < BEHIND) != (before.w < BEHIND) {
			add[0] = before + (at - before) * ((BEHIND - before.w) / (at.w - before.w))
			add[0].w = BEHIND
			count = 1
		}
		if i < 4 && at.w >= BEHIND {
			add[count] = at
			count += 1
		}
		for q in add[:count] {
			piece.corners[piece.corner_count] = q.xyz / q.w
			piece.corner_count += 1
		}
		before = at
	}
	// Newell: the sum of all sides, so that no single corner counts too much
	corners := piece.corners[:piece.corner_count]
	middle, n: [3]f64
	for a, i in corners {
		b := corners[(i + 1) % len(corners)]
		n += {f64(a.y - b.y) * f64(a.z + b.z), f64(a.z - b.z) * f64(a.x + b.x), f64(a.x - b.x) * f64(a.y + b.y)}
		middle += {f64(a.x), f64(a.y), f64(a.z)}
	}
	size := math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
	if len(corners) < 3 || !(size > 1e-6) {
		return false
	}
	n /= size if n.z >= 0 else -size // towards the eye
	if n.z < 1e-5 { // only its edge is
		return false
	}
	middle /= f64(len(corners))
	piece.normal = {f32(n.x), f32(n.y), f32(n.z)}
	piece.off = f32(n.x * middle.x + n.y * middle.y + n.z * middle.z)
	return true
}

// Takes the first one, and draws all that is behind its plane, then what is in it, and then the rest.
@(private = "file")
pieces_paint :: #force_no_inline proc "contextless" (s: ^Scene, list: List) {
	if list.first < 0 {
		return
	}
	p := s.p
	root := &p.pieces[list.first]
	behind, same, front := List{-1, -1}, List{-1, -1}, List{-1, -1}
	next := root.next
	list_add(p, &same, list.first)
	for at := next; at >= 0; at = next {
		one := &p.pieces[at]
		next = one.next
		low, high := f32(0), f32(0)
		for q in one.corners[:one.corner_count] {
			away := side_of(root, q)
			low, high = min(low, away), max(high, away)
		}
		switch {
		case low >= -NEAR && high <= NEAR: list_add(p, &same, at)
		case low >= -NEAR:                 list_add(p, &front, at)
		case high <= NEAR:                 list_add(p, &behind, at)
		case p.piece_count == PIECES_MOST || one.cut_count == CUTS_MOST:
			list_add(p, &front if high > -low else &behind, at)
		case:
			other := i16(p.piece_count)
			p.piece_count += 1
			p.pieces[other] = one^
			piece_cut(one, root, 1)
			piece_cut(&p.pieces[other], root, -1)
			list_add(p, &front, at)
			list_add(p, &behind, other)
		}
	}
	pieces_paint(s, behind)
	for at := same.first; at >= 0; at = p.pieces[at].next {
		one := &p.pieces[at]
		cuts := one.cuts
		group_paint(p, s.to, s.from, s.corner, one.first, one.last, one.frame, s.depth, cuts[:one.cut_count])
	}
	pieces_paint(s, front)
}

// How far a point is in front of the plane of a piece
@(private = "file")
side_of :: #force_inline proc "contextless" (piece: ^Piece, q: [3]f32) -> f32 {
	return piece.normal.x * q.x + piece.normal.y * q.y + piece.normal.z * q.z - piece.off
}

// Leaves only what is in front of a plane, or behind it if `way` is -1.
@(private = "file")
piece_cut :: proc "contextless" (piece, plane: ^Piece, way: f32) {
	// z of the piece is known for each x and y, so that its place at the plane is as well
	n, by := plane.normal, piece.normal / piece.normal.z
	piece.cuts[piece.cut_count] = [3]f32{n.x - n.z * by.x, n.y - n.z * by.y, n.z * piece.off / piece.normal.z - plane.off} * way
	piece.cut_count += 1
	corners, count := piece.corners, int(piece.corner_count)
	piece.corner_count = 0
	add :: #force_inline proc "contextless" (piece: ^Piece, q: [3]f32) {
		if piece.corner_count < CORNERS_MOST {
			piece.corners[piece.corner_count] = q
			piece.corner_count += 1
		}
	}
	for i in 0 ..< count {
		a, b := corners[i], corners[(i + 1) % count]
		da, db := side_of(plane, a) * way, side_of(plane, b) * way
		if da >= 0 {
			add(piece, a)
		}
		if (da >= 0) != (db >= 0) {
			add(piece, a + (b - a) * (da / (da - db)))
		}
	}
}
