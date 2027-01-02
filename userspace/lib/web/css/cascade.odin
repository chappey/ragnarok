#+vet !unused-procedures
package css

import "base:intrinsics"
import "lib:checksum"
import "lib:web/html"

// Which declarations count for an element, and what comes out. https://www.w3.org/TR/css-cascade-5/#cascade-sort

@(private)
MATCHES_MOST :: 256 // our choice: rules of one element

@(private)
GROUP_BITS :: 50 // of an order: above them are the origin, whether it is the tree of the element, and the layer
@(private)
TREE_BITS :: 60
@(private)
ORIGIN_BITS :: 62
@(private)
NUMBER_BITS :: 15 // for the number of a selector, and above that the place of its sheet in a shadow tree
#assert(LAYERS_MOST <= 1 << (TREE_BITS - GROUP_BITS) && PLACES_MOST <= 1 << (20 - NUMBER_BITS))
#assert(LAYERS_MOST <= 1 << 12)

@(private)
Match :: struct {
	order:  u64, // by origin, layer, specificity and place
	number: u32,
}

INITIAL :: proc "contextless" () -> (s: Style) {
	for &l, p in s.length {
		#partial switch p {
		case .Width, .Height, .Min_Width, .Min_Height, .Top, .Right, .Bottom, .Left, .Flex_Basis: l.kind = .Auto
		case .Max_Width, .Max_Height: l.kind = .None
		case .Row_Gap, .Column_Gap, .Fit_Tolerance: l.kind = .Normal
		case .Tab_Size: l = {px = 8, kind = .Spaces}
		case .Border_Top_Width, .Border_Right_Width, .Border_Bottom_Width, .Border_Left_Width: l.px = 3
		}
	}
	for &w, p in s.word {
		w = word_initial(p)
	}
	s.color[.Color] = 0xFF_000000
	for p in Colors.Border_Top_Color ..= Colors.Border_Left_Color {
		s.color[p] = 0xFF_000000
	}
	s.size, s.weight, s.wide, s.shrink, s.opacity, s.z_auto = 16, 400, 100, 1, 1, true
	s.line_factor = LINE_NORMAL
	s.look.is_auto = {.Thick}
	s.under, s.skips = UNDER_AUTO, LINE_SKIPS
	s.orphans, s.widows = 2, 2
	s.own_zoom, s.zoom = 1, 1
	return
}

@(private)
word_initial :: proc "contextless" (p: Words) -> Word {
	switch p {
	case .Display: return .Inline
	case .Position: return .Static
	case .Float, .Clear, .Border_Top_Style, .Border_Right_Style, .Border_Bottom_Style, .Border_Left_Style, .Text_Transform, .Hanging_Punctuation: return .None
	case .Overflow_X, .Overflow_Y, .Visibility, .Clip: return .Visible
	case .Box_Sizing: return .Content_Box
	case .Flex_Direction: return .Row
	case .Flex_Wrap: return .Nowrap
	case .Justify_Content, .Align_Items, .Align_Content, .Font_Style, .White_Space, .Overflow_Wrap, .Word_Break, .Text_Autospace: return .Normal
	case .Align_Self, .Table_Layout, .Text_Align_Last, .Text_Justify, .Line_Break, .Wrap_Inside, .Text_Wrap_Style: return .Auto
	case .Text_Wrap_Mode: return .Wrap
	case .Justify_Items: return .Normal
	case .Justify_Self: return .Auto
	case .Grid_Flow: return .Row
	case .Lanes_Direction, .Lanes_Pack: return .Normal
	case .Column_Rule_Break, .Row_Rule_Break, .Column_Rule_Seen, .Row_Rule_Seen: return .Normal
	case .Rule_Overlap: return .Row_Over_Column
	case .Vertical_Align: return .Baseline
	case .Background_Repeat: return .Repeat
	case .Background_Attachment: return .Scroll
	case .Text_Align: return .Start
	case .List_Style_Type: return .Disc
	case .List_Style_Position: return .Outside
	case .Border_Collapse: return .Separate
	case .Caption_Side: return .Top
	case .Text_Overflow: return .Clip
	case .Box_Orient: return .Horizontal
	case .Pointer_Events, .Scrollbar_Width: return .Auto
	case .Writing_Mode: return .Horizontal_Tb
	case .Text_Orientation: return .Mixed
	case .Direction: return .Ltr
	case .Unicode_Bidi: return .Normal
	case .Break_Before, .Break_After, .Break_Inside: return .Auto
	case .Box_Decoration_Break: return .Slice
	case .Column_Fill: return .Balance
	case .Column_Span: return .None
	case .Column_Wrap: return .Auto
	case .Margin_Trim, .Text_Box_Trim: return .None
	case .Text_Box_Edge: return .Auto
	case .Font_Caps, .Font_Position: return .Normal
	case .Ruby_Position: return .Alternate
	case .Ruby_Align: return .Space_Around
	case .Ruby_Overhang: return .Auto
	case .Font_Kerning, .Synthesis_Weight, .Synthesis_Style, .Synthesis_Caps, .Synthesis_Position: return .Auto
	case .Transform_Style: return .Flat
	case .Interpolate_Size: return .Numeric_Only
	case .Backface_Visibility: return .Visible
	case .Transform_Box: return .View_Box
	}
	return .None
}

// Works out the style of every element. `user` of an element is then its place in `styles`, or 0 if there is no room.
// The styles of what is not shown are left out.
styles_make :: proc "contextless" (c: ^Sheets) {
	d := c.d
	if c.is_styled {
		before_keep(c)
	}
	first_start := c.starts_count
	tables_begin(c)
	for id := html.ROOT; id != 0; {
		n := &d.nodes[id]
		hidden := false
		if n.kind == .Element {
			old := n.user if before_holds(c) else 0
			n.user = 0
			style_noted(c, id, old)
			hidden = n.user == 0 || c.styles[n.user].word[.Display] == .None
			if id == d.html && n.user != 0 {
				c.root_font = root_font_of(&c.styles[n.user])
			}
		} else {
			n.user = 0
		}
		if hidden {
			styles_drop(c, id)
		} else if first := html.flat_first(d, id); first != 0 || n.shadow != 0 {
			unshown_drop(c, id)
			if first == 0 {
				id = after(c, id)
				continue
			}
			above_note(c, id, true)
			id = first
			continue
		}
		id = after(c, id)
	}
	c.made_count = c.style_count
	marks_clear(c)
	c.is_styled, c.before = true, {}
	starts_settle(c, first_start)
}

// Empties the tables of all that elements have, so that their styles can be made.
@(private)
tables_begin :: proc "contextless" (c: ^Sheets) {
	layers_rank(c)
	c.all_steps, c.has_left, c.animate_left, c.find_left = 0, HAS_ALL_STEPS_MOST, ANIMATE_STEPS_MOST, FIND_STEPS_MOST
	// What the elements add to the sheets, of which there may be some from the last time
	if c.is_made {
		c.used, c.decl_count = c.sheets_used, c.sheets_decls
	}
	c.is_made, c.sheets_used, c.sheets_decls = true, c.used, c.decl_count
	c.scope_count, c.custom_count = 1, 0
	c.above = {}
	c.styles[0] = INITIAL()
	c.styles[0].size *= c.zoom
	c.style_count = 1
	c.rares[0], c.rare_count = {}, 1
	if !c.before.is_there && 2 * c.tint_count > len(c.tints) { // the styles from before have their places in it too
		for &tint in c.tints {
			tint = {}
		}
		c.tint_count = 0
	}
	calcs_clear(c)
	c.root_font = root_font_first(c)
	c.transitions_count = 1
	c.has_letters, c.has_anchored, c.has_places, c.has_insets = false, false, false, false
	c.scopes[0] = {}
	for &q in c.queries[:c.query_count] {
		q.seen = 0
	}
}

// What comes next when all in this one is done
@(private)
after :: proc "contextless" (c: ^Sheets, id: Id) -> Id {
	for at := id; at != 0; {
		if next := html.flat_next(c.d, at); next != 0 {
			return next
		}
		at = html.flat_parent(c.d, at)
		if at != 0 {
			above_note(c, at, false)
		}
	}
	return 0
}

style_of :: #force_inline proc "contextless" (c: ^Sheets, id: Id) -> ^Style {
	return &c.styles[c.d.nodes[id].user]
}

@(private)
style_make :: proc "contextless" (c: ^Sheets, id: Id) -> u32 {
	d := c.d
	c.steps, c.made_for = 0, id
	n := &d.nodes[id]
	names_note(c, id)
	f := Finder{id = id}
	matches_find(c, &f)
	pseudos := f.pseudos
	above := d.nodes[html.flat_parent(d, id)].user
	made := style_add(c, above) or_else 0
	if made == 0 {
		return 0
	}
	matched := f.matches[:f.count]
	decl_kept := c.decl_count
	declarations_gather(c, id, matched, .None, made, above, id)
	rares, transitions := c.rare_count, c.transitions_count
	style_finish(c, made, above, id)
	if c.between_count > 0 {
		betweens_show(c, made, above, id, matched, .None, rares, transitions)
	}
	c.decl_count = decl_kept
	n.user = made // it can be the container of its ::before
	if pseudos - {.None} != {} && c.styles[made].word[.Display] != .None {
		for pseudo in Pseudo.Before ..= Pseudo.Scroll_Bar {
			if pseudo not_in pseudos || pseudo == .Scroll_Bar && !has_bars(&c.styles[made]) || pseudo == .Marker && c.styles[made].word[.Display] != .List_Item {
				continue
			}
			one := style_add(c, made) or_else 0
			if one == 0 {
				break
			}
			declarations_gather(c, 0, matched, pseudo, one, made, id)
			if pseudo == .Marker {
				marker_settle(c)
			}
			rares, transitions = c.rare_count, c.transitions_count
			style_finish(c, one, made, 0)
			if c.between_count > 0 {
				betweens_show(c, one, made, 0, matched, pseudo, rares, transitions)
			}
			c.decl_count = decl_kept
			s := &c.styles[one]
			if pseudo == .First_Letter { // it is in a line or floats, whatever a sheet says
				s.word[.Display] = .Inline if s.word[.Float] == .None else .Block
				s.word[.Position] = .Static
				c.has_letters = true
				c.styles[made].letter = u8(one - made)
				continue
			}
			if pseudo == .Marker {
				c.styles[made].marker = u8(one - made)
				continue
			}
			if pseudo == .Scroll_Bar {
				if is_no_bar(s) {
					c.styles[made].word[.Scrollbar_Width] = .None
				}
				c.style_count -= 1
				continue
			}
			if s.content == NONE || s.word[.Display] == .None {
				c.style_count -= 1
				continue
			}
			if pseudo == .Before {
				c.styles[made].before = one
			} else {
				c.styles[made].after = one
			}
		}
	}
	return made
}

// Leaves only what a ::marker takes of its declarations: how its text looks, and counters. https://www.w3.org/TR/css-lists-3/#marker-properties
// Our choice: not yet `content`, as long as list-style-type takes no text either.
@(private)
marker_settle :: proc "contextless" (c: ^Sheets) {
	WORDS :: bit_set[Words; u128] {
		.Font_Style, .Font_Caps, .Font_Position, .Font_Kerning, .Synthesis_Weight, .Synthesis_Style, .Synthesis_Caps, .Synthesis_Position,
		.White_Space, .Text_Wrap_Mode, .Text_Wrap_Style, .Text_Transform, .Overflow_Wrap, .Word_Break, .Line_Break, .Direction, .Unicode_Bidi,
	}
	for &d, at in c.winners {
		takes := false
		switch {
		case at < P_WORDS:  takes = Lengths(at) == .Letter_Spacing || Lengths(at) == .Word_Spacing
		case at < P_COLORS: takes = Words(at - P_WORDS) in WORDS
		case at < P_OTHERS: takes = Colors(at - P_COLORS) == .Color
		case:
			#partial switch Others(at - P_OTHERS) {
			case .Font_Size, .Font_Weight, .Font_Width, .Font_Family, .Line_Height, .Font_Ligatures, .Font_Size_Adjust, .Font_Variation, .Text_Shadow,
			     .Emphasis_Style, .Emphasis_Color, .Emphasis_Position, .Skip_Ink, .Counter_Reset, .Counter_Increment, .Counter_Set: takes = true
			}
		}
		d = d if takes else nil
	}
}

// Whether a sheet can still say with ::-webkit-scrollbar that there are none. The property goes before it, as in other
// browsers. https://www.w3.org/TR/css-scrollbars-1/#scrollbar-width
@(private)
has_bars :: proc "contextless" (s: ^Style) -> bool {
	return s.word[.Scrollbar_Width] == .Auto && (s.word[.Overflow_X] != .Visible || s.word[.Overflow_Y] != .Visible)
}

// How pages say it: none, or without a size. One size alone can be meant for one of the two bars.
@(private)
is_no_bar :: proc "contextless" (s: ^Style) -> bool {
	wide, high := s.length[.Width], s.length[.Height]
	no_wide, no_high := wide == Len{}, high == Len{}
	return s.word[.Display] == .None || no_wide && (no_high || high.kind == .Auto) || no_high && wide.kind == .Auto
}

// A style with all that is inherited. https://www.w3.org/TR/css-cascade-4/#inheriting
@(private)
style_add :: proc "contextless" (c: ^Sheets, above: u32) -> (number: u32, ok: bool) {
	if c.style_count == len(c.styles) {
		c.cut = true
		return
	}
	from := &c.styles[above]
	s := &c.styles[c.style_count]
	s^ = INITIAL()
	for p in Lengths.Border_Top_Width ..= Lengths.Border_Left_Width {
		s.length[p].px *= c.zoom
	}
	for p in LENGTHS_INHERITED {
		s.length[p] = from.length[p]
	}
	for p in WORDS_INHERITED {
		s.word[p] = from.word[p]
	}
	s.color[.Color], s.tint[.Color] = from.color[.Color], from.tint[.Color]
	s.size, s.line, s.line_factor, s.weight, s.family, s.scope = from.size, from.line, from.line_factor, from.weight, from.family, from.scope
	s.own, s.lean, s.wide = from.own, from.lean, from.wide
	s.orphans, s.widows = from.orphans, from.widows
	s.quotes, s.under, s.skips, s.root_size, s.text_shadow = from.quotes, from.under, from.skips, from.root_size, from.text_shadow
	s.emphasis = from.emphasis
	s.ligatures, s.adjust, s.axes = from.ligatures, from.adjust, from.axes
	s.near = from.near
	if r := rare_of(c, from); from.rare != 0 && r.contains != .None {
		s.near[0] = r.container
		s.near[1] = r.container if r.contains == .Both else s.near[1]
	}
	c.style_count += 1
	return u32(c.style_count - 1), true
}

// Finds the declaration that wins for each property.
@(private)
declarations_gather :: proc "contextless" (c: ^Sheets, id: Id, matches: []Match, pseudo: Pseudo, made, above: u32, owner: Id) {
	c.winners, c.winner_step, c.between_count = {}, 0, 0
	c.expanded, c.own_scope = nil, 0
	c.taint_count = c.starting_taints
	// Custom properties of this element come first: others need them.
	inline_first, inline_count := 0, 0
	hint_first, hint_count := 0, 0
	if id != 0 && !c.plain {
		hint_first = c.decl_count
		hints_add(c, id)
		hint_count = c.decl_count - hint_first
		if text, ok := html.attr(c.d, id, "style"); ok {
			inline_first = c.decl_count
			at := c.used
			if keep(c, text).count > 0 {
				r := Reader{c, at, c.used}
				declarations_read(&r)
			}
			inline_count = c.decl_count - inline_first
		}
	}
	custom_first := c.custom_count
	hinted := false
	for m in matches {
		s := &c.selectors[m.number]
		if s.pseudo != pseudo || pseudo != .None && s.query != 0 && !query_fits(c, s.query, owner) {
			continue
		}
		if !hinted && s.origin == .Author { // https://www.w3.org/TR/css-cascade-5/#preshint
			winners_take(c, c.decls[hint_first:][:hint_count], false)
			hinted = true
		}
		winners_take(c, c.decls[s.decl_first:][:s.decl_count], false)
	}
	if !hinted {
		winners_take(c, c.decls[hint_first:][:hint_count], false)
	}
	winners_take(c, c.decls[inline_first:][:inline_count], false)
	for i := 0; id != 0 && c.animated != nil; i += 1 { // https://www.w3.org/TR/web-animations-1/#the-effect-stack
		one := c.animated(c.animated_user_ptr, id, i)
		if !one.is_there {
			break
		}
		if one.is_between && between_note(c, &one) {
			continue
		}
		first, at := c.decl_count, c.used
		if keep(c, one.text).count > 0 {
			r := Reader{c, at, c.used}
			declarations_read(&r)
		}
		winners_take(c, c.decls[first:c.decl_count], false)
	}
	// With !important, the origins and the layers count the other way round, and the attribute is above all layers.
	// https://www.w3.org/TR/css-cascade-5/#cascade-origin https://www.w3.org/TR/css-cascade-5/#layer-ordering
	own := false
	important := c.custom_count
	for to := len(matches); to > 0; {
		from := to - 1
		for from > 0 && matches[from - 1].order >> GROUP_BITS == matches[to - 1].order >> GROUP_BITS {
			from -= 1
		}
		if !own && c.selectors[matches[from].number].origin == .Browser {
			winners_take(c, c.decls[inline_first:][:inline_count], true)
			own = true
		}
		for m in matches[from:to] {
			if s := &c.selectors[m.number]; s.pseudo == pseudo && (pseudo == .None || s.query == 0 || query_fits(c, s.query, owner)) {
				winners_take(c, c.decls[s.decl_first:][:s.decl_count], true)
			}
		}
		to = from
	}
	if !own {
		winners_take(c, c.decls[inline_first:][:inline_count], true)
	}
	scope_add(c, made, custom_first, c.custom_count - custom_first)
	flows_settle(c, made, above)
	animations_apply(c, made, important)
	c.moving_from = c.decl_count
	moves_take(c, made, owner, pseudo)
	c.moving_to = c.decl_count
	scope_share(c, made)
	reverts_take(c, matches, pseudo)
}

// Puts what the browser itself says in the place of each `revert`. https://www.w3.org/TR/css-cascade-5/#default
@(private)
reverts_take :: proc "contextless" (c: ^Sheets, matches: []Match, pseudo: Pseudo) {
	last: ^Decl // most of them come from a shorthand, one after the other
	speaks := false
	for p in 0 ..< Property(PROPERTIES) {
		d := c.winners[p]
		if d == nil || d.kind != .Raw && d.kind != .Unset {
			continue
		}
		if d.kind == .Raw {
			if d != last {
				last, speaks = d, has_fold(text_of(c, d.span), "revert")
			}
			if !speaks {
				continue
			}
			d = expand(c, d, p, nil)
			c.expanded = nil // that was without the sizes
			if d == nil {
				continue
			}
		}
		if d.kind != .Unset || d.word != .Revert {
			continue
		}
		c.winners[p] = nil
		for m in matches {
			s := &c.selectors[m.number]
			if s.origin != .Browser || s.pseudo != pseudo {
				continue
			}
			for &one in c.decls[s.decl_first:][:s.decl_count] {
				if one.kind != .Custom && (turned(one.property) if one.flows && c.turns else one.property) == p && one.short == .None {
					c.winners[p] = &one
				}
			}
		}
	}
}

// Gives an element more variables of its own, which are the last ones of all.
@(private)
scope_add :: proc "contextless" (c: ^Sheets, made: u32, first, count: int) {
	if c.own_scope != 0 {
		c.scopes[c.own_scope].count += u32(count)
	} else if count > 0 {
		if c.scope_count == len(c.scopes) {
			c.cut = true
			return
		}
		c.scopes[c.scope_count] = {parent = c.styles[made].scope, first = u32(first), count = u32(count)}
		c.styles[made].scope = u32(c.scope_count)
		c.own_scope = u32(c.scope_count)
		c.scope_count += 1
	}
}

/*
Many pages give each element the same hundred variables, with a rule for `*`. So an element whose rules set the same ones
as those of another element has the same place in the table, and one that sets those that are around it already has none
of its own. It is the last one in both tables until then.
*/
@(private)
scope_share :: proc "contextless" (c: ^Sheets, made: u32) {
	if c.own_scope == 0 {
		return
	}
	s := &c.scopes[c.own_scope]
	hash := checksum.FNV32
	mix :: proc "contextless" (hash: ^u32, value: u32) {
		hash^ = (hash^ ~ value) * checksum.FNV32_PRIME
		hash^ ~= hash^ >> 15
	}
	own := c.customs[s.first:][:s.count]
	for one in own {
		mix(&hash, one.name.at + one.first)
		mix(&hash, one.value.at + one.count)
	}
	slot := &c.shared[hash % len(c.shared)]
	if one := c.scopes[slot^]; slot^ != 0 && slot^ < c.own_scope && one.count == s.count && slice_same(c.customs[one.first:][:one.count], own) {
		c.custom_count = int(s.first)
		s.first = one.first
	}
	around := c.scopes[s.parent]
	same := s.parent if s.parent != 0 && around.first == s.first && around.count == s.count else 0
	mix(&hash, s.parent)
	other := &c.shared[hash % len(c.shared)]
	if one := c.scopes[other^]; same == 0 && other^ != 0 && other^ < c.own_scope && one == s^ {
		same = other^
	}
	if same == 0 {
		slot^, other^ = c.own_scope, c.own_scope
		return
	}
	c.scope_count -= 1
	c.own_scope = same
	c.styles[made].scope = same
}

@(private)
slice_same :: proc "contextless" (a, b: []Custom) -> bool {
	for one, i in a {
		if one != b[i] {
			return false
		}
	}
	return true
}

@(private)
winners_take :: proc "contextless" (c: ^Sheets, decls: []Decl, important: bool) {
	run := Custom{important = important}
	first := intrinsics.ptr_sub(raw_data(decls), raw_data(c.decls))
	for &d, i in decls {
		if d.important != important {
			continue
		}
		if d.kind == .Custom {
			if first >= c.sheets_decls { // it will be gone
				custom_add(c, {name = d.span, value = d.more})
				continue
			}
			if run.count == 0 {
				run.first = u32(first + i)
			}
			run.count = u32(first + i) - run.first + 1
		} else if d.kind == .Raw && d.short != .None {
			for p in 0 ..< PROPERTIES {
				if covers(d.short, Property(p)) {
					winner_put(c, Property(p), &d)
				}
			}
		} else {
			winner_put(c, d.property, &d)
		}
	}
	if run.count > 0 {
		custom_add(c, run)
	}
}

@(private)
custom_add :: proc "contextless" (c: ^Sheets, one: Custom) {
	if c.custom_count == len(c.customs) {
		c.cut = true
		return
	}
	c.customs[c.custom_count] = one
	c.custom_count += 1
}

// What is inherited grows with the element, and so does what a border has by itself.
@(private)
zoom_put :: proc "contextless" (c: ^Sheets, s, from: ^Style) {
	s.zoom = clamp(from.zoom * s.own_zoom, 1e-3, 1e3) // our choice
	if s.zoom == 1 && s.own_zoom == 1 {
		return
	}
	for p in Lengths.Border_Top_Width ..= Lengths.Border_Left_Width {
		s.length[p].px *= s.zoom
	}
	for p in LENGTHS_INHERITED {
		s.length[p] = len_grown(s.length[p], s.own_zoom)
	}
	s.size *= s.own_zoom
	s.line *= s.own_zoom
	s.under = under_grown(s.under, s.own_zoom)
}

@(private)
len_grown :: #force_inline proc "contextless" (l: Len, by: f32) -> Len {
	return {px = l.px * by, part = l.part, kind = l.kind, calc = l.calc} if l.kind != .Spaces && l.calc != .Text else l
}

@(private)
under_grown :: #force_inline proc "contextless" (under, by: f32) -> f32 {
	return under if under == UNDER_AUTO else under * by
}

// A size of the root element for another one, such as what `rem` is
@(private)
root_for :: #force_inline proc "contextless" (c: ^Sheets, s: ^Style, size: f32) -> f32 {
	zoom := c.root_font.zoom
	return size if s.zoom == zoom || zoom <= 0 else size / zoom * s.zoom
}

@(private)
root_font_for :: #force_inline proc "contextless" (c: ^Sheets, s: ^Style) -> (font: Root_Font) {
	font = c.root_font
	font.line = root_for(c, s, font.line)
	return
}

// That of the root element itself, while its own is not known. https://www.w3.org/TR/css-values-4/#rem
@(private)
root_font_first :: proc "contextless" (c: ^Sheets) -> Root_Font {
	return {size = 16 * c.zoom, zoom = 1, line = -16 * c.zoom}
}

@(private)
root_font_of :: proc "contextless" (s: ^Style) -> Root_Font {
	return {s.size, s.zoom, line_for(s), s.family, s.own}
}

// Turns the winners into a style.
@(private)
style_finish :: proc "contextless" (c: ^Sheets, made, above: u32, id: Id) {
	s := &c.styles[made]
	from := &c.styles[above]
	// The size of the font first: other lengths can depend on it.
	sizes := sizes_of(c, from)
	sizes.near = s.near
	zoom_at := int(of_other(.Zoom))
	apply(c, s, from, zoom_at, &sizes)
	zoom_put(c, s, from)
	is_root := id != 0 && id == c.d.html
	sizes.font, sizes.line, sizes.root, sizes.zoom = sizes.font * s.own_zoom, sizes.line * s.own_zoom, root_for(c, s, c.root_font.size), s.zoom
	sizes.of_root = root_font_for(c, s)
	if is_root {
		sizes.of_root = root_font_first(c)
		sizes.root = sizes.of_root.size * s.zoom
		sizes.of_root.line *= s.zoom
	}
	size_at := int(of_other(.Font_Size))
	family_at := int(of_other(.Font_Family))
	weight_at := int(of_other(.Font_Weight))
	adjust_at := int(of_other(.Font_Size_Adjust))
	axes_at := int(of_other(.Font_Variation))
	line_at := int(of_other(.Line_Height))
	color_at := int(of_color(.Color))
	apply(c, s, from, size_at, &sizes)
	apply(c, s, from, family_at, &sizes)
	apply(c, s, from, weight_at, &sizes)
	apply(c, s, from, adjust_at, &sizes)
	apply(c, s, from, axes_at, &sizes)
	for p in ([2]Words{.Font_Style, .Synthesis_Style}) { // which font it is goes by these as well
		apply(c, s, from, int(of_word(p)), &sizes)
	}
	own_font_put(c, s)
	sizes.font, sizes.family, sizes.own = s.size, s.family, s.own
	if is_root {
		sizes.root, sizes.of_root.family, sizes.of_root.own = s.size, s.family, s.own
	}
	apply(c, s, from, line_at, &sizes)
	sizes.line = line_for(s)
	if is_root {
		sizes.of_root = root_font_of(s)
	}
	apply(c, s, from, color_at, &sizes)
	sizes.color, sizes.tint = s.color[.Color], s.tint[.Color]
	for p in Colors.Border_Top_Color ..= Colors.Border_Left_Color {
		s.color[p], s.tint[p] = s.color[.Color], s.tint[.Color]
	}
	for i in 0 ..< PROPERTIES {
		if c.winners[i] != nil && i != size_at && i != family_at && i != weight_at && i != adjust_at && i != axes_at && i != line_at && i != color_at && i != zoom_at && !animation_is(Property(i)) && !transition_is(Property(i)) {
			apply(c, s, from, i, &sizes)
		}
	}
	transitions_take(c, s, from, &sizes)
	white_settle(s)
	custom_note(c, s)
	for side in Side { // https://www.w3.org/TR/css-backgrounds-3/#border-width
		style := s.word[Words(int(Words.Border_Top_Style) + int(side))]
		if style == .None || style == .Hidden {
			s.length[Lengths(int(Lengths.Border_Top_Width) + int(side))] = {}
		}
	}
	// What can be moved on one axis can be on the other one. https://www.w3.org/TR/css-overflow-3/#overflow-control
	scrolls :: proc "contextless" (w: Word) -> bool {
		return w != .Visible && w != .Clip
	}
	if x, y := &s.word[.Overflow_X], &s.word[.Overflow_Y]; scrolls(x^) != scrolls(y^) {
		other := y if scrolls(x^) else x
		other^ = .Auto if other^ == .Visible else .Hidden
	}
	// The flex containers of long ago, which are still the way to say how many lines are shown
	// https://www.w3.org/TR/css-overflow-4/#webkit-line-clamp
	if display := s.word[.Display]; display == .Webkit_Box || display == .Webkit_Inline_Box {
		is_upright := s.word[.Box_Orient] == .Vertical || s.word[.Box_Orient] == .Block_Axis
		if s.continues != .Normal && is_upright {
			s.clamps = true
			s.word[.Display] = .Flow_Root if display == .Webkit_Box else .Inline_Block
		} else {
			s.word[.Display] = .Flex if display == .Webkit_Box else .Inline_Flex
			s.word[.Flex_Direction] = .Column if is_upright else .Row
			s.word[.Flex_Wrap] = .Nowrap // that is not for the older kind
		}
	} else {
		s.clamps = s.continues == .Collapse || s.continues == .Discard
	}
	// https://www.w3.org/TR/css-display-3/#transformations
	if s.word[.Float] != .None || s.word[.Position] == .Absolute || s.word[.Position] == .Fixed || (id != 0 && id == c.d.html) {
		if s.word[.Position] == .Absolute || s.word[.Position] == .Fixed {
			s.word[.Float] = .None
		}
		blockify(s)
	}
	#partial switch from.word[.Display] {
	case .Flex, .Inline_Flex, .Grid, .Inline_Grid, .Grid_Lanes, .Inline_Grid_Lanes:
		blockify(s)
		s.word[.Float] = .None
	}
	ruby_settle(s, from)
	emphasis_settle(c, s)
	s.look.color = s.look.color if s.look.has_color else s.color[.Color]
	s.look.offset, s.look.size = s.under, s.size
	if s.under == UNDER_AUTO {
		s.look.is_auto += {.Offset}
	}
	if s.word[.Display] != .Inline && s.word[.Display] != .Contents { // https://www.w3.org/TR/css-text-decor-3/#decorating-box
		s.root_size = s.size
	}
	s.look.lines = s.decoration
	if s.word[.Display] == .Contents { // there is no box that could have some
		s.look.lines, s.decoration = {}, {}
	}
	if takes_lines(s) && s.ruby != .Note && s.ruby != .Notes { // nor under what stands over a text
		lines_take(c, s, above)
	}
	s.opacity = clamp(s.opacity, 0, 1)
	if r := rare_of(c, s); id != 0 && s.rare != 0 && r.contains != .None {
		r.container = container_of(c, id)
	}
}

// A line under a text goes under all that is in it, but not under what floats, is positioned or stands in a line as a box.
// https://www.w3.org/TR/css-text-decor-3/#line-decoration
@(private)
takes_lines :: proc "contextless" (s: ^Style) -> bool {
	#partial switch s.word[.Display] {
	case .Contents: return true
	case .Inline_Block, .Inline_Table, .Inline_Flex, .Inline_Grid, .Inline_Grid_Lanes: return false
	}
	return s.word[.Float] == .None && s.word[.Position] != .Absolute && s.word[.Position] != .Fixed
}

// Adds the lines of what is around it
@(private)
lines_take :: proc "contextless" (c: ^Sheets, s: ^Style, above: u32) {
	from := &c.styles[above]
	s.lined = above if from.look.lines != {} else from.lined
	s.decoration += from.decoration
}

@(private)
blockify :: proc "contextless" (s: ^Style) {
	#partial switch s.word[.Display] {
	case .Inline, .Inline_Block, .Inline_Flex, .Inline_Grid, .Inline_Grid_Lanes, .Inline_Table, .Ruby, .Ruby_Base, .Ruby_Text,
	     .Ruby_Base_Container, .Ruby_Text_Container: s.was_inline = true
	}
	#partial switch s.word[.Display] {
	case .Inline, .Inline_Block, .Table_Cell, .Table_Row, .Table_Row_Group, .Table_Header_Group, .Table_Footer_Group,
	     .Table_Caption, .Table_Column, .Table_Column_Group, .Ruby_Base, .Ruby_Text, .Ruby_Base_Container, .Ruby_Text_Container: s.word[.Display] = .Block
	case .Ruby:         s.word[.Display] = .Block_Ruby
	case .Inline_Flex:  s.word[.Display] = .Flex
	case .Inline_Grid:  s.word[.Display] = .Grid
	case .Inline_Grid_Lanes: s.word[.Display] = .Grid_Lanes
	case .Inline_Table: s.word[.Display] = .Table
	}
}

// Notes what a box is in a ruby, and lets what would be a block in one stand in its lines.
// https://www.w3.org/TR/css-ruby-1/#anon-gen-inlinize https://www.w3.org/TR/css-display-3/#inlinify
@(private)
ruby_settle :: proc "contextless" (s, from: ^Style) {
	display := &s.word[.Display]
	within := from.ruby != .None || from.in_ruby
	if within && s.word[.Float] == .None && s.word[.Position] != .Absolute && s.word[.Position] != .Fixed {
		#partial switch display^ {
		case .Block, .Flow_Root, .List_Item: display^ = .Inline_Block
		case .Flex:       display^ = .Inline_Flex
		case .Grid:       display^ = .Inline_Grid
		case .Grid_Lanes: display^ = .Inline_Grid_Lanes
		case .Table:      display^ = .Inline_Table
		case .Block_Ruby: display^ = .Ruby
		}
	}
	s.ruby = .None
	#partial switch display^ {
	case .Ruby, .Block_Ruby:   s.ruby = .Ruby
	case .Ruby_Base:           s.ruby = .Base
	case .Ruby_Text:           s.ruby = .Note
	case .Ruby_Base_Container: s.ruby = .Bases
	case .Ruby_Text_Container: s.ruby = .Notes
	}
	if s.ruby != .None {
		display^ = .Block if display^ == .Block_Ruby else .Inline
	}
	s.in_ruby = within && (display^ == .Inline || display^ == .Contents)
}

// The word for `display` as the page would say it
@(private)
display_of :: proc "contextless" (s: ^Style) -> Word {
	switch s.ruby {
	case .None:
	case .Ruby:  return .Ruby if s.word[.Display] == .Inline else .Block_Ruby
	case .Base:  return .Ruby_Base
	case .Note:  return .Ruby_Text
	case .Bases: return .Ruby_Base_Container
	case .Notes: return .Ruby_Text_Container
	}
	return s.word[.Display]
}

// The height of a line, as far as a length needs it
line_of :: proc "contextless" (s: ^Style) -> f32 {
	return s.line if s.line_factor == 0 else s.line_factor * s.size if s.line_factor > 0 else s.size * 1.15
}

// The same for Sizes.line, where the font is only asked if a value needs it
@(private)
line_for :: proc "contextless" (s: ^Style) -> f32 {
	return -s.size if s.line_factor == LINE_NORMAL else line_of(s)
}

@(private)
apply :: proc "contextless" (c: ^Sheets, s, from: ^Style, at: int, sizes: ^Sizes) {
	d := c.winners[at]
	if d == nil {
		return
	}
	if d.kind == .Raw {
		d = expand(c, d, Property(at), sizes)
	}
	kind := d.kind if d != nil else .Unset // https://www.w3.org/TR/css-variables-1/#invalid-variables
	inherited := false
	switch {
	case at < P_WORDS:  inherited = Lengths(at) in LENGTHS_INHERITED
	case at < P_COLORS: inherited = Words(at - P_WORDS) in WORDS_INHERITED
	case at < P_OTHERS: inherited = Colors(at - P_COLORS) == .Color
	case:
		#partial switch Others(at - P_OTHERS) {
		case .Font_Size, .Font_Weight, .Font_Width, .Font_Family, .Line_Height, .Quotes, .Underline_Offset, .Skip_Ink, .Skip_Spaces, .Text_Shadow, .Emphasis_Style, .Emphasis_Color, .Emphasis_Position, .Orphans, .Widows, .Font_Ligatures, .Font_Size_Adjust, .Font_Variation: inherited = true
		}
	}
	if kind == .Unset {
		kind = .Inherit if inherited else .Initial
	}
	if kind == .Inherit || kind == .Initial {
		source := from if kind == .Inherit else &c.styles[0]
		by := s.zoom / source.zoom // so much larger is all of it here
		switch {
		case at < P_WORDS:
			s.length[Lengths(at)] = len_grown(source.length[Lengths(at)], by)
			if in_four(.Radius_Top_Left, Property(at)) {
				i := at - int(Lengths.Radius_Top_Left)
				radius_down_put(c, s, i, len_grown(radius_down(c, source, i), by))
			}
			ground_list_put(c, s, Property(at), rare_of(c, source).ground_places)
		case at < P_COLORS:
			s.word[Words(at - P_WORDS)] = source.word[Words(at - P_WORDS)]
			if Words(at - P_WORDS) == .Font_Style {
				s.lean = source.lean
			}
			ground_list_put(c, s, Property(at), rare_of(c, source).ground_repeats)
		case at < P_OTHERS:
			color := Colors(at - P_COLORS)
			s.color[color], s.tint[color] = source.color[color], source.tint[color]
		case: other_copy(c, s, source, Others(at - P_OTHERS), by)
		}
		return
	}
	switch {
	case at < P_WORDS:
		l := &s.length[Lengths(at)]
		if d.kind == .Word {
			#partial switch d.word {
			case .Min_Content: l^ = {kind = .Min_Content}
			case .Max_Content, .Content: l^ = {kind = .Max_Content}
			case .Fit_Content: l^ = {kind = .Fit_Content}
			case .Stretch, .Webkit_Fill_Available: l^ = {part = 10000, kind = .Stretch}
			case .None, .Infinite: l^ = {kind = .None}
			case .Normal:      l^ = {kind = .Normal}
			case:              l^ = {kind = .Auto}
			}
		} else if d.kind == .Calc_Size {
			calc_put(c, s, Lengths(at), d.span, sizes)
		} else if d.kind == .Anchored {
			anchored_put(c, s, Lengths(at), d.span, sizes)
		} else if d.kind == .Number && Lengths(at) == .Tab_Size {
			l^ = {px = d.number, kind = .Spaces}
		} else {
			l^ = length_make(c, d, sizes)
			#partial switch d.word { // see size_read
			case .Stretch:     l.kind = .Stretch_To
			case .Fit_Content: l.kind = .Fit_To
			}
			ground_list_put(c, s, Property(at), d.more)
			if in_four(.Radius_Top_Left, Property(at)) {
				down := l^
				pieces: [PIECES_MOST]Piece
				if d.more.count > 0 {
					if count, ok := pieces_read(c, int(d.more.at), int(d.more.at + d.more.count), sizes, &pieces); ok && count == 1 && length_fits(Lengths(at), &pieces[0].d) {
						down = length_make(c, &pieces[0].d, sizes)
					}
				}
				radius_down_put(c, s, at - int(Lengths.Radius_Top_Left), down)
			}
		}
	case at < P_COLORS:
		s.word[Words(at - P_WORDS)] = d.word
		if Words(at - P_WORDS) == .Font_Style {
			s.lean = d.number
		}
		ground_list_put(c, s, Property(at), d.more)
	case at < P_OTHERS:
		color := Colors(at - P_COLORS)
		if d.kind == .Color {
			s.color[color], s.tint[color] = d.color, tint_keep(c, d, sizes)
		} else {
			current := from if color == .Color else s
			s.color[color], s.tint[color] = current.color[.Color], current.tint[.Color]
		}
	case:
		other_apply(c, s, from, Others(at - P_OTHERS), d, sizes)
	}
}

// A length whose percentage is of the size of the font
@(private)
part_of_font :: proc "contextless" (c: ^Sheets, s: ^Style, d: ^Decl, sizes: ^Sizes) -> f32 {
	return s.size * d.number / 100 + transmute(f32)d.color if d.kind == .Percent else in_pixels(c, d.number, d.unit, sizes)
}

@(private)
length_make :: proc "contextless" (c: ^Sheets, d: ^Decl, sizes: ^Sizes) -> Len {
	if d.kind == .Percent {
		return {px = transmute(f32)d.color, part = i16(clamp(d.number * 100, -32000, 32000))}
	}
	return {px = in_pixels(c, d.number, d.unit, sizes)}
}

// How far a round corner reaches down, from the upper left one on. How far it reaches across is in Style.length.
radius_down :: proc "contextless" (c: ^Sheets, s: ^Style, i: int) -> Len {
	if r := rare_of(c, s); i in r.has_down {
		return r.radii_down[i]
	}
	return s.length[Lengths(int(Lengths.Radius_Top_Left) + i)]
}

@(private = "file")
radius_down_put :: proc "contextless" (c: ^Sheets, s: ^Style, i: int, down: Len) {
	is_own := down != s.length[Lengths(int(Lengths.Radius_Top_Left) + i)]
	if !is_own && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.radii_down[i] = down
		r.has_down = r.has_down + {i} if is_own else r.has_down - {i}
	}
}

// Where a property is that few have
@(private)
rare_text :: proc "contextless" (r: ^Rare, p: Others) -> ^Span {
	#partial switch p {
	case .Grid_Columns:      return &r.columns
	case .Grid_Rows:         return &r.rows
	case .Grid_Auto_Columns: return &r.auto_columns
	case .Grid_Auto_Rows:    return &r.auto_rows
	case .Grid_Areas:        return &r.areas
	case .Background_Size:   return &r.ground_size
	case .Mask:              return &r.mask
	case .Mask_Size:         return &r.mask_size
	case .Mask_Position:     return &r.mask_at
	case .Mask_Repeat:       return &r.mask_repeat
	case .Fill:              return &r.fill
	case .Stroke:            return &r.stroke
	case .Stroke_Width:      return &r.stroke_width
	case .Transform:         return &r.transform
	case .Translate:         return &r.translate
	case .Rotate:            return &r.rotate
	case .Scale:             return &r.scale
	case .Transform_Origin:  return &r.origin
	case .Perspective_Origin: return &r.view_at
	case .Offset_Path:       return &r.offset_path
	case .Offset_Distance:   return &r.offset_distance
	case .Offset_Position:   return &r.offset_position
	case .Offset_Anchor:     return &r.offset_anchor
	case .Offset_Rotate:     return &r.offset_rotate
	case .Box_Shadow:        return &r.shadow
	case .Object_Fit:        return &r.fit
	case .Object_Position:   return &r.fit_at
	case .Background_Origin: return &r.ground_origin
	case .Background_Clip:   return &r.ground_clip
	case .Container_Name:    return &r.container_name
	case .Counter_Reset:     return &r.counter_reset
	case .Counter_Increment: return &r.counter_increment
	case .Counter_Set:       return &r.counter_set
	case .Anchor_Name:       return &r.anchor_name
	case .Position_Anchor:   return &r.position_anchor
	case .Position_Area:     return &r.area
	case .Position_Try_Fallbacks: return &r.fallbacks
	case .Position_Try_Order: return &r.try_order
	case .Block_Ellipsis:    return &r.block_ellipsis
	case .Filter:            return &r.filter
	case .Backdrop_Filter:   return &r.backdrop_filter
	case .Mix_Blend_Mode:    return &r.blend
	case .Will_Change:       return &r.will_change
	case .View_Transition_Name: return &r.view_name
	case .Shape_Outside:     return &r.shape
	case .Clip_Path:         return &r.clip
	case .Corner_Top_Left, .Corner_Top_Right, .Corner_Bottom_Right, .Corner_Bottom_Left: return &r.corners[int(p) - int(Others.Corner_Top_Left)]
	case .Border_Shape:      return &r.border_shape
	case .Border_Image_Source, .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Border_Image_Repeat:
		return &r.border_image[int(p) - int(Others.Border_Image_Source)]
	case .Mask_Border_Source, .Mask_Border_Slice, .Mask_Border_Width, .Mask_Border_Outset, .Mask_Border_Repeat, .Mask_Border_Mode:
		return &r.mask_border[int(p) - int(Others.Mask_Border_Source)]
	}
	return &r.lines[int(p) - int(Others.Column_Start)]
}

// The rare properties of a style, for writing
@(private)
rare_make :: proc "contextless" (c: ^Sheets, s: ^Style) -> (r: ^Rare, ok: bool) {
	if s.rare == 0 {
		if c.rare_count >= len(c.rares) {
			c.cut = true
			return
		}
		s.rare = u32(c.rare_count)
		c.rare_count += 1
		c.rares[s.rare] = {}
	}
	return &c.rares[s.rare], true
}

@(private)
rare_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Others, text: Span) {
	if text.count == 0 && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		rare_text(r, p)^ = text
	}
}

@(private)
contain_put :: proc "contextless" (c: ^Sheets, s: ^Style, contains: Contain) {
	if contains == .None && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.contains = contains
	}
}

// https://www.w3.org/TR/css-values-4/#snap-a-length-as-a-border-width
@(private)
line_width :: proc "contextless" (w: f32) -> f32 {
	return w if w <= 0 else max(f32(int(min(w, 1e6))), 1)
}

// Only an outline that can be seen is kept.
@(private)
outline_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Others, d: ^Decl, sizes: ^Sizes) {
	if s.rare == 0 && (p != .Outline_Style || d.word == .None) {
		return
	}
	r, ok := rare_make(c, s)
	if !ok {
		return
	}
	#partial switch p {
	case .Outline_Style:  r.outline = {width = 3 * c.zoom * s.zoom, color = s.color[.Color], style = d.word}
	case .Outline_Width:  r.outline.width = max(in_pixels(c, d.number, d.unit, sizes), 0)
	case .Outline_Offset: r.outline.offset = in_pixels(c, d.number, d.unit, sizes)
	case .Outline_Color:  r.outline.color = d.color if d.kind == .Color else s.color[.Color]
	}
}

@(private)
ratio_put :: proc "contextless" (c: ^Sheets, s: ^Style, ratio: f32, auto: bool) {
	if ratio == 0 && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.ratio, r.ratio_auto = ratio, b32(auto)
	}
}

@(private)
clip_margin_put :: proc "contextless" (c: ^Sheets, s: ^Style, margin: Clip_Margin) {
	if margin == {} && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.clip_margin = margin
	}
}

@(private)
shape_margin_put :: proc "contextless" (c: ^Sheets, s: ^Style, margin: Len) {
	if margin == {} && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.shape_margin = margin
	}
}

@(private)
SKIPS_INK :: bit_set[Line_Skip; u8]{.Ink, .Ideographs}

@(private)
line_inset_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Others, inset: Len) {
	if inset == {} && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.line_inset[int(p == .Line_Inset_End)] = inset
		c.has_insets |= inset != {}
	}
}

@(private)
shape_threshold_put :: proc "contextless" (c: ^Sheets, s: ^Style, threshold: f32) {
	if threshold == 0 && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.shape_threshold = threshold
	}
}

@(private)
perspective_put :: proc "contextless" (c: ^Sheets, s: ^Style, away: f32, has_view: bool) {
	if !has_view && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.perspective, r.has_view = away, b32(has_view)
	}
}

@(private)
flex_lines_put :: proc "contextless" (c: ^Sheets, s: ^Style, lines: u32) {
	if lines <= 1 && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.flex_lines = lines
	}
}

@(private)
columns_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Others, value: f32) {
	if value == 0 && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		#partial switch p {
		case .Columns_Width:  r.column_width = value
		case .Columns_Count:  r.column_count = u16(value)
		case .Columns_Height: r.column_height = value
		}
	}
}

@(private)
keeps_put :: proc "contextless" (c: ^Sheets, s: ^Style, keeps: Keeps) {
	if keeps == {} && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.keeps = keeps
	}
}

@(private)
seen_put :: proc "contextless" (c: ^Sheets, s: ^Style, seen: Seen) {
	if seen == .Visible && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.seen = seen
	}
}

@(private)
intrinsic_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Others, value: Intrinsic) {
	if value == {} && s.rare == 0 {
		return
	}
	if r, ok := rare_make(c, s); ok {
		r.intrinsic[int(p == .Intrinsic_Height)] = value
	}
}

@(private)
other_copy :: proc "contextless" (c: ^Sheets, s, from: ^Style, p: Others, by: f32) {
	switch p {
	case .Zoom:        s.own_zoom = from.own_zoom
	case .Font_Size:   s.size = from.size * by
	case .Font_Weight: s.weight = from.weight
	case .Font_Width:  s.wide = from.wide
	case .Font_Family: s.family, s.own = from.family, from.own
	case .Line_Height: s.line, s.line_factor = from.line * by, from.line_factor
	case .Flex_Grow:   s.grow = from.grow
	case .Flex_Shrink: s.shrink = from.shrink
	case .Flex_Line_Count: flex_lines_put(c, s, rare_of(c, from).flex_lines)
	case .Order:       s.order = from.order
	case .Opacity:     s.opacity = from.opacity
	case .Z_Index:     s.z, s.z_auto = from.z, from.z_auto
	case .Decoration:  s.decoration = from.look.lines
	case .Decoration_Color: s.look.color, s.look.has_color = from.look.color, from.look.has_color
	case .Decoration_Style: s.look.style = from.look.style
	case .Decoration_Thickness:
		s.look.thick = from.look.thick * by
		s.look.is_auto = from.look.is_auto & {.Thick}
	case .Underline_Offset: s.under = under_grown(from.under, by)
	case .Line_Inset_Start, .Line_Inset_End: line_inset_put(c, s, p, len_grown(rare_of(c, from).line_inset[int(p == .Line_Inset_End)], by))
	case .Skip_Ink:    s.skips = (s.skips - SKIPS_INK) + (from.skips & SKIPS_INK)
	case .Skip_Spaces: s.skips = (s.skips & SKIPS_INK) + (from.skips - SKIPS_INK)
	case .Text_Shadow: s.text_shadow = from.text_shadow
	case .Emphasis_Style, .Emphasis_Color, .Emphasis_Position: emphasis_copy(s, from, p)
	case .Font_Ligatures: s.ligatures = from.ligatures
	case .Font_Size_Adjust: s.adjust = from.adjust
	case .Font_Variation: s.axes = from.axes
	case .Background_Image: s.picture = from.picture
	case .Content:     s.content = from.content
	case .Quotes:      s.quotes = from.quotes
	case .Animation_Name, .Animation_Duration, .Animation_Delay, .Animation_Count, .Animation_Direction, .Animation_Fill, .Animation_Timing, .Animation_Compose, .Animation_Play, // see animate.odin
	     .Transition_Property, .Transition_Duration, .Transition_Delay, .Transition_Timing, .Transition_Behavior: // see transition.odin
	case .Max_Lines:   s.max_lines, s.max_auto = from.max_lines, from.max_auto
	case .Continue:    s.continues = from.continues
	case .Block_Ellipsis:
		s.dots = from.dots
		rare_put(c, s, p, rare_of(c, from).block_ellipsis)
	case .Outline_Style, .Outline_Width, .Outline_Offset, .Outline_Color:
		o := rare_of(c, from).outline if from.rare != 0 else {width = 3 * c.zoom * from.zoom, color = s.color[.Color]}
		o.width, o.offset = o.width * by, o.offset * by
		if s.rare == 0 && (p != .Outline_Style || o.style == .None) {
			break
		}
		if r, ok := rare_make(c, s); ok {
			#partial switch p {
			case .Outline_Style:  r.outline = {3 * c.zoom * s.zoom, 0, s.color[.Color], o.style}
			case .Outline_Width:  r.outline.width = o.width
			case .Outline_Offset: r.outline.offset = o.offset
			case .Outline_Color:  r.outline.color = o.color
			}
		}
	case .Container_Type: contain_put(c, s, rare_of(c, from).contains)
	case .Columns_Width: columns_put(c, s, p, rare_of(c, from).column_width * by)
	case .Columns_Count: columns_put(c, s, p, f32(rare_of(c, from).column_count))
	case .Columns_Height: columns_put(c, s, p, rare_of(c, from).column_height * by)
	case .Orphans:       s.orphans = from.orphans
	case .Widows:        s.widows = from.widows
	case .Contain:       keeps_put(c, s, rare_of(c, from).keeps)
	case .Content_Visibility: seen_put(c, s, rare_of(c, from).seen)
	case .Intrinsic_Width, .Intrinsic_Height:
		value := rare_of(c, from).intrinsic[int(p == .Intrinsic_Height)]
		value.size *= by
		intrinsic_put(c, s, p, value)
	case .Rule_Style, .Rule_Width, .Rule_Color, .Row_Rule_Style, .Row_Rule_Width, .Row_Rule_Color,
	     .Column_Inset_Cap_Start, .Column_Inset_Cap_End, .Column_Inset_Junction_Start, .Column_Inset_Junction_End,
	     .Row_Inset_Cap_Start, .Row_Inset_Cap_End, .Row_Inset_Junction_Start, .Row_Inset_Junction_End: gap_copy(c, s, from, p, by)
	case .Aspect_Ratio: ratio_put(c, s, rare_of(c, from).ratio, bool(rare_of(c, from).ratio_auto))
	case .Clip_Margin:
		margin := rare_of(c, from).clip_margin
		clip_margin_put(c, s, {margin.box, margin.out * by})
	case .Shape_Margin: shape_margin_put(c, s, len_grown(rare_of(c, from).shape_margin, by))
	case .Shape_Threshold: shape_threshold_put(c, s, rare_of(c, from).shape_threshold)
	case .Perspective: perspective_put(c, s, rare_of(c, from).perspective * by, bool(rare_of(c, from).has_view))
	case .Box_Shadow:
		s.shadowed = from.shadowed
		rare_put(c, s, p, rare_of(c, from).shadow)
	case .Mask:
		s.masked = from.masked
		rare_put(c, s, p, rare_of(c, from).mask)
	case .Clip_Path:
		s.clips = from.clips
		rare_put(c, s, p, rare_of(c, from).clip)
	case .Position_Area, .Position_Try_Fallbacks: // these can have an area that goes by an anchor
		text := rare_text(rare_of(c, from), p)^
		c.has_anchored ||= text.count > 0
		rare_put(c, s, p, text)
	case .Grid_Columns, .Grid_Rows, .Grid_Auto_Columns, .Grid_Auto_Rows, .Grid_Areas, .Column_Start, .Column_End, .Row_Start, .Row_End,
	     .Background_Size, .Mask_Size, .Mask_Position, .Mask_Repeat, .Fill, .Stroke, .Stroke_Width,
	     .Transform, .Translate, .Rotate, .Scale, .Transform_Origin, .Perspective_Origin, .Object_Fit, .Object_Position, .Background_Origin, .Background_Clip,
	     .Offset_Path, .Offset_Distance, .Offset_Position, .Offset_Anchor, .Offset_Rotate,
	     .Counter_Reset, .Counter_Increment, .Counter_Set, .Container_Name,
	     .Anchor_Name, .Position_Anchor, .Position_Try_Order, .Filter, .Backdrop_Filter, .Mix_Blend_Mode, .Will_Change, .View_Transition_Name, .Shape_Outside,
	     .Corner_Top_Left, .Corner_Top_Right, .Corner_Bottom_Right, .Corner_Bottom_Left, .Border_Shape,
	     .Border_Image_Source, .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Border_Image_Repeat,
	     .Mask_Border_Source, .Mask_Border_Slice, .Mask_Border_Width, .Mask_Border_Outset, .Mask_Border_Repeat, .Mask_Border_Mode:
		rare_put(c, s, p, rare_text(rare_of(c, from), p)^)
	}
}

@(private)
other_apply :: proc "contextless" (c: ^Sheets, s, from: ^Style, p: Others, d: ^Decl, sizes: ^Sizes) {
	switch p {
	case .Font_Size: // https://www.w3.org/TR/css-fonts-4/#font-size-prop
		#partial switch d.kind {
		case .Word:
			#partial switch d.word {
			case .Smaller:   s.size = from.size * s.own_zoom / 1.2
			case .Larger:    s.size = from.size * s.own_zoom * 1.2
			case .Xx_Small:  s.size = 9 * c.zoom * s.zoom
			case .X_Small:   s.size = 10 * c.zoom * s.zoom
			case .Small:     s.size = 13 * c.zoom * s.zoom
			case .Medium:    s.size = 16 * c.zoom * s.zoom
			case .Large:     s.size = 18 * c.zoom * s.zoom
			case .X_Large:   s.size = 24 * c.zoom * s.zoom
			case .Xx_Large:  s.size = 32 * c.zoom * s.zoom
			case .Xxx_Large: s.size = 48 * c.zoom * s.zoom
			}
		case .Percent: s.size = from.size * s.own_zoom * d.number / 100 + transmute(f32)d.color
		case .Length:  s.size = in_pixels(c, d.number, d.unit, sizes)
		}
		s.size = clamp(s.size, 0, 400) // our choice
	case .Zoom: s.own_zoom = d.number if d.number > 0 else 1
	case .Font_Weight: // https://www.w3.org/TR/css-fonts-4/#relative-weights
		if d.kind == .Word {
			w := from.weight
			if d.word == .Bolder {
				s.weight = 400 if w < 350 else 700 if w < 550 else 900
			} else {
				s.weight = 100 if w < 550 else 400 if w < 750 else 700
			}
		} else {
			s.weight = u16(d.number)
		}
	case .Font_Width:  s.wide = d.number
	case .Font_Family:
		s.family = from.family if d.number == FAMILY_AROUND else Family(clamp(int(d.number), 0, len(Family) - 1))
		s.own = {rule = u8(d.color), behind = s.family if d.number == FAMILY_AROUND else Family(d.color >> 8)}
	case .Line_Height:
		s.line, s.line_factor = 0, 0
		#partial switch d.kind {
		case .Number:  s.line_factor = d.number
		case .Percent: s.line = s.size * d.number / 100 + transmute(f32)d.color
		case .Length:  s.line = in_pixels(c, d.number, d.unit, sizes)
		}
	case .Flex_Grow:   s.grow = d.number
	case .Flex_Shrink: s.shrink = d.number
	case .Flex_Line_Count: flex_lines_put(c, s, u32(clamp(d.number, 1, 32000) + 0.5))
	case .Order:       s.order = i16(clamp(d.number, -32000, 32000))
	case .Opacity:     s.opacity = d.number
	case .Z_Index:     s.z, s.z_auto = i16(clamp(d.number, -32000, 32000)), d.kind == .Word
	case .Decoration:  s.decoration = transmute(bit_set[Decoration; u8])u8(d.number)
	case .Decoration_Color: s.look.color, s.look.has_color = d.color, d.kind == .Color
	case .Decoration_Style: s.look.style = line_style_of(d.word) or_else .Solid
	case .Decoration_Thickness:
		s.look.is_auto = {.Thick} if d.kind == .Word else {}
		s.look.thick = clamp(part_of_font(c, s, d, sizes), 0, 200) // our choice
	case .Underline_Offset: s.under = UNDER_AUTO if d.kind == .Word else clamp(part_of_font(c, s, d, sizes), -1000, 1000) // our choice
	case .Line_Inset_Start, .Line_Inset_End: line_inset_put(c, s, p, {kind = .Auto} if d.kind == .Word else length_make(c, d, sizes))
	case .Skip_Ink:    s.skips = s.skips - SKIPS_INK + transmute(bit_set[Line_Skip; u8])u8(d.number)
	case .Skip_Spaces: s.skips = (s.skips & SKIPS_INK) + transmute(bit_set[Line_Skip; u8])u8(d.number)
	case .Background_Image: s.picture = d.span
	case .Text_Shadow: s.text_shadow = d.span
	case .Emphasis_Style, .Emphasis_Color, .Emphasis_Position: emphasis_put(s, p, d)
	case .Font_Ligatures: s.ligatures = transmute(Ligatures)u8(d.number)
	case .Font_Size_Adjust: s.adjust = adjust_of(d)
	case .Font_Variation: s.axes = axes_of(c, d, sizes)
	case .Outline_Style, .Outline_Width, .Outline_Offset, .Outline_Color: outline_put(c, s, p, d, sizes)
	case .Rule_Style, .Rule_Width, .Rule_Color, .Row_Rule_Style, .Row_Rule_Width, .Row_Rule_Color,
	     .Column_Inset_Cap_Start, .Column_Inset_Cap_End, .Column_Inset_Junction_Start, .Column_Inset_Junction_End,
	     .Row_Inset_Cap_Start, .Row_Inset_Cap_End, .Row_Inset_Junction_Start, .Row_Inset_Junction_End: gap_put(c, s, p, d, sizes)
	case .Container_Type: contain_put(c, s, Contain(clamp(int(d.number), 0, len(Contain) - 1)))
	case .Columns_Width, .Columns_Height: columns_put(c, s, p, 0 if d.kind == .Word else max(in_pixels(c, d.number, d.unit, sizes), 0.0001)) // 0 is none
	case .Columns_Count: columns_put(c, s, p, 0 if d.kind == .Word else clamp(d.number, 1, COLUMNS_MOST))
	case .Orphans: s.orphans = u8(clamp(d.number, 1, 255))
	case .Widows:  s.widows = u8(clamp(d.number, 1, 255))
	case .Contain: keeps_put(c, s, transmute(Keeps)u8(d.number))
	case .Content_Visibility: seen_put(c, s, .Auto if d.word == .Auto else .Hidden if d.word == .Hidden else .Visible)
	case .Intrinsic_Width, .Intrinsic_Height:
		known := d.kind == .Length
		intrinsic_put(c, s, p, {max(in_pixels(c, d.number, d.unit, sizes), 0) if known else 0, b16(known), b16(d.color != 0)})
	case .Aspect_Ratio: ratio_put(c, s, d.number, d.word == .Auto)
	case .Clip_Margin: clip_margin_put(c, s, {Word(d.color), in_pixels(c, d.number, d.unit, sizes)} if d.kind == .Length else {})
	case .Shape_Margin: shape_margin_put(c, s, length_make(c, d, sizes))
	case .Shape_Threshold: shape_threshold_put(c, s, d.number)
	case .Perspective: perspective_put(c, s, max(in_pixels(c, d.number, d.unit, sizes), 0) if d.kind == .Length else 0, d.kind == .Length)
	case .Box_Shadow:
		s.shadowed = d.span.count > 0
		rare_put(c, s, p, d.span)
	case .Mask:
		s.masked = d.span.count > 0
		rare_put(c, s, p, d.span)
	case .Clip_Path:
		s.clips = clips_of(c, d.span)
		rare_put(c, s, p, d.span)
	case .Position_Area, .Position_Try_Fallbacks:
		c.has_anchored ||= d.span.count > 0
		rare_put(c, s, p, d.span)
	case .Grid_Columns, .Grid_Rows, .Grid_Auto_Columns, .Grid_Auto_Rows, .Grid_Areas, .Column_Start, .Column_End, .Row_Start, .Row_End,
	     .Background_Size, .Mask_Size, .Mask_Position, .Mask_Repeat, .Fill, .Stroke, .Stroke_Width,
	     .Transform, .Translate, .Rotate, .Scale, .Transform_Origin, .Perspective_Origin, .Object_Fit, .Object_Position, .Background_Origin, .Background_Clip,
	     .Offset_Path, .Offset_Distance, .Offset_Position, .Offset_Anchor, .Offset_Rotate,
	     .Counter_Reset, .Counter_Increment, .Counter_Set, .Container_Name,
	     .Anchor_Name, .Position_Anchor, .Position_Try_Order, .Filter, .Backdrop_Filter, .Mix_Blend_Mode, .Will_Change, .View_Transition_Name, .Shape_Outside,
	     .Corner_Top_Left, .Corner_Top_Right, .Corner_Bottom_Right, .Corner_Bottom_Left, .Border_Shape,
	     .Border_Image_Source, .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Border_Image_Repeat,
	     .Mask_Border_Source, .Mask_Border_Slice, .Mask_Border_Width, .Mask_Border_Outset, .Mask_Border_Repeat, .Mask_Border_Mode:
		rare_put(c, s, p, d.span)
	case .Quotes: s.quotes = quotes_keep(c, d.span)
	case .Animation_Name, .Animation_Duration, .Animation_Delay, .Animation_Count, .Animation_Direction, .Animation_Fill, .Animation_Timing, .Animation_Compose, .Animation_Play,
	     .Transition_Property, .Transition_Duration, .Transition_Delay, .Transition_Timing, .Transition_Behavior:
	case .Max_Lines: s.max_lines, s.max_auto = u8(clamp(d.number, 0, 255)), d.word == .Auto && d.number > 0
	case .Continue:  s.continues = Continue(clamp(int(d.number), 0, len(Continue) - 1))
	case .Block_Ellipsis:
		s.dots = .Text if d.kind == .Text else .Three if d.number > 0 else .None
		rare_put(c, s, p, d.span)
	case .Content:
		s.content = d.span
		if word := word_find(text_of(c, d.span)); word == .None || word == .Normal {
			s.content = NONE
		}
	}
}

// -- Variables: https://www.w3.org/TR/css-variables-1/#using-variables --

@(private)
VARS_MOST :: 24 // our choice: variables in variables
@(private)
ALL_VARS_MOST :: 1000 // our choice: of one value, as each level could double them
@(private)
FIND_STEPS_MOST :: 100_000_000 // our choice: declarations that are looked at for the variables of all elements
@(private)
TEXT_MOST :: 4096 // our choice: what a value can become through them

// Reads a value that needed the element. Returns nil if it is not valid then.
@(private)
expand :: proc "contextless" (c: ^Sheets, d: ^Decl, p: Property, sizes: ^Sizes) -> ^Decl {
	if c.expanded != d {
		c.expanded = d
		c.expanded_at, c.expanded_count = c.decl_count, 0
		at := c.used
		scope := c.styles[c.style_count - 1].scope
		c.replaced, c.has_taint = 0, false
		c.takes_attrs = d.short != .None || d.property != of_other(.Content)
		defer c.takes_attrs = false
		if replaced(c, d.span, scope, scope == c.own_scope, 0, at + TEXT_MOST) && c.used > at {
			from, to := at, c.used
			for from < to && html.is_space(c.bytes[from]) {
				from += 1
			}
			for to > from && html.is_space(c.bytes[to - 1]) {
				to -= 1
			}
			if !(c.has_taint && has_address(c, from, to)) && value_read(c, d.property, d.short, from, to, sizes) {
				c.expanded_count = c.decl_count - c.expanded_at
			}
			keeps := false
			for one in c.decls[c.expanded_at:][:c.expanded_count] {
				keeps |= (one.kind == .Text || one.kind == .Anchored || one.kind == .Calc_Size) && one.span.count > 0
			}
			if !keeps {
				c.used = at
			}
		} else {
			c.used = at
		}
	}
	for &one in c.decls[c.expanded_at:][:c.expanded_count] {
		if (turned(one.property) if d.flows && c.turns else one.property) == p {
			return &one
		}
	}
	return nil
}

// Adds a text with its variables replaced. For `is_own` see custom_find.
@(private)
replaced :: proc "contextless" (c: ^Sheets, s: Span, scope: u32, is_own: bool, depth, most: int) -> bool {
	c.replaced += 1
	if depth > VARS_MOST || c.replaced > ALL_VARS_MOST || s.count > TEXT_MOST { // or each element would read all of it
		return false
	}
	r := Reader{c, int(s.at), int(s.at + s.count)}
	from := r.at
	for {
		t := next(&r)
		if t.kind == .End {
			break
		}
		if t.kind == .Function && depth == 0 && c.takes_attrs && attr_is(text_of(c, t.text)) {
			piece_add(c, from, int(t.at), most) or_return
			attr_add(&r, scope, is_own, depth, most) or_return
			from = r.at
			continue
		}
		if t.kind != .Function || !is_replaced(text_of(c, t.text)) {
			continue
		}
		is_env := html.same(text_of(c, t.text), "env")
		piece_add(c, from, int(t.at), most) or_return
		if place, is_place := place_among(c, text_of(c, t.text)); is_place {
			if next_solid(&r).kind != .Close || !digits_add(c, place, most) {
				return false
			}
			from = r.at
			continue
		}
		name := next_solid(&r)
		comma := next_solid(&r)
		fall_from, fall_to := r.at, r.at
		if comma.kind == .Comma {
			block_skip(&r)
			fall_to = max(r.at - 1, fall_from)
		} else if comma.kind != .Close && comma.kind != .End {
			return false
		}
		from = r.at
		before := c.used
		if is_env && env_is(text_of(c, name.text)) {
			if c.used + 3 > min(most, len(c.bytes)) {
				return false
			}
			c.used += copy(c.bytes[c.used:], "0px")
			continue
		}
		c.has_taint ||= taint_is(c, text_of(c, name.text))
		// The variables in it are those of the element that it is from. https://www.w3.org/TR/css-variables-1/#substitute-a-var
		if value, at, ok := custom_find(c, text_of(c, name.text), scope, is_own); ok && !is_env && replaced(c, value, at, true, depth + 1, most) {
			continue
		}
		c.used = before
		if comma.kind != .Comma {
			return false
		}
		replaced(c, span(fall_from, fall_to), scope, is_own, depth + 1, most) or_return
	}
	return piece_add(c, from, r.end, most)
}

// The place of the element whose style is made among those beside it, or how many they are.
// https://www.w3.org/TR/css-values-5/#tree-counting
@(private = "file")
place_among :: proc "contextless" (c: ^Sheets, name: string) -> (place: int, ok: bool) {
	is_count := html.same(name, "sibling-count")
	if !is_count && !html.same(name, "sibling-index") {
		return
	}
	c.has_places = true
	place = 1
	for at := element_before(c, c.made_for); at != 0; at = element_before(c, at) {
		place += 1
	}
	if is_count {
		for at := element_after(c, c.made_for); at != 0; at = element_after(c, at) {
			place += 1
		}
	}
	return place, true
}

@(private = "file")
digits_add :: proc "contextless" (c: ^Sheets, number, most: int) -> bool {
	digits: [20]u8
	at := len(digits)
	for left := number; left > 0 || at == len(digits); left /= 10 {
		at -= 1
		digits[at] = '0' + u8(left % 10)
	}
	if c.used + len(digits) > min(most, len(c.bytes)) {
		return false
	}
	c.used += copy(c.bytes[c.used:], digits[at:])
	return true
}

// What a window can cover of a page. Here that is nothing, and nothing else is known.
// https://www.w3.org/TR/css-env-1/#safe-area-insets https://www.w3.org/TR/css-env-1/#env-function
@(private)
env_is :: proc "contextless" (name: string) -> bool {
	switch name {
	case "safe-area-inset-top", "safe-area-inset-right", "safe-area-inset-bottom", "safe-area-inset-left",
	     "safe-area-max-inset-top", "safe-area-max-inset-right", "safe-area-max-inset-bottom", "safe-area-max-inset-left": return true
	}
	return false
}

@(private)
piece_add :: proc "contextless" (c: ^Sheets, from, to, most: int) -> bool {
	if c.used + to - from + 1 > min(most, len(c.bytes)) {
		return false
	}
	c.used += copy(c.bytes[c.used:], c.bytes[from:to])
	return true
}

// `is_own`: the element whose style is made has set the variables of `scope` itself, and not one around it.
@(private)
custom_find :: proc "contextless" (c: ^Sheets, name: string, scope: u32, is_own: bool) -> (value: Span, at: u32, ok: bool) {
	registered := registered_find(c, name)
	hash := name_hash(name)
	search: for at = scope; at != 0; at = c.scopes[at].parent {
		if registered != nil && !registered.inherits && (at != scope || !is_own) {
			break
		}
		s := c.scopes[at]
		for i := int(s.first + s.count) - 1; i >= int(s.first); i -= 1 {
			one := &c.customs[i]
			c.find_left -= 1 + int(one.count)
			if c.find_left < 0 {
				return {}, 0, false
			}
			found := false
			if one.count > 0 {
				value, found = run_find(c, one, name, hash)
			} else if text_of(c, one.name) == name {
				value, found = one.value, true
			}
			if !found {
				continue
			}
			if html.same(text_of(c, value), "initial") {
				break search
			}
			return value, at, true
		}
	}
	// https://www.w3.org/TR/css-properties-values-api-1/#initial-value-descriptor
	if registered != nil && registered.has_initial {
		return registered.initial, 0, true
	}
	return {}, 0, false
}

@(private)
run_find :: proc "contextless" (c: ^Sheets, run: ^Custom, name: string, hash: u32) -> (value: Span, ok: bool) {
	for i := int(run.first + run.count) - 1; i >= int(run.first); i -= 1 {
		if d := &c.decls[i]; d.kind == .Custom && d.color == hash && d.important == run.important && text_of(c, d.span) == name {
			return d.more, true
		}
	}
	return
}

@(private)
name_hash :: proc "contextless" (name: string) -> u32 {
	return checksum.fnv32a(name)
}

// A style for a box that no element made. https://www.w3.org/TR/CSS22/visuren.html#anonymous-block-level
style_anonymous :: proc "contextless" (c: ^Sheets, above: u32, display: Word) -> u32 {
	made := style_add(c, above) or_else 0
	if made != 0 {
		c.styles[made].word[.Display] = display
		c.styles[made].ruby, c.styles[made].in_ruby = .None, false
		lines_take(c, &c.styles[made], above)
		for p in Lengths.Border_Top_Width ..= Lengths.Border_Left_Width {
			c.styles[made].length[p] = {}
		}
	}
	return made
}

// The style of the ::first-letter of an element where it stands in others that are in a line, such as a link: what it
// has from the element it has from those then. https://www.w3.org/TR/css-pseudo-4/#first-letter-tree
style_letter :: proc "contextless" (c: ^Sheets, owner, within: u32) -> u32 {
	letter := owner + u32(c.styles[owner].letter)
	if within == owner {
		return letter
	}
	made := style_add(c, within) or_else 0
	if made == 0 {
		return letter
	}
	from, to := &c.styles[letter], &c.styles[made]
	above, near := &c.styles[owner], to^
	to^ = from^
	if from.lean == above.lean && from.word[.Font_Style] == above.word[.Font_Style] {
		to.lean = near.lean
	}
	for p in LENGTHS_INHERITED {
		to.length[p] = near.length[p] if from.length[p] == above.length[p] else from.length[p]
	}
	for p in WORDS_INHERITED {
		to.word[p] = near.word[p] if from.word[p] == above.word[p] else from.word[p]
	}
	if from.color[.Color] == above.color[.Color] {
		for p in Colors.Border_Top_Color ..= Colors.Border_Left_Color {
			if from.color[p] == from.color[.Color] {
				to.color[p], to.tint[p] = near.color[.Color], near.tint[.Color]
			}
		}
		to.color[.Color], to.tint[.Color] = near.color[.Color], near.tint[.Color]
	}
	if from.size == above.size {
		to.size = near.size
	}
	if from.line == above.line && from.line_factor == above.line_factor {
		to.line, to.line_factor = near.line, near.line_factor
	}
	to.weight = near.weight if from.weight == above.weight else from.weight
	to.wide = near.wide if from.wide == above.wide else from.wide
	if from.family == above.family && from.own.rule == above.own.rule {
		to.family, to.own = near.family, near.own
	}
	to.adjust = near.adjust if from.adjust == above.adjust else from.adjust
	own_font_put(c, to)
	if from.word[.Float] == .None {
		lines_take(c, to, within)
	}
	return made
}

// The text of ::before or ::after of an element: its strings, counters and attributes, without pictures.
// https://www.w3.org/TR/css-lists-3/#content-property
content_read :: proc "contextless" (c: ^Sheets, s: ^Style, into: []u8, counters: ^Counters = nil, owner := Id(0)) -> (count: int) {
	r := Reader{c, int(s.content.at), int(s.content.at + s.content.count)}
	used := c.used
	for {
		t := next(&r)
		#partial switch t.kind {
		case .End:
			c.used = used
			return
		case .String: count += copy(into[count:], text_of(c, t.text))
		case .Function:
			if name := text_of(c, t.text); counter_function_is(name) {
				count += counter_show(c, counters, &r, len(name) == len("counters"), into[count:])
			} else if html.same(name, "attr") && owner != 0 {
				count += attr_show(c, owner, &r, into[count:])
			} else {
				block_skip(&r)
			}
		case .Delim:
			if t.char == '/' { // what follows is only for reading aloud
				r.at = r.end
			}
		case .Ident:
			if word := word_find(text_of(c, t.text)); counters != nil {
				#partial switch word {
				case .Open_Quote: count += copy(into[count:], quote_at(c, s, counters.quoted, false))
				case .Close_Quote: count += copy(into[count:], quote_at(c, s, counters.quoted - 1, true)) if counters.quoted > 0 else 0
				}
				#partial switch word {
				case .Open_Quote, .No_Open_Quote: counters.quoted += 1
				case .Close_Quote, .No_Close_Quote: counters.quoted = max(counters.quoted - 1, 0)
				}
			}
		}
	}
}

// The place of a list of marks in Sheets.quotes. If that is full, ours are used.
@(private)
quotes_keep :: proc "contextless" (c: ^Sheets, list: Span) -> u8 {
	#partial switch word_find(text_of(c, list)) {
	case .Auto: return 0
	case .None: return 1
	}
	for one, i in c.quotes[2:c.quotes_count] {
		if one == list {
			return u8(i + 2)
		}
	}
	if c.quotes_count == len(c.quotes) {
		return 0
	}
	c.quotes[c.quotes_count] = list
	c.quotes_count += 1
	return u8(c.quotes_count - 1)
}

// The mark that begins or ends a quote in `depth` others: https://www.w3.org/TR/css-content-3/#quotes-property. Ours are
// those of English.
@(private)
quote_at :: proc "contextless" (c: ^Sheets, s: ^Style, depth: int, closes: bool) -> string {
	if s.quotes == 0 {
		return ("\u201D" if closes else "\u201C") if depth == 0 else "\u2019" if closes else "\u2018"
	}
	list := c.quotes[s.quotes]
	r := Reader{c, int(list.at), int(list.at + list.count)}
	mark := ""
	for i := 0; i < 2 * (depth + 1); i += 1 {
		t := next_solid(&r)
		if t.kind != .String {
			break // deeper than the list, whose last ones are used then
		}
		if closes == (i % 2 == 1) {
			mark = text_of(c, t.text)
		}
	}
	return mark
}

// Behind the ( of attr(): the value of an attribute, or else what stands behind the comma.
// https://www.w3.org/TR/css-values-5/#attr-notation
@(private)
attr_show :: proc "contextless" (c: ^Sheets, owner: Id, r: ^Reader, into: []u8) -> int {
	c.shows_attrs = true
	from := r.at
	block_skip(r)
	inner := Reader{c, from, max(r.at - 1, from)}
	name := next_solid(&inner)
	if name.kind != .Ident {
		return 0
	}
	folded: [64]u8
	text := text_of(c, name.text)
	if len(text) > len(folded) {
		return 0
	}
	for i in 0 ..< len(text) {
		folded[i] = html.lower(text[i])
	}
	if value, ok := html.attr(c.d, owner, string(folded[:len(text)])); ok {
		return copy(into, value)
	}
	for {
		t := next_solid(&inner)
		if t.kind == .End {
			return 0
		}
		if t.kind == .Comma {
			t = next_solid(&inner)
			return copy(into, text_of(c, t.text)) if t.kind == .String else 0
		}
	}
}
