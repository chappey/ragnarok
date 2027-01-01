package css

import "lib:web/html"

/*
Properties that speak of the start and the end of a line instead of the left and the right. https://www.w3.org/TR/css-logical-1/#box

A sheet is read before anybody knows which way an element runs. So what such a property sets is kept under the name that it has in
a page from left to right, with Decl.flows, and until all winners are known it is beside them: see flows_settle. Text is never
vertical here, and a page that asks for that is laid out as if it ran across, so the start of a block is always its top.
*/

// Whether what is in a box begins at its right. https://www.w3.org/TR/css-writing-modes-3/#direction
from_right :: #force_inline proc "contextless" (s: ^Style) -> bool {
	return s.word[.Direction] == .Rtl
}

// Whether the name of a property that we know speaks of the start or the end
@(private)
is_flow_name :: proc "contextless" (name: string) -> bool {
	switch html.lower(name[0]) {
	case 'b', 'c', 'i', 'm', 'p': // border, corner, inset, margin, padding
	case: return false
	}
	return has_fold(name, "inline") || has_fold(name, "border-start") || has_fold(name, "border-end") || has_fold(name, "corner-start") || has_fold(name, "corner-end")
}

@(private)
side_turned :: #force_inline proc "contextless" (side: int) -> int {
	return (4 - side) % 4 // the left for the right, of Side
}

// The property that sets on the other side what this one sets on its own
@(private)
turned :: proc "contextless" (p: Property) -> Property {
	if first := of_length(.Radius_Top_Left); p >= first && p < first + 4 { // around the box, so each is beside its counterpart
		return first + (p - first) ~ 1
	}
	if is_corner(p) {
		return of_other(.Corner_Top_Left) + (p - of_other(.Corner_Top_Left)) ~ 1
	}
	for first in ([?]Property{of_length(.Top), of_length(.Margin_Top), of_length(.Padding_Top), of_length(.Border_Top_Width), of_word(.Border_Top_Style), of_color(.Border_Top_Color)}) {
		if p >= first && p < first + 4 {
			return first + Property(side_turned(int(p - first)))
		}
	}
	return p
}

// A declaration that wins until a later one does.
@(private)
winner_put :: #force_inline proc "contextless" (c: ^Sheets, p: Property, d: ^Decl) {
	c.winner_step += 1
	if d.flows {
		c.flowing[p], c.flowing_steps[p] = d, c.winner_step
		c.has_flowing = true
		return
	}
	c.winners[p], c.winner_steps[p] = d, c.winner_step
}

// Finds out which way an element runs, and puts what depends on that among the winners, where the later one still wins.
@(private)
flows_settle :: proc "contextless" (c: ^Sheets, made, above: u32) {
	c.turns = false
	if !c.has_flowing && c.winners[of_other(.Animation_Name)] == nil { // nobody asks
		return
	}
	s := &c.styles[made]
	apply(c, s, &c.styles[above], int(of_word(.Direction)), nil)
	c.turns = from_right(s)
	if !c.has_flowing {
		return
	}
	for d, i in c.flowing {
		if d == nil {
			continue
		}
		p := turned(Property(i)) if c.turns else Property(i)
		if c.winners[p] == nil || c.winner_steps[p] < c.flowing_steps[i] {
			c.winners[p] = d
		}
	}
	c.flowing, c.has_flowing = {}, false
}
