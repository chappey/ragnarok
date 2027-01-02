#+vet !unused-procedures
/*
Where everything on a page goes: from the tree and the styles of its elements to a list of what to draw. Services 63

CSS 2.2, of April 2016             https://www.w3.org/TR/CSS22/
Display 3, Box Model 3, Sizing 3   https://www.w3.org/TR/css-display-3/ https://www.w3.org/TR/css-box-3/ https://www.w3.org/TR/css-sizing-3/
Flexible Box Layout 1              https://www.w3.org/TR/css-flexbox-1/
Flexible Box Layout 2, for balance https://drafts.csswg.org/css-flexbox-2/
Grid Layout 1, of March 2025       https://www.w3.org/TR/css-grid-1/
Grid Layout 2, for subgrids        https://www.w3.org/TR/css-grid-2/
Anchor Positioning 1, in part      https://drafts.csswg.org/css-anchor-position-1/
Positioned Layout 3, Text 3        https://www.w3.org/TR/css-position-3/ https://www.w3.org/TR/css-text-3/
Sizing 4, for aspect-ratio         https://www.w3.org/TR/css-sizing-4/
Multi-column Layout 1              https://www.w3.org/TR/css-multicol-1/
Fragmentation 3                    https://www.w3.org/TR/css-break-3/
Shapes 1, for shape-outside        https://www.w3.org/TR/css-shapes-1/
Overflow 3, Transforms 1           https://www.w3.org/TR/css-overflow-3/ https://www.w3.org/TR/css-transforms-1/

Blocks with margins that collapse, floats, lines, tables, flex containers, grids, columns and positioned boxes. Left out:
justified text.
Text that runs both ways is in bidi.odin and order.odin: https://www.w3.org/TR/css-writing-modes-3/#text-direction
What scrolls, stays in sight or is transformed is laid out as if it did not, and has a Frame that says so.

The library knows neither fonts nor pictures; it asks for their sizes. All lengths are in pixels.
*/
// [doc:services/63#63]
package layout

import "lib:web/css"
import "lib:web/html"

Id :: html.Id

Kind :: enum u8 {
	Block, // it has other blocks in it
	Lines, // text and what stands in it, of the block around it
	Table,
	Group,
	Row,
	Cell,
	Caption,
	Column,
	Flex,
	Grid,
	Picture, // anything that brings its own size
	Control,
}

Box :: struct {
	node:    Id, // 0: nobody wrote it
	style:   u32,
	kind:    Kind,
	solid:   bool, // Lines: there is something in it to see
	axes:    css.Flow_Axes, // which way it is laid out, which is not always what its style asks for: see axes.odin
	aside:   bool, // its style, size, margins and place are on the axes of the flow around it right now, and not on those of the page: see aside.odin
	plain:   u32, // the style of its element, if `style` is one that css.flow_named made of it, or 0
	twin:    u32, // the style that it has on the other ones of both, or 0 if it never needs that
	turned:  bool, // Lines: some of it can run from right to left, so each line is put in order: see bidi_make
	from_right: bool, // Lines: they begin at the right
	noted:   bool, // Lines: there are annotations in it, see ruby.odin
	floats, out: bool, // it floats, or is positioned
	follows: u32, // the box of its anchor, or 0, on the axes `along`: see anchor.odin
	along:   [2]bool,
	flipped: [2]bool, // one of its position-try-fallbacks turned it over, on these axes
	in_part: bool, // it has its place by position-area, so that no inset and no margin is auto
	placing, placed: bool, // it was in there, and is being laid out or has its place
	waits:   bool, // it is in Layout.waiting. Once that is done, (flexed, base, least, most) is what it was placed in, on the page
	has_legend: bool, // and that is the first child
	within:  f32, // Subgrid: how high its rows were when these were found, or -1. See item_widths
	line_wide: bool, // in a line
	shared:  bool, // its borders collapse with those beside it
	is_flat: bool, // the margins above and below it are one
	number:  i32, // of a list item
	marked:  bool, // its marker is a text in it, see marker_add
	generated: bool, // it is the ::before or ::after of the element around it
	vague:   bool, // in a flex container: a height in it is a part of another one
	definite: bool, // there too: it was laid out for the height that it has
	collapsed: bool, // there too: only as high as its line, or as wide, which is `flexed`
	fixed:   bool, // there too: `flexed` is the last word. Positioned: its area of a grid is (flexed, base, w, h), see areas_give
	has_columns: bool, // Table: some of its children are columns
	depth:   u8,
	columns, rows: u16, // that a cell or a column spans
	column, row: u16, // where a cell or an item of a grid begins. An item in a column of a flex container: which of its lines it is in
	stands:  bool, // Flex: it has several such lines beside each other
	held:    bool, // an item of a grid: it is as high as its rows are, and these do not go by what is in it
	loose:   bool, // in grid lanes: it goes where there is room
	parent, first, last, next: u32,
	x, y, w, h: f32, // the border box, from that of the parent
	margin:  [css.Side]f32,
	pad:     [css.Side]f32, // border and padding
	using widths: Widths,
	widths_twin: Widths, // those on the other axes, see `twin`
	inside:  f32, // how high the inside is that the percentages in it are of, or -1 if that is not known
	tall:    f32, // the height that it gets from what is around it, if that is known before it is laid out, or -1
	natural: f32, // how high it was by what is in it, or -1 as long as that is not known
	baseline: f32, // of the first line, from the top, or -1
	last_line: f32, // of the last one
	flexed, base, floor: f32, // in a flex container: the width it gets, and those that it begins with and stops at. In lanes: see slots_find

	outside: [css.Side]f32, // how much of it is beside its borders: the captions of a table, or the upper half of a legend
	item:    u32, // Lines: the first item. Others: the inline element around it, or 0
	frag_first, frag_count: u32, // Lines: its frags. Grid with a position: those in it that are in Layout.waiting
	frame:   u16, // of what is in it
	is_shown: bool, // `frame` is known
	edges:   [css.Side]u8, // the widths of the borders that it shares, a half of which is in `pad`
	strip:   u32, // in Layout.strips, if it has columns. See columns.odin for these five
	whole:   bool, // in a column: it is not cut
	goes_out: bool, // something in it is not cut, and goes out of the column
	spans:   bool, // it is as wide as all columns, in a slice of its own
	repeats: f32, // the head of a table that stands in each column again: how far down the first row behind it is, or 0. Its foot: how high it is, from the last row on
	raised:  f32, // it is shown so much further down than `y`, as a margin before it goes back over the begin of a column
	hidden:  bool, // it is behind the last line that a box around it shows, see clamp.odin
	stopped: bool, // Lines: so is some of what is in it
	leaks:   bool, // there is a positioned box in it whose place goes by one around it, in the same strip
	pushed:  f32, // how much of `y` is because of the cuts between columns
	grown:   f32, // and of `h`
	gaps:    u32, // Grid, Flex: in Layout.gaps, if there are lines in its gaps
}

// What is known of how wide a box is by what is in it: see widths_find
Widths :: struct {
	sized:   bool, // `least` and `most` are known
	leans:   bool, // these go by a height that can turn out to be another one
	leant:   f32, // and that was this one, see inside_find
	least, most: f32, // of the border box: as narrow as it can be, and as wide as it wants to be
	inner:   f32, // `least` for what is in it alone, whatever width was asked for
	widest:  f32, // the same for `most`
	packed:  f32, // `inner` without what follows from its height by a ratio
	pad_zero: f32, // the padding and borders at its sides that are in those, where a part of the width around counts as 0
	span_least, span_most: f32, // the widths of what spans the columns in it, which are not multiplied by their count
}

Item_Kind :: enum u8 {
	Text,
	Open, // an inline element begins
	Close,
	Atom, // a box in a line
	Float,
	Out, // a positioned box, which only leaves its place here
	Break, // <br>
	Chance, // <wbr>
}

// Which way a text runs on the page
Run :: enum u8 {
	Across,
	Down, // a quarter to the right: its letters have their upper side at the right
	Up, // a quarter to the left
}

Item :: struct {
	kind:  Item_Kind,
	again: bool, // Open: it began before the block that stands in front of these lines
	level: u8, // Lines.turned: which way it runs, see bidi.odin
	gap:   u8, // the lowest level of the signs between it and what is before, or 255 if there are none
	node:  Id,
	style: u32,
	twin:  u32, // Open, Close: the style that says how large its edges are in a line that runs down, or 0. See aside.odin
	box:   u32,
	next:  u32,
	above: u32, // the Open around it
	frag:  u32, // Open: what draws its box in this line, or 0
	text:  string,
	part:  u32, // of a ruby that it is in: the item that this begins with, or 0. That one has all that follows, see ruby.odin
	base:  u32, // of an annotation: what it is for, or 0. Of a base: the first one of those beside it
	outer: u32, // the part that the ruby is in, or 0
	notes: bool, // it is an annotation
	spans: bool, // and that is for all bases beside `base`
}

// A part of a line, from the corner of its Lines. If that runs down, all of it is as if it ran across until it is turned back: see frags_leave.
Frag :: struct {
	kind:  Out_Kind,
	run:   Run,
	ends:  bit_set[End; u16],
	apart: u8, // 0, or which one of Line.apart its baseline is from, or ALONE
	level, gap: u8, // as those of its item
	parts: u32, // Back: while a line is put in order, how many parts of the box are still to come, or while it is justified, how many spaces are in it
	node:  Id,
	style: u32,
	box:   u32,
	above: u32, // the inline element that it is of, or 0
	part:  u32, // as that of its item
	x, y, w, h: f32, // y is the way up from the baseline until the line is done
	ascent: f32,
	top, tall: f32, // of the line, without what is because of the cuts between columns
	pushed: f32, // how much of `y` is that
	hangs: f32, // how much of `w` is spaces that hang at the end of the line
	plain: [2]f32, // as those three of its Out
	apart_up: f32,
	over:  f32, // how much of `top` is left out as the line begins a column, see trim.odin
	spare: [2]f32, // what can be left out of the line where it begins and where it ends, and is still there
	cut:   u16,
	marked: f32, // as that of its Out
	text:  string,
}

End :: enum u8 { // of the box of an inline element: which ends are in this line
	Left,
	Right,
	To_Top, // a box hangs from the top of the line, or stands on its bottom
	To_Bottom,
	Bare, // Back: the borders are not to be seen here, as in a row or a table whose cells draw them
	Shared, // Back: a half of each border is outside of the box
	Part, // Back: only what a cell shows of the background of a larger box, see `gap_x`
	Goes_Above, Goes_Below, // Back, in a line that runs down: its box goes on there in another line
}

Out_Kind :: enum u8 {
	Back, // background and borders of a box
	Text,
	Picture,
	Control,
	Marker, // of a list. Without text it is a disc, a circle or a square
	Bars, // to see how far a box is scrolled
	Outline, // around a box or a part of an inline element
	Rule, // between two columns or rows
	Filter, // the border box of a Filtered frame, in front of all that is in it. Only the filters of that are seen
}

// Something to draw, on the page
Out :: struct {
	kind:     Out_Kind,
	run:      Run, // Text: what is said of its left and right here is where its line begins and ends then, see in_line
	ends:     bit_set[End; u16],
	frame:    u16,
	inner:    u16, // Bars: the frame that they are for
	turned:   bool, // Text: it runs from right to left. Rule: it lies between rows
	line:     css.Word, // Rule: its style
	ink:      u32, // and its color. Part: the style of the cell
	ground:   u8, // while the list is made: it goes behind the text of the Group with that level. 0: it does not
	style:    u32,
	node:     Id,
	x, y, w, h: f32,
	baseline: f32, // from y, or from the side where the letters have their upper one. Part: the y of the larger box
	gap_x, gap_w: f32, // Back: where a legend breaks its upper border. Part: the larger box. Text: see `cut`
	gap_h:    f32,
	plain:    [2]f32, // Text: how much of it, at the left and at the right, is spaces at an end of the line, which no line is drawn at
	apart_up: f32, // Text: how far the baseline that css.Style.risen is from is above that of the line, if it is part
	marked:   f32, // Text: how far the marks at its letters are away from it, because of annotations between both
	cut:      u16, // Text: the first one for its line in Layout.cuts, or 0. Their x is from `gap_x` then
	text:     string,
}

Rect :: struct {
	x, y, w, h: f32,
}

Frame_Kind :: enum u8 {
	Cut, // only what is inside of it is seen
	Scroll, // and what is in it can be moved
	Fixed, // it stays where it is in the window
	Sticky, // it stays in sight as long as the box around it is
	Moved, // by a transform
	Following, // it is scrolled as its anchor is, which is somewhere else
	Inked, // what is in it gives nothing to scroll to
	Filtered, // by `filter` or `backdrop-filter`, as one picture
}

// What is done to all that has it as its frame, or as one around that
Frame :: struct {
	kind:    Frame_Kind,
	outer:   u16, // 0 is the page
	node:    Id,
	style:   u32,
	using rect: Rect, // Cut and Scroll: the padding box. Sticky, Moved and Filtered: the border box
	cut:     Rect, // Cut and Scroll: what is outside of this is not seen
	open:    [2]bool, // Cut: on these axes it cuts nothing off
	all_w, all_h: f32, // Cut and Scroll: how large it is inside
	limit:   Rect, // Sticky: where it can be. Filtered: of an inline element, the first of its boxes
	m:       css.Matrix, // Moved
	scene:   u16, // Moved: the frame that began the space that it shares with others, or 0. Then `m` is from it out of all of that
	is_away: bool, // Moved: nothing of it is seen, see css.is_lost
	anchor:  u16, // Following: the frame that the anchor is in
	along:   [2]bool, // and on which axes it follows that
	is_inline: bool, // Filtered: it is that of an inline element
	box:     u32, // Filtered: else it is that of this box
}

Float :: struct {
	left:   bool,
	box:    u32,
	x0, x1, y0, y1: f32, // with margins
	shaped: bool, // lines go by these of Layout.edges, which are from the corner of that: see shape.odin
	edge_first, edge_count: int,
	reach:  f32, // how far around them
}

Measure :: #type proc "contextless" (user_ptr: rawptr, s: ^css.Style, text: string) -> f32
// The heights of a font above and below the baseline
Metrics :: #type proc "contextless" (user_ptr: rawptr, s: ^css.Style) -> (ascent, descent: f32)
// How large a picture is, if that is known. If it is `loose`, only how wide it is for its height.
Picture_Size :: #type proc "contextless" (user_ptr: rawptr, node: Id) -> (w, h: f32, loose, ok: bool)

Layout :: struct {
	// From the caller, with memory for all of it
	d:        ^html.Document,
	c:        ^css.Sheets,
	measure:  Measure,
	metrics:  Metrics,
	picture_size: Picture_Size,
	picture_edges: Picture_Edges,
	values:   html.Value, // what the controls hold, or nil
	user_ptr: rawptr,
	tops:     []html.Ref, // what is shown above all else, the last one in front. At most TOPS_MOST
	boxes:    []Box,
	items:    []Item,
	frags:    []Frag,
	outs:     []Out,
	floats:   []Float,
	edges:    []css.Edge, // of the shapes of those
	columns:  []f32,
	waiting:  []u32,
	frames:   []Frame,
	strips:   []Strip,
	slices:   []Slice,
	views:    []View,
	gaps:     []Gaps, // from 1 on
	spots:    []Spot,
	texts:    []u8, // the text of the page as it is shown
	width, height: f32, // of the window
	// The result
	out_count: int,
	page_width, page_height: f32, // where it ends
	page_from: [2]f32, // and where what can be scrolled to begins: before 0 if its flow begins at the right or the bottom of the window
	ground:   u32, // the color of the page
	ground_style: u32, // whose background that is, with its pictures, or 0
	ground_at: Rect, // and the padding box that they begin at
	cut:      bool, // there was no room for all of it
	// While it runs
	box_count, item_count, frag_count, float_count, column_count, waiting_count, frame_count, text_used: int,
	root_frame: u16, // the Filtered one of the root element, which does not hold what is positioned in it, or 0
	laid, laid_most: int, // boxes and words so far, some more than once, and when that ends: see may_repeat
	content_h: f32, // how high what is in the last box was, with its borders, whatever height was asked for
	free_h:   f32, // how high the last table is without its least and greatest height
	content_w: f32, // how wide the lines of the last flex container were, with its borders, if they stand beside each other
	vague:    int, // heights so far that are a part of another one
	spaced:   bool, // the text so far ends in a space
	has_notes: bool, // there is an <rt> or an <rtc> in it
	has_bases: bool, // there is an <rb> in it
	counters: css.Counters, // at the element that is being built
	last_found: u32, // the box that box_of found the last time
	group:    Group, // that is being shown
	pens:     Pens, // of the line that is being filled or measured, see ruby.odin
	letter:   u32, // the style of the element whose ::first-letter is in the next text, or 0
	clamp:    Clamp, // of the flow that is being laid out, see clamp.odin
	plan:     ^Plan, // of the grid around what is laid out, see grid.odin
	anchors:  [ANCHORS_MOST]Anchor, // in the order of the page, see anchor.odin
	anchor_count, anchor_depth: int,
	room:     Room, // see sizes.odin
	strip_count, slice_count, view_count: int,
	gaps_count, spot_count: int, // see gaps.odin
	cuts:     [CUTS_MOST]Cut, // from 1 on, see lined.odin
	cut_count: int,
	knows_extra: bool, // Strip.extra is from the last time that all of this was laid out
	slice_free: u32, // the first of those that nobody has
	span:     f32, // how wide a box gets that spans the columns around what is laid out, or 0 if there are none
	spanner:  u32, // the one that is shown in the columns around its own, which cut it, or 0
	view:     u16, // the column that is being shown, or 0
	whole:    bool, // and what is shown is not cut by it
	again:    u32, // the head of a table that is shown once more, or 0
	cut_last: u16, // the last frame of cut_frame, or 0
	// From one time to the next, until the page is another one
	kept:     [KEPT_MOST]Kept,
	kept_count: int,
}

KEPT_MOST :: 64 // our choice

// How large what is in an element was the last time, without zoom: see sizes_keep
Kept :: struct {
	ref:  html.Ref,
	size: [2]f32,
}


DEPTH_MOST :: 140 // our choice, for the stack that meta/build/build.odin gives browse: boxes in boxes. What is deeper stands right in the last one

ROUNDS_MOST :: 4 // our choice: how often containers in containers can change what is in them

// Lays out a page, or only what is in `top`. If styles ask how large the containers are, it makes the styles again once
// that is known. A container is as wide as if it was empty, so one round is enough for all that are not in another one.
// https://www.w3.org/TR/css-contain-3/#container-queries
page_lay :: proc "contextless" (l: ^Layout, top := Id(0)) {
	once_lay(l, top)
	for _ in 0 ..< ROUNDS_MOST {
		if !containers_tell(l) {
			break
		}
		css.styles_make(l.c)
		once_lay(l, top)
	}
	if extras_find(l) {
		l.knows_extra = true
		once_lay(l, top)
		l.knows_extra = false
	}
}

// True if some style has to change for it.
@(private)
containers_tell :: proc "contextless" (l: ^Layout) -> (changed: bool) {
	if l.c.container_count < 2 {
		return
	}
	for &b in l.boxes[1:max(l.box_count, 1)] {
		if type := css.rare_of(l.c, &l.c.styles[b.style]).contains; type != .None && contains(l, &b) != .None {
			w, h := max(b.w - across(b.pad), 0), max(b.h - upright(b.pad), 0)
			changed |= css.container_size(l.c, css.rare_of(l.c, &l.c.styles[b.style]).container, w, h if type == .Both else 0)
		}
	}
	return css.containers_end(l.c) || changed
}

// Whether the size of a box has nothing to do with what is in it. https://www.w3.org/TR/css-contain-3/#containment-types
@(private)
contains :: proc "contextless" (l: ^Layout, b: ^Box) -> css.Contain {
	#partial switch b.kind {
	case .Block, .Flex, .Grid, .Picture, .Control, .Caption:
		if b.node == 0 || l.c.styles[b.style].rare == 0 {
			return .None
		}
		r := css.rare_of(l.c, &l.c.styles[b.style])
		keeps := css.keeps_of(l.c, &l.c.styles[b.style])
		return .Both if .Height in keeps else max(r.contains, .Width if .Width in keeps else .None)
	}
	return .None
}

// What a box keeps to itself. Parts of a table other than cells and captions keep nothing. https://www.w3.org/TR/css-contain-2/#contain-property
@(private)
keeps_of :: proc "contextless" (l: ^Layout, box: u32) -> css.Keeps {
	b := &l.boxes[box]
	s := &l.c.styles[b.style]
	if s.rare == 0 || b.node == 0 && !b.generated || b.kind == .Lines || b.kind == .Row || b.kind == .Group || b.kind == .Column {
		return {}
	}
	return css.keeps_of(l.c, s)
}

// Whether what <body> says about its background is for itself, and not for the window.
// https://www.w3.org/TR/css-contain-2/#contain-property
@(private)
keeps_page :: proc "contextless" (l: ^Layout) -> bool {
	for id in ([2]Id{l.d.html, l.d.body}) {
		if id != 0 && l.d.nodes[id].user != 0 && css.keeps_of(l.c, css.style_of(l.c, id)) != {} {
			return true
		}
	}
	return false
}

// Whether what <body> says about its overflow is for the window: not if <html> has something to say about that itself.
// https://www.w3.org/TR/css-overflow-3/#overflow-propagation
@(private)
body_is_page :: proc "contextless" (l: ^Layout) -> bool {
	if id := l.d.html; id != 0 && l.d.nodes[id].user != 0 {
		if s := css.style_of(l.c, id); s.word[.Overflow_X] != .Visible || s.word[.Overflow_Y] != .Visible {
			return false
		}
	}
	return !keeps_page(l)
}

// How large what is in a box counts as if the size of the box has nothing to do with it: 0 for the width, 1 for the height.
// https://www.w3.org/TR/css-sizing-4/#intrinsic-size-override
@(private)
inner_size :: proc "contextless" (l: ^Layout, b: ^Box, which: int) -> (size: f32, known: bool) {
	which := 1 - which if b.aside else which // what is rare in a style is never turned
	r := css.rare_of(l.c, &l.c.styles[b.style])
	one := r.intrinsic[which]
	if one.remembers && r.seen == .Hidden { // https://www.w3.org/TR/css-sizing-4/#last-remembered
		for kept in l.kept[:l.kept_count] {
			if html.find(l.d, kept.ref) == b.node {
				return kept.size[which] * l.c.zoom * l.c.styles[b.style].zoom, true
			}
		}
	}
	return one.size, bool(one.known)
}

// Whether nothing of what is in a box is shown. https://www.w3.org/TR/css-contain-2/#skips-its-contents
@(private)
is_skipping :: proc "contextless" (l: ^Layout, b: ^Box) -> bool {
	return b.node != 0 && (b.kind == .Block || b.kind == .Flex || b.kind == .Grid) && css.rare_of(l.c, &l.c.styles[b.style]).seen == .Hidden
}

// Remembers how large the elements are that want it. For the program to call when all observers of sizes are asked.
// https://www.w3.org/TR/css-sizing-4/#last-remembered
sizes_keep :: proc "contextless" (l: ^Layout) {
	count := 0
	for kept in l.kept[:l.kept_count] {
		id := html.find(l.d, kept.ref)
		if id == 0 || l.d.nodes[id].user == 0 {
			continue
		}
		if r := css.rare_of(l.c, css.style_of(l.c, id)); r.intrinsic[0].remembers || r.intrinsic[1].remembers {
			l.kept[count] = kept
			count += 1
		}
	}
	l.kept_count = count
	for &b in l.boxes[1:max(l.box_count, 1)] {
		r := css.rare_of(l.c, &l.c.styles[b.style])
		if b.node == 0 || !r.intrinsic[0].remembers && !r.intrinsic[1].remembers || contains(l, &b) != .None {
			continue
		}
		at := 0
		for at < l.kept_count && html.find(l.d, l.kept[at].ref) != b.node {
			at += 1
		}
		if at == len(l.kept) {
			return
		}
		zoom := l.c.zoom * l.c.styles[b.style].zoom
		l.kept[at] = {html.ref_of(l.d, b.node), {max(b.w - across(b.pad), 0) / zoom, max(b.h - upright(b.pad), 0) / zoom}}
		l.kept_count = max(l.kept_count, at + 1)
	}
}

@(private)
once_lay :: proc "contextless" (l: ^Layout, top: Id) {
	l.box_count, l.item_count, l.frag_count, l.float_count, l.column_count = 1, 1, 1, 0, 0
	l.waiting_count, l.frame_count, l.text_used, l.out_count = 0, 1, 0, 0
	l.root_frame = 0
	l.plan, l.room = nil, {}
	l.strip_count, l.slice_count, l.view_count, l.slice_free = 1, 1, 1, 0
	l.gaps_count, l.spot_count, l.cut_count = 1, 0, 1
	l.span, l.spanner, l.view, l.whole, l.cut_last = 0, 0, 0, false, 0
	l.c.style_count = l.c.made_count
	l.cut, l.laid, l.laid_most = false, 0, 0
	l.has_notes, l.has_bases = false, false
	everything := Rect{-1e7, -1e7, 2e7, 2e7}
	l.frames[0] = {rect = everything, cut = everything}
	l.page_width, l.page_height, l.page_from = l.width, 0, {}
	top := top if top != 0 else l.d.html
	if top == 0 || l.d.nodes[top].user == 0 {
		l.ground, l.ground_style = 0xFF_FFFFFF, 0
		return
	}
	l.boxes[0] = {}
	l.items[0], l.frags[0] = {}, {}
	root := box_new(l, 0, l.d.nodes[top].user, .Block, top)
	l.counters.count, l.counters.quoted, l.letter = 0, 0, 0
	used := l.c.used // names of counters can take some
	l.boxes[root].number = css.counters_enter(l.c, &l.counters, style(l, root), top, html.flat_parent(l.d, top))
	children_build(l, root, top)
	l.c.used = used
	principal_make(l, root)
	shares_aside := false // whether a table that is going to be turned has borders that collapse
	for box in 1 ..< u32(l.box_count) {
		if above := l.boxes[box].parent; above > box { // the first box in a line is made before that is
			l.boxes[above].axes = axes_find(l, above)
		}
		l.boxes[box].axes = axes_find(l, box)
		if b := &l.boxes[box]; b.axes.down && !turns_itself(b) && b.kind != .Lines && style(l, box).flowing != {} {
			ok: bool
			b.plain = b.plain if b.plain != 0 else b.style
			b.style, ok = css.flow_named(l.c, b.style)
			l.cut ||= !ok
		}
		if l.boxes[box].axes.down || l.boxes[l.boxes[box].parent].axes.down {
			twin_make(l, box)
			shares_aside ||= l.boxes[box].kind == .Table && l.boxes[box].axes.down && style(l, box).word[.Border_Collapse] == .Collapse
		}
		if l.boxes[box].kind == .Lines {
			bidi_make(l, box)
			if l.has_notes || l.has_bases {
				ruby_make(l, box)
			}
		}
	}
	for box in 1 ..< (u32(l.box_count) if shares_aside else 1) { // it has to know these before it is turned
		if b := &l.boxes[box]; b.kind == .Table && b.axes.down && style(l, box).word[.Border_Collapse] == .Collapse {
			edges_share(l, box)
		}
	}
	anchors_note(l)
	l.laid_most = REPEATS_MOST * (l.box_count + l.item_count + l.text_used / 4) // about as many words as that
	lay_alone(l, root, l.width, height_around = l.height)
	root_place(l, root)
	for i := 0; i < l.waiting_count; i += 1 {
		if !l.boxes[l.waiting[i]].placed { // else another one is anchored to it
			waiting_lay(l, l.waiting[i])
		}
	}
	// https://www.w3.org/TR/css-backgrounds-3/#body-background
	l.ground, l.ground_style = 0xFF_FFFFFF, 0
	owner := u32(0)
	for id in ([2]Id{l.d.html, l.d.body}) {
		if id == 0 || l.d.nodes[id].user == 0 || id == l.d.body && keeps_page(l) {
			continue
		}
		if s := css.style_of(l.c, id); s.color[.Background_Color] >> 24 != 0 || s.picture.count > 0 {
			l.ground = s.color[.Background_Color] if s.color[.Background_Color] >> 24 != 0 else l.ground
			owner = l.d.nodes[id].user
			break
		}
	}
	if owner != 0 { // https://www.w3.org/TR/css-backgrounds-3/#root-background
		b, s := &l.boxes[root], style(l, root)
		left, top := s.length[.Border_Left_Width].px, s.length[.Border_Top_Width].px
		l.ground_style = owner
		l.ground_at = {b.x + left, b.y + top, b.w - left - s.length[.Border_Right_Width].px, b.h - top - s.length[.Border_Bottom_Width].px}
	}
	cuts_find(l)
	page_show(l, root, owner)
}

// Puts the box of the page into the window, where its flow begins
@(private = "file")
root_place :: proc "contextless" (l: ^Layout, root: u32) {
	b, s := &l.boxes[root], style(l, root)
	begin := [2]f32{b.margin[.Left], b.margin[.Top]}
	end := [2]f32{l.width - b.margin[.Right] - b.w, l.height - b.margin[.Bottom] - b.h}
	at := [2]f32{end.x if b.axes.back.x else begin.x, end.y if b.axes.back.y else begin.y}
	// https://www.w3.org/TR/CSS22/visudet.html#blockwidth
	along, before, after := 0, s.length[.Margin_Left], s.length[.Margin_Right]
	if b.axes.down {
		along, before, after = 1, s.length[.Margin_Top], s.length[.Margin_Bottom]
	}
	if is_auto(after) {
		at[along] = max(end[along] / 2, 0) if is_auto(before) else begin[along]
	}
	b.x, b.y = at.x, at.y
}

// The color of the page after a change to no more than colors
ground_color :: proc "contextless" (l: ^Layout) {
	if l.ground_style != 0 {
		if color := l.c.styles[l.ground_style].color[.Background_Color]; color >> 24 != 0 {
			l.ground = color
		}
	}
}

REPEATS_MOST :: 8 // our choice

// Whether a box can be laid out once more, as its place turned out to be another one than was thought. Boxes in each
// other that all want that double the time with each level. So it is one budget for the page, counted in the work that
// it costs, whichever box it is for: once it is spent, each box keeps what it has, and what is left is laid out once.
// A limit for each box would not do, as those multiply.
@(private)
may_repeat :: #force_inline proc "contextless" (l: ^Layout) -> bool {
	return l.laid < l.laid_most
}

@(private)
style :: #force_inline proc "contextless" (l: ^Layout, box: u32) -> ^css.Style {
	return &l.c.styles[l.boxes[box].style]
}

from_right :: css.from_right

// Turns an item over in a container that begins at its right, in the room inside of that, which is behind `edge`. Until then x is
// counted from where the container begins, as if that was at the left.
@(private)
turn_over :: proc "contextless" (k: ^Box, edge, room: f32) {
	k.x = 2 * edge + room + k.margin[.Left] - k.margin[.Right] - k.x - k.w
}

// The same from the top to the bottom
@(private)
turn_under :: proc "contextless" (k: ^Box, edge, room: f32) {
	k.y = 2 * edge + room + k.margin[.Top] - k.margin[.Bottom] - k.y - k.h
}

@(private)
box_new :: proc "contextless" (l: ^Layout, parent, style_: u32, kind: Kind, node: Id) -> u32 {
	if l.box_count == len(l.boxes) {
		l.cut = true
		return 0
	}
	number := u32(l.box_count)
	l.box_count += 1
	l.boxes[number] = {node = node, style = style_, kind = kind, parent = parent, columns = 1, rows = 1, baseline = -1, last_line = -1, inside = -1, tall = -1, natural = -1}
	if parent != 0 {
		l.boxes[number].depth = l.boxes[parent].depth + 1
		box_append(l, parent, number)
	}
	return number
}

// Which of the boxes in a box comes next. Those in a Lines only have an item there, and are not among its children.
@(private)
Inner :: struct {
	at:    u32, // a box, or in a Lines an item
	begun: bool,
}

@(private)
inner_next :: proc "contextless" (l: ^Layout, box: u32, it: ^Inner) -> (inner: u32, ok: bool) {
	b := &l.boxes[box]
	if b.kind != .Lines {
		it.at = l.boxes[it.at].next if it.begun else b.first
		it.begun = true
		return it.at, it.at != 0
	}
	for {
		it.at = l.items[it.at].next if it.begun else b.item
		it.begun = true
		if it.at == 0 {
			return
		}
		#partial switch item := &l.items[it.at]; item.kind {
		case .Atom, .Float, .Out:
			if item.box != 0 {
				return item.box, true
			}
		}
	}
}

@(private)
box_append :: proc "contextless" (l: ^Layout, parent, number: u32) {
	p := &l.boxes[parent]
	if p.last != 0 {
		l.boxes[p.last].next = number
	} else {
		p.first = number
	}
	p.last = number
}

// -- Lengths --

@(private)
length :: #force_inline proc "contextless" (v: css.Len, of: f32) -> f32 {
	return v.px + f32(v.part) * of / 10000 if v.kind == .Length else 0
}

@(private)
is_auto :: #force_inline proc "contextless" (v: css.Len) -> bool {
	return v.kind != .Length
}

// Whether a height is known: it has to be in pixels, or a part of something that is known.
@(private)
height_of :: proc "contextless" (v: css.Len, of: f32) -> (h: f32, ok: bool) {
	if v.kind != .Length || of < 0 && (v.calc == .Percent || v.part != 0 && v.calc != .Any) {
		return
	}
	return length(v, max(of, 0)), true
}

// Works out margins, borders and paddings from the width around. https://www.w3.org/TR/css-box-3/#box-model
@(private)
edges_make :: proc "contextless" (l: ^Layout, box: u32, around: f32) {
	b := &l.boxes[box]
	if is_crossed(b) {
		crossed_edges(l, box, around)
		return
	}
	if b.aside && b.axes.down && is_orthogonal(l, box) { // they were turned with it, and go by the width that is around it on the page
		return
	}
	s := style(l, box)
	b.margin, b.pad = {}, {}
	if b.kind == .Lines {
		return
	}
	around := around
	if l.boxes[b.parent].aside && !b.aside && !b.out {
		around = across_inside(&l.boxes[b.parent]) // https://www.w3.org/TR/css-writing-modes-4/#dimension-mapping
	}
	is_collapsed := b.kind == .Table && s.word[.Border_Collapse] == .Collapse
	if is_collapsed && !b.shared {
		edges_share(l, box)
	}
	for side in css.Side {
		border := length(s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))], 0)
		b.pad[side] = max(length(s.length[css.Lengths(int(css.Lengths.Padding_Top) + int(side))], around), 0) + (border if !b.shared else f32(b.edges[side]) / 2)
		b.margin[side] = length(s.length[css.Lengths(int(css.Lengths.Margin_Top) + int(side))], around)
	}
	if b.kind == .Cell || b.kind == .Row || b.kind == .Group {
		b.margin = {}
	}
	// Our choice: only the children of a block, and not what is first or last in those.
	if trim := style(l, b.parent).word[.Margin_Trim]; trim != .None && b.parent != 0 && l.boxes[b.parent].kind == .Block && !b.out && !b.floats {
		sides := css.SIDES_SAME
		if l.boxes[b.parent].axes.down && !b.aside {
			sides = css.flow_sides(style(l, b.parent))
		}
		if trim != .Block_End && flow_next(l, l.boxes[b.parent].first) == box {
			b.margin[sides[.Top]] = 0
		}
		if trim != .Block_Start && flow_next(l, b.next) == 0 {
			b.margin[sides[.Bottom]] = 0
		}
	}
	if b.kind == .Row || b.kind == .Group {
		b.pad = {}
	} else if is_collapsed { // it has no padding
		for side in css.Side {
			b.pad[side] = f32(b.edges[side]) / 2
		}
	}
}

@(private)
across :: #force_inline proc "contextless" (v: [css.Side]f32) -> f32 {
	return v[.Left] + v[.Right]
}

@(private)
upright :: #force_inline proc "contextless" (v: [css.Side]f32) -> f32 {
	return v[.Top] + v[.Bottom]
}

// A width of the border box from a property, or false if it does not say. `around` is -1 if that is not known.
// https://www.w3.org/TR/css-sizing-3/#box-sizing
@(private)
width_from :: proc "contextless" (l: ^Layout, box: u32, p: css.Lengths, around: f32) -> (w: f32, ok: bool) {
	b := &l.boxes[box]
	s := style(l, box)
	v := s.length[p]
	#partial switch v.kind {
	case .Min_Content, .Max_Content, .Fit_Content, .Fit_To: return content_width(l, box, p, around)
	case .Length, .Stretch, .Stretch_To:
	case .Auto: return calced(l, box, v, across(b.pad), around, across(b.pad)), p == .Min_Width && v.calc == .Text
	case: return
	}
	room := l.room.w if v.kind == .Stretch && l.room.box == box && l.room.w >= 0 else around
	if v.part != 0 && room < 0 {
		return
	}
	if v.kind != .Length { // https://drafts.csswg.org/css-sizing-4/#stretch-fit-sizing
		return calced(l, box, v, max((room if v.kind == .Stretch else share_of(v, room)) - across(b.margin), across(b.pad)), around, across(b.pad)), true
	}
	w = max(length(v, around), 0)
	if s.word[.Box_Sizing] == .Border_Box {
		w = max(w, across(b.pad))
	} else {
		w += across(b.pad)
	}
	return w, true
}

@(private)
width_limit :: proc "contextless" (l: ^Layout, box: u32, w, around: f32) -> f32 {
	w := w
	if most, ok := width_from(l, box, .Max_Width, around); ok {
		w = min(w, most)
	}
	if least, ok := width_from(l, box, .Min_Width, around); ok {
		w = max(w, least)
	}
	return max(w, across(l.boxes[box].pad))
}

// -- A width for a height: https://www.w3.org/TR/css-sizing-4/#aspect-ratio --

// How wide a box is for its height, or 0 if nobody says so. Pictures are for picture_measure, and what is in a table
// has the size that the table gives it.
@(private)
ratio_of :: proc "contextless" (l: ^Layout, box: u32) -> f32 {
	#partial switch l.boxes[box].kind {
	case .Block, .Flex, .Grid:
		ratio := css.rare_of(l.c, style(l, box)).ratio
		return 1 / ratio if l.boxes[box].aside && ratio > 0 else ratio
	}
	return 0
}

// Whether the ratio is that of the border box and not of what is in it
@(private)
ratio_outside :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s := style(l, box)
	r := css.rare_of(l.c, s)
	return s.word[.Box_Sizing] == .Border_Box && r.ratio > 0 && !r.ratio_auto
}

@(private)
width_by :: proc "contextless" (l: ^Layout, box: u32, ratio, h: f32) -> f32 {
	b := &l.boxes[box]
	if ratio_outside(l, box) {
		return max(h * ratio, across(b.pad))
	}
	return max(h - upright(b.pad), 0) * ratio + across(b.pad)
}

@(private)
height_by :: proc "contextless" (l: ^Layout, box: u32, ratio, w: f32) -> f32 {
	b := &l.boxes[box]
	if ratio_outside(l, box) {
		return max(w / ratio, upright(b.pad))
	}
	return max(w - across(b.pad), 0) / ratio + upright(b.pad)
}

// The width that follows from a height that is known, `h` or that of the style. What is in the box still fits.
// https://www.w3.org/TR/css-sizing-4/#aspect-ratio-minimum
@(private)
width_ratio :: proc "contextless" (l: ^Layout, box: u32, h, height_around, around: f32) -> (w: f32, ok: bool) {
	ratio := ratio_of(l, box)
	if ratio == 0 {
		return
	}
	h := h
	if h < 0 {
		h = height_from(l, box, .Height, height_around) or_return
		h = height_limit(l, box, h, height_around)
	}
	w = width_by(l, box, ratio, h)
	if s := style(l, box); s.length[.Min_Width].kind == .Auto && !scrolls(s.word[.Overflow_X]) {
		widths_find(l, box)
		edges_make(l, box, around)
		w = max(w, l.boxes[box].packed + across(l.boxes[box].pad) - l.boxes[box].pad_zero)
	}
	return w, true
}

// Whether what is in a box can be moved in it, so that the box can be smaller. https://www.w3.org/TR/css-overflow-3/#scroll-container
@(private)
scrolls :: #force_inline proc "contextless" (overflow: css.Word) -> bool {
	return overflow != .Visible && overflow != .Clip
}

// Whether a height that comes from the ratio gives way to what is in the box
@(private)
height_gives :: proc "contextless" (l: ^Layout, box: u32) -> bool {
	s := style(l, box)
	return s.length[.Min_Height].kind == .Auto && !scrolls(s.word[.Overflow_Y])
}

// The same for the height. `around` is -1 if that is not known.
@(private)
height_from :: proc "contextless" (l: ^Layout, box: u32, p: css.Lengths, around: f32) -> (h: f32, ok: bool) {
	b := &l.boxes[box]
	s := style(l, box)
	v := s.length[p]
	#partial switch v.kind {
	case .Length, .Stretch, .Stretch_To:
	case .Min_Content, .Max_Content, .Fit_Content, .Fit_To: // https://www.w3.org/TR/css-sizing-3/#block-size
		return calced(l, box, v, b.natural, around, upright(b.pad)), b.natural >= 0 && (p == .Min_Height || p == .Max_Height)
	case .Auto: return calced(l, box, v, upright(b.pad), around, upright(b.pad)), p == .Min_Height && v.calc == .Text
	case: return
	}
	if v.part != 0 || v.calc == .Percent {
		l.vague += 1
		if around < 0 && v.calc != .Any && !(v.kind == .Stretch && l.room.box == box && l.room.h >= 0) {
			return
		}
	}
	if v.kind == .Stretch {
		room := l.room.h if l.room.box == box && l.room.h >= 0 else around
		return calced(l, box, v, max(room - stretch_margins(l, box), upright(b.pad)), around, upright(b.pad)), true
	}
	if v.kind == .Stretch_To {
		return max(share_of(v, max(around, 0)) - upright(b.margin), upright(b.pad)), true
	}
	h = height_of(v, around) or_return
	if s.word[.Box_Sizing] == .Border_Box {
		h = max(h, upright(b.pad))
	} else {
		h = max(h, 0) + upright(b.pad)
	}
	return h, true
}

@(private)
height_limit :: proc "contextless" (l: ^Layout, box: u32, h, around: f32) -> f32 {
	h := h
	if most, ok := height_from(l, box, .Max_Height, around); ok {
		h = min(h, most)
	}
	if least, ok := height_from(l, box, .Min_Height, around); ok {
		h = max(h, least)
	}
	return max(h, upright(l.boxes[box].pad))
}

// -- How wide a box wants to be: https://www.w3.org/TR/css-sizing-3/#intrinsic-sizes --

@(private)
widths_find :: proc "contextless" (l: ^Layout, box: u32) {
	b := &l.boxes[box]
	if b.sized {
		if !b.leans || b.leant == inside_find(l, box) || !may_repeat(l) {
			return
		}
		l.laid += 1
	}
	b.sized, b.leans = true, false
	b.least, b.most, b.span_least, b.span_most = 0, 0, 0, 0
	b.leant = inside_find(l, box)
	if is_crossing(b) {
		crossing_widths(l, box)
		return
	}
	b.inside = b.leant if b.kind == .Block || b.kind == .Flex else -1
	margins, pads := b.margin, b.pad
	edges_make(l, box, 0)
	b.pad_zero = across(b.pad)
	defer b.margin, b.pad = margins, pads
	s := style(l, box)
	least, most: f32
	leans := false
	defer b.leans = leans
	contained := contains(l, b) != .None && b.kind != .Picture && b.kind != .Control
	switch b.kind if !contained else .Column {
	case .Lines:
		least, most = lines_widths(l, box)
		leans = b.leans
	case .Block, .Cell, .Caption:
		beside := f32(0) // floats stand next to each other
		for child := b.first; child != 0; child = l.boxes[child].next {
			k := &l.boxes[child]
			if k.out {
				continue
			}
			if !k.sized {
				edges_make(l, child, 0)
			}
			widths_find(l, child)
			leans |= k.leans
			extra := across(k.margin)
			b.span_least, b.span_most = max(b.span_least, k.span_least), max(b.span_most, k.span_most)
			if b.has_legend && child == b.first || is_spanner(l, child) {
				b.span_least, b.span_most = max(b.span_least, k.least + extra), max(b.span_most, k.most + extra)
				continue
			}
			least = max(least, k.least + extra)
			if k.floats {
				beside += k.most + extra
				most = max(most, beside)
			} else {
				most = max(most, k.most + extra + (beside if k.kind == .Lines else 0))
				beside = 0 if k.kind != .Lines else beside
			}
		}
		if is_multicol(l, box) {
			least, most = columns_widths(l, s, least, most)
			least, most = max(least, b.span_least), max(most, b.span_most)
			b.span_least, b.span_most = 0, 0
		} else if b.has_legend {
			least, most = max(least, b.span_least), max(most, b.span_most)
			b.span_least, b.span_most = 0, 0
		}
	case .Flex: // https://www.w3.org/TR/css-flexbox-1/#intrinsic-sizes
		f := flex_new(l, box)
		is_row, wraps := f.is_row, f.wraps
		gap := length(axis_gap(l, box, 0), 0)
		count := 0
		f.inside = b.inside
		for child := b.first; child != 0; child = l.boxes[child].next {
			k := &l.boxes[child]
			if k.out || is_row && collapses(l, child) {
				continue
			}
			if !k.sized {
				edges_make(l, child, 0)
			}
			k.tall = cross_known(l, &f, child) if is_row else -1
			widths_find(l, child)
			leans |= k.leans
			extra := across(k.margin)
			if is_row {
				between := gap if count > 0 else 0
				lo, hi := flex_widths(l, &f, child)
				least = max(least, lo + extra) if wraps else least + lo + extra + between
				most += hi + extra + between
			} else {
				least = max(least, k.least + extra)
				most = max(most, k.most + extra)
			}
			count += 1
		}
		if count > 1 && wraps {
			lines := lines_asked(l, s)
			if is_row && lines > 1 && balances(s) {
				most = flex_widest(l, &f, gap, lines, most)
			} else if !is_row {
				most = columns_widest(l, box, gap, lines, most)
			}
		}
	case .Grid: least, most = grid_widths(l, box)
	case .Table: least, most = table_widths(l, box)
	case .Picture, .Control:
		w, _ := picture_measure(l, box, -1, b.leant)
		most = w
		w, _ = picture_measure(l, box, -1, b.leant, true)
		b.inner, b.widest, b.packed = w, w, w
		least = most
		if s.length[.Max_Width].part != 0 || s.length[.Width].part != 0 { // https://www.w3.org/TR/css-sizing-3/#min-content-zero
			least = 0
			if lo, _, ok := width_said(l, box, .Min_Width); ok {
				least = min(lo, most)
			}
		}
		b.least, b.most = least, most
		leans = s.length[.Height].part != 0 || s.length[.Min_Height].part != 0 || s.length[.Max_Height].part != 0
		return
	case .Group, .Row, .Column:
	}
	if contained {
		known: bool
		if least, known = inner_size(l, b, 0); !known && b.kind == .Grid { // its tracks are there all the same. https://www.w3.org/TR/css-contain-2/#containment-size
			first := b.first
			b.first = 0
			least, most = grid_widths(l, box)
			b.first = first
		}
		most = max(least, most)
		if !known && is_multicol(l, box) { // a size that is given is that of all columns. https://www.w3.org/TR/css-sizing-4/#intrinsic-size-override
			least, most = columns_widths(l, s, least, most)
		}
	}
	if b.kind != .Table {
		least += across(b.pad)
		most += across(b.pad)
	}
	b.packed = least
	b.inner, b.widest = least, max(least, most)
	if b.kind == .Lines {
		b.least, b.most = b.inner, b.widest
		return
	}
	v := s.length[.Width]
	is_said := (v.kind == .Length || v.kind == .Stretch_To) && v.part == 0
	by_height := false
	if ratio := ratio_of(l, box); ratio > 0 { // https://www.w3.org/TR/css-sizing-4/#aspect-ratio-intrinsic
		leans = true
		if b.leant >= 0 {
			w := width_by(l, box, ratio, b.leant + upright(b.pad))
			b.inner, b.widest = w, w
			if !is_said {
				w = max(w, least) if s.length[.Min_Width].kind == .Auto && !scrolls(s.word[.Overflow_X]) else w
				least, most, by_height = w, w, true
			}
		} else if !is_said {
			least, most = ratio_limit(l, box, least, -1), ratio_limit(l, box, most, -1)
			b.inner, b.widest = least, max(least, most)
		}
	}
	if lo, hi, ok := width_said(l, box, .Width); ok && !by_height && !(b.kind == .Cell && v.kind != .Length && v.kind != .Stretch_To) {
		if b.kind == .Table || b.kind == .Cell {
			lo, hi = max(lo, least), max(hi, least)
			least = lo if b.kind == .Table else least
		} else {
			least = lo
		}
		most = hi
	}
	if lo, hi, ok := width_said(l, box, .Max_Width); ok {
		least, most = min(least, lo), min(most, hi)
	}
	if lo, hi, ok := width_said(l, box, .Min_Width); ok {
		least, most = max(least, lo), max(most, hi)
	}
	b.least, b.most = least, max(least, most)
}

// https://www.w3.org/TR/CSS22/visudet.html#float-width: as wide as it wants to be, if there is that much room
@(private)
shrink :: proc "contextless" (l: ^Layout, box: u32, room: f32) -> f32 {
	widths_find(l, box)
	b := &l.boxes[box]
	more := across(b.pad) - b.pad_zero // a part of the width around
	if v := style(l, box).length[.Width]; v.kind == .Auto && v.calc == .Text {
		return calced(l, box, v, min(max(b.inner + more, room), b.widest + more), room, across(b.pad))
	}
	return min(max(b.least + more, room), b.most + more)
}

// The size that a picture has of its own, without borders, and how wide it is for its height, or 0 if nobody says so.
// `loose`: it has no size but only that.
// https://www.w3.org/TR/css-images-3/#natural-dimensions
@(private)
picture_own :: proc "contextless" (l: ^Layout, box: u32) -> (w, h, by: f32, loose: bool) {
	b := &l.boxes[box]
	s := style(l, box)
	said :: proc "contextless" (text: string, tag: html.Tag) -> f32 { // or -1
		if tag == .Svg {
			return drawing_length(text)
		}
		return f32(html_number(text, -1)) if len(text) > 0 && text[len(text) - 1] != '%' else -1
	}
	tag := l.d.nodes[b.node].tag
	attr_w, _ := html.attr(l.d, b.node, "width")
	attr_h, _ := html.attr(l.d, b.node, "height")
	aw, ah := said(attr_w, tag), said(attr_h, tag)
	if contains(l, b) == .Both { // https://www.w3.org/TR/css-contain-2/#containment-size
		w, _ = inner_size(l, b, 0)
		h, _ = inner_size(l, b, 1)
		if (tag == .Img || tag == .Video || tag == .Canvas) && aw > 0 && ah > 0 { // that is a style, and stays
			by = aw / ah
		}
		return
	}
	known: bool
	if w, h, loose, known = l.picture_size(l.user_ptr, b.node); known {
		return w, h, w / h if w > 0 && h > 0 else 0, loose
	}
	w, h = 0, 0
	zoom := l.c.zoom * s.zoom
	#partial switch tag {
	case .Canvas: // https://html.spec.whatwg.org/multipage/canvas.html#attr-canvas-width
		w, h = f32(html_number(attr_w, 300)) * zoom, f32(html_number(attr_h, 150)) * zoom
		return w, h, w / h if w > 0 && h > 0 else 0, false
	case .Img:
		if alt, _ := html.attr(l.d, b.node, "alt"); alt != "" {
			ascent, descent := l.metrics(l.user_ptr, s)
			w, h = min(l.measure(l.user_ptr, s, alt) + 6, 300), ascent + descent + 2
		}
	case .Iframe, .Video, .Object, .Embed, .Svg:
		w, h = 300 * zoom, 150 * zoom // https://www.w3.org/TR/css-sizing-3/#intrinsic-sizes
	}
	// The attributes say what will be there. https://html.spec.whatwg.org/multipage/rendering.html#map-to-the-aspect-ratio-property
	if aw > 0 && ah > 0 {
		return aw * zoom, ah * zoom, aw / ah, false
	}
	if tag == .Svg { // https://www.w3.org/TR/SVG2/coords.html#SizingSVGInCSS
		w = aw * zoom if aw >= 0 else w
		h = ah * zoom if ah >= 0 else h
	}
	return
}

// The size of the border box of a picture or a control. `around` is -1 if that is not known. `free`: whatever width it asks for.
// https://www.w3.org/TR/CSS22/visudet.html#inline-replaced-width
@(private)
picture_measure :: proc "contextless" (l: ^Layout, box: u32, around, height_around: f32, free := false) -> (w, h: f32) {
	b := &l.boxes[box]
	s := style(l, box)
	own_w, own_h, by: f32
	loose := false
	if b.kind == .Control {
		own_w, own_h = control_measure(l, box)
		if keeps := contains(l, b); keeps != .None { // those without a label or options have their size from something else
			#partial switch html.control_of(l.d, b.node) {
			case .Submit, .Reset, .Button, .File:
				own_w, _ = inner_size(l, b, 0)
				if keeps == .Both {
					own_h, _ = inner_size(l, b, 1)
				}
			case .Select:
				wide, is_given := inner_size(l, b, 0)
				own_w = wide if is_given else SELECT_ARROW
				if high, known := inner_size(l, b, 1); known && keeps == .Both {
					own_h = high
				}
			}
		}
	} else {
		own_w, own_h, by, loose = picture_own(l, box)
	}
	pw, ph := across(b.pad), upright(b.pad)
	ratio := by > 0
	if rare := css.rare_of(l.c, s); b.kind == .Picture && rare.ratio > 0 && !(ratio && rare.ratio_auto) {
		by, ratio = rare.ratio, true // its own size gives in: https://www.w3.org/TR/css-sizing-4/#aspect-ratio
		if own_w == 0 && (own_h > 0 || contains(l, b) != .Both) {
			own_w = width_by(l, box, by, own_h + ph) - pw if own_h > 0 else 300 // https://www.w3.org/TR/css-sizing-3/#intrinsic-sizes
		}
		own_h = height_by(l, box, by, own_w + pw) - ph
	}
	is_w, is_h: bool
	if !free && !is_of_content(s.length[.Width].kind) {
		w, is_w = width_from(l, box, .Width, around)
	}
	h, is_h = height_from(l, box, .Height, height_around)
	if loose && ratio && !is_w && !is_h { // as wide as there is room: https://www.w3.org/TR/CSS22/visudet.html#inline-replaced-width
		own_w = max(around - pw - across(b.margin), 0) if around > 0 else 300
		own_h = height_by(l, box, by, own_w + pw) - ph
	}
	b.natural = height_by(l, box, by, w) if is_w && ratio else own_h + ph
	if b.kind == .Control && s.length[.Min_Height].kind == .Min_Content && (s.length[.Height].part != 0 || s.length[.Max_Height].part != 0) {
		b.natural = ph // https://www.w3.org/TR/css-sizing-3/#min-content-zero
	}
	h = height_limit(l, box, h, height_around) if is_h else h
	content := width_by(l, box, by, h) if is_h && ratio else own_w + pw // what the words for a width come to
	if !is_w {
		w = calced(l, box, s.length[.Width], content, around, pw) if !free else content
	}
	wide := picture_limit(l, box, w, around, content) if !free else w
	if !is_h {
		h = height_own(l, box, height_by(l, box, by, wide) if ratio else own_h + ph, height_around)
	}
	w = wide
	tall := height_limit(l, box, h, height_around)
	if tall != h && !is_w && ratio {
		w = min(w, width_by(l, box, by, tall)) if tall < h else max(w, width_by(l, box, by, tall))
		w = picture_limit(l, box, w, around, content) if !free else w
	}
	return w, tall
}

// As width_limit, where `content` is what the words for a width come to
@(private)
picture_limit :: proc "contextless" (l: ^Layout, box: u32, w, around, content: f32) -> f32 {
	w := w
	s := style(l, box)
	for p in ([2]css.Lengths{.Max_Width, .Min_Width}) {
		limit, ok := content, true
		if kind := s.length[p].kind; !is_of_content(kind) {
			limit, ok = width_from(l, box, p, around)
		} else if kind == .Min_Content && p == .Min_Width && l.boxes[box].kind == .Control && (s.length[.Width].part != 0 || s.length[.Max_Width].part != 0) {
			limit = 0 // https://www.w3.org/TR/css-sizing-3/#min-content-zero
		} else {
			limit = calced(l, box, s.length[p], content, around, across(l.boxes[box].pad))
		}
		if ok {
			w = min(w, limit) if p == .Max_Width else max(w, limit)
		}
	}
	return max(w, across(l.boxes[box].pad))
}

// The width or height that an <svg> says itself, in pixels: a number, or a length that goes by nothing else. -1 if it is neither.
// https://www.w3.org/TR/css-sizing-3/#intrinsic-sizes https://www.w3.org/TR/css-values-4/#absolute-lengths
@(private = "file")
drawing_length :: proc "contextless" (text: string) -> f32 {
	from, to := 0, len(text)
	for from < to && html.is_space(text[from]) {
		from += 1
	}
	for from < to && html.is_space(text[to - 1]) {
		to -= 1
	}
	if from < to && text[from] == '+' {
		from += 1
		if from < to && text[from] == '-' {
			return -1
		}
	}
	end := to // of the number
	for end > from && (text[end - 1] < '0' || text[end - 1] > '9') {
		end -= 1
	}
	@(static, rodata) units := [?]struct {name: string, pixels: f64}{
		{"", 1}, {"px", 1}, {"cm", 96 / 2.54}, {"mm", 96 / 25.4}, {"q", 96 / 101.6}, {"in", 96}, {"pc", 16}, {"pt", 96.0 / 72},
	}
	for unit in units {
		if html.same(text[end:to], unit.name) {
			number, ok := html.float_read(text[from:end])
			return f32(min(number * unit.pixels, 1e6)) if ok && number >= 0 else -1 // our choice, as for the attributes of others
		}
	}
	return -1
}

// https://html.spec.whatwg.org/multipage/common-microsyntaxes.html#rules-for-parsing-non-negative-integers
html_number :: proc "contextless" (text: string, other: int) -> int {
	text := text
	for text != "" && html.is_space(text[0]) {
		text = text[1:]
	}
	if text != "" && text[0] == '+' {
		text = text[1:]
	}
	value, digits := 0, 0
	for c in transmute([]u8)text {
		if c < '0' || c > '9' {
			break
		}
		value = min(value * 10 + int(c - '0'), 30000)
		digits += 1
	}
	return value if digits > 0 else other
}

@(private)
SELECT_ARROW :: 18 // our choice: beside the text of a <select>

// Without borders. The sizes are our choice, near those of others.
@(private)
control_measure :: proc "contextless" (l: ^Layout, box: u32) -> (w, h: f32) {
	b := &l.boxes[box]
	s := style(l, box)
	ascent, descent := l.metrics(l.user_ptr, s)
	line := max(css.line_of(s), ascent + descent)
	letter := l.measure(l.user_ptr, s, "0")
	attr := proc "contextless" (l: ^Layout, node: Id, name: string, other: int) -> f32 {
		value, _ := html.attr(l.d, node, name)
		return f32(max(html_number(value, other), 1))
	}
	switch kind := html.control_of(l.d, b.node); kind {
	case .Checkbox, .Radio: return 13, 13
	case .Area: return attr(l, b.node, "cols", 20) * letter + 4, attr(l, b.node, "rows", 2) * line
	case .Submit, .Reset, .Button, .Image, .File:
		file := ""
		if kind == .File && l.values != nil {
			file, _ = l.values(l.user_ptr, b.node)
		}
		return l.measure(l.user_ptr, s, button_label(l.d, b.node, file)), line
	case .Select:
		rows := attr(l, b.node, "size", 1)
		for id := html.following(l.d, b.node, b.node); id != 0; id = html.following(l.d, id, b.node) {
			if l.d.nodes[id].tag == .Option {
				text: [128]u8
				w = max(w, l.measure(l.user_ptr, s, string(text[:html.text_collect(l.d, id, text[:])])))
			}
		}
		return min(w, 400) + SELECT_ARROW, line * rows
	case .None, .Text, .Password, .Hidden, .Custom:
	}
	return attr(l, b.node, "size", 20) * letter + 4, line
}

// `file` is the name of the one that was chosen, which is not in the tree, as a page could read it there.
button_label :: proc "contextless" (d: ^html.Document, node: Id, file: string) -> string {
	if html.control_of(d, node) == .File { // https://html.spec.whatwg.org/multipage/input.html#file-upload-state-(type=file)
		return file if file != "" else "Choose a file"
	}
	if value, ok := html.attr(d, node, "value"); ok {
		return value
	}
	#partial switch html.control_of(d, node) {
	case .Submit: return "Submit"
	case .Reset:  return "Reset"
	case .Image:
		alt, _ := html.attr(d, node, "alt")
		return alt
	}
	return ""
}
