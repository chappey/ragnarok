#+vet !unused-procedures
package css

import "lib:web/html"

/*
Properties that speak of the start and the end of a line instead of the left and the right. https://www.w3.org/TR/css-logical-1/#box

A sheet is read before anybody knows which way an element runs. So what such a property sets is kept under the name that it has in
a page from left to right, with Decl.flows, and until all winners are known it is beside them: see flows_settle. That is
only done for the direction: where lines run down, such a property still speaks of the sides that it would if they ran across. Only lib:web/layout
knows whether they do, so Style.flowing tells it which lengths those are, and flow_named gives them to the sides that are meant.
Which way an element says that it runs is in its Flow_Axes, and lib:web/layout/axes.odin decides which boxes are laid out like that.
*/

// Which way the lines and the blocks in an element run. https://www.w3.org/TR/css-writing-modes-4/#logical-to-physical
Flow_Axes :: struct {
	down: bool, // lines run down, and blocks stand beside each other
	back: [2]bool, // what runs across begins at the right, and what runs down at the bottom
}

flow_axes :: proc "contextless" (s: ^Style) -> Flow_Axes {
	mode := s.word[.Writing_Mode]
	if !is_upright(s) {
		return {back = {from_right(s), false}}
	}
	return {true, {mode == .Vertical_Rl || mode == .Sideways_Rl, from_right(s) != (mode == .Sideways_Lr)}}
}

SIDES_SAME :: [Side]Side{.Top = .Top, .Right = .Right, .Bottom = .Bottom, .Left = .Left}

// Where the sides of a flow are on the page. Its own ones are named as if its lines ran across and its blocks down, so .Left is where
// a line begins that runs from left to right, and .Top is where the first block is.
// https://www.w3.org/TR/css-writing-modes-4/#logical-to-physical
flow_sides :: proc "contextless" (s: ^Style) -> [Side]Side {
	if !is_upright(s) {
		return SIDES_SAME
	}
	sides := [Side]Side{.Top = .Left, .Right = .Bottom, .Bottom = .Right, .Left = .Top}
	if flow_axes(s).back.x {
		sides[.Top], sides[.Bottom] = .Right, .Left
	}
	if s.word[.Writing_Mode] == .Sideways_Lr {
		sides[.Left], sides[.Right] = .Bottom, .Top
	}
	return sides
}

// The same for what stands in its lines: .Top is where the letters have their upper side. In vertical-lr that is where the next line is,
// and not where the first block is. https://www.w3.org/TR/css-writing-modes-4/#line-mappings
line_sides :: proc "contextless" (s: ^Style) -> [Side]Side {
	sides := flow_sides(s)
	if s.word[.Writing_Mode] == .Vertical_Lr {
		sides[.Top], sides[.Bottom] = sides[.Bottom], sides[.Top]
	}
	return sides
}

// Adds a style that is as another one, but for its flow, which is that of `from`. If that is the same flow, or there is no room, it is the same style.
flow_given :: proc "contextless" (c: ^Sheets, style, from: u32) -> (given: u32, ok: bool) {
	mode, direction := c.styles[from].word[.Writing_Mode], c.styles[from].word[.Direction]
	if s := &c.styles[style]; s.word[.Writing_Mode] == mode && s.word[.Direction] == direction {
		return style, true
	}
	if c.style_count == len(c.styles) {
		return style, false
	}
	given = u32(c.style_count)
	c.style_count += 1
	c.styles[given] = c.styles[style]
	c.styles[given].word[.Writing_Mode], c.styles[given].word[.Direction] = mode, direction
	return given, true
}

// Adds a style where all that was said for the flow of a box whose lines run down is said for the sides of the page that it means there.
// If there is no room, it is the same style.
flow_named :: proc "contextless" (c: ^Sheets, style: u32) -> (named: u32, ok: bool) {
	if c.style_count == len(c.styles) {
		return style, false
	}
	named = u32(c.style_count)
	c.style_count += 1
	from, to := &c.styles[style], &c.styles[named]
	to^ = from^
	to.flowing = {}
	initial := INITIAL()
	sides := flow_sides(from)
	for p in from.flowing {
		to.length[p] = initial.length[p]
		if p < .Border_Top_Width {
			continue
		}
		// The style of that border was said for the flow as well if the side that is meant has none.
		if one := Side(int(p) - int(Lengths.Border_Top_Width)); from.word[Words.Border_Top_Style + Words(sides[one])] == .None {
			to.length[p], to.word[Words.Border_Top_Style + Words(one)] = {}, .None
		}
	}
	for p in from.flowing {
		if p <= .Max_Height {
			to.length[Lengths(int(p) ~ 1)] = from.length[p] // each width is beside its height
			continue
		}
		one := Side((int(p) - int(Lengths.Top)) % 4)
		side := sides[one]
		to.length[Lengths(int(p) - int(one) + int(side))] = from.length[p]
		if p >= .Border_Top_Width {
			to.word[Words.Border_Top_Style + Words(side)] = from.word[Words.Border_Top_Style + Words(one)]
			to.color[Colors.Border_Top_Color + Colors(side)] = from.color[Colors.Border_Top_Color + Colors(one)]
			to.tint[Colors.Border_Top_Color + Colors(side)] = from.tint[Colors.Border_Top_Color + Colors(one)]
		}
	}
	return named, true
}

/*
Adds a style that says on the axes of a flow whose lines run down what another one says on those of the page: its Width is the
height. Only what places boxes is turned, and nothing that is only drawn. If there is no room, it is the same style.
*/
style_turn :: proc "contextless" (c: ^Sheets, style: u32, sides: [Side]Side) -> (turned: u32, ok: bool) {
	if c.style_count == len(c.styles) {
		return style, false
	}
	turned = u32(c.style_count)
	c.style_count += 1
	style_turn_again(c, style, turned, sides)
	return turned, true
}

// The same for a style that was turned before, and has changed since then
style_turn_again :: proc "contextless" (c: ^Sheets, style, turned: u32, sides: [Side]Side) {
	from, to := &c.styles[style], &c.styles[turned]
	to^ = from^
	for first in ([?]Lengths{.Top, .Margin_Top, .Padding_Top, .Border_Top_Width}) {
		for of_page, side in sides {
			to.length[first + Lengths(side)] = from.length[first + Lengths(of_page)]
		}
	}
	for pair in ([?][2]Lengths{{.Width, .Height}, {.Min_Width, .Min_Height}, {.Max_Width, .Max_Height}}) {
		to.length[pair[0]], to.length[pair[1]] = from.length[pair[1]], from.length[pair[0]]
	}
	to.word[.Overflow_X], to.word[.Overflow_Y] = from.word[.Overflow_Y], from.word[.Overflow_X]
}

// Whether lines run down
is_upright :: #force_inline proc "contextless" (s: ^Style) -> bool {
	return s.word[.Writing_Mode] != .Horizontal_Tb && s.word[.Writing_Mode] != .None_Such
}

// Whether letters that are written like that, as those of East Asia, stand one below the other in such lines, and are not turned with them.
// https://www.w3.org/TR/css-writing-modes-4/#typographic-mode
has_vertical_type :: #force_inline proc "contextless" (s: ^Style) -> bool {
	return s.word[.Writing_Mode] == .Vertical_Rl || s.word[.Writing_Mode] == .Vertical_Lr
}

// Whether letters stand on a line through their middle, and not on one below them. https://www.w3.org/TR/css-writing-modes-4/#text-baselines
is_centered :: #force_inline proc "contextless" (s: ^Style) -> bool {
	return has_vertical_type(s) && s.word[.Text_Orientation] != .Sideways
}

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
	return has_fold(name, "inline") || has_fold(name, "block") || has_fold(name, "border-start") || has_fold(name, "border-end") || has_fold(name, "corner-start") || has_fold(name, "corner-end")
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
			if p <= of_length(.Border_Left_Width) {
				s.flowing += {Lengths(p)}
			}
		}
	}
	c.flowing, c.has_flowing = {}, false
}
