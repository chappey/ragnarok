#+vet !unused-procedures
package page

import "lib:web/css"

/*
Sheets and styles for the document of a frame. Its nodes are in the tables of the page, but nothing of it is laid out here, and
its sheets count for a window of another size. So it has tables of its own, for one frame at a time and one element in it.
*/
Framed :: struct {
	c:           css.Sheets,
	sheets:      [512 << 10]u8, // our choices: how much there can be in one frame
	selectors:   [6000]css.Selector,
	parts:       [12_000]css.Part,
	signs:       [6000]u64,
	decls:       [12_000]css.Decl,
	styles:      [css.ALONE_DEPTH_MOST * 2]css.Style,
	rares:       [css.ALONE_DEPTH_MOST]css.Rare,
	tints:       [1024]css.Tint,
	calcs:       [512]css.Calc_Text,
	calcs_bytes: [32 << 10]u8,
	scopes:      [1024]css.Scope,
	customs:     [4096]css.Custom,
}

// The sheets of a frame follow, with css.sheet_add to what this gives. All of it goes between `framed_enter` and `framed_leave`.
framed_begin :: proc "contextless" (p: ^Page, width, height: f32) -> ^css.Sheets {
	f := &p.framed
	c := &f.c
	c.bytes, c.selectors, c.parts, c.signs, c.decls = f.sheets[:], f.selectors[:], f.parts[:], f.signs[:], f.decls[:]
	c.styles, c.rares, c.tints, c.scopes, c.customs = f.styles[:], f.rares[:], f.tints[:], f.scopes[:], f.customs[:]
	c.calcs, c.calcs_bytes = f.calcs[:], f.calcs_bytes[:]
	c.is_state, c.has_state, c.letters, c.user_ptr = p.c.is_state, p.c.has_state, p.c.letters, p.c.user_ptr
	c.scripts, c.screen = p.c.scripts, {p.c.width, p.c.height}
	css.begin(c, &p.d, width, height, p.c.zoom)
	return c
}

// What of the tables of the page is for its own document
Framed_Before :: struct {
	html:        Id,
	quirks:      bool,
	has_shadows: bool,
}

// From here on the document with that first element is the one that the tables are about. Shadow trees in it are left out, as
// those of the page have what their sheets are.
framed_enter :: proc "contextless" (p: ^Page, first: Id, quirks: bool) -> Framed_Before {
	d := &p.d
	before := Framed_Before{d.html, d.quirks, d.has_shadows}
	d.html, d.quirks, d.has_shadows = first, quirks, false
	return before
}

framed_leave :: proc "contextless" (p: ^Page, before: Framed_Before) {
	p.d.html, p.d.quirks, p.d.has_shadows = before.html, before.quirks, before.has_shadows
}
