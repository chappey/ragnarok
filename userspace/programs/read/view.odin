package read

import "lib:app"
import "lib:draw"
import "lib:pdf"
import "lib:theme"
import "lib:ui"

// Our choices, in characters
OUTLINE_COLUMNS :: 34
BESIDE_COLUMNS  :: OUTLINE_COLUMNS + 48 // from here on the contents stand beside the text, and not in its place

g_hover: pdf.Target // the link below the mouse
g_link: [256]u8
g_link_count: int

outline_is_beside :: proc "contextless" () -> bool {
	return g_ui.text != nil && g_ui.surface.width >= ui.columns(&g_ui, BESIDE_COLUMNS)
}

draw_contains_area :: proc "contextless" (at: [2]int) -> bool {
	return draw.contains(g_area, at)
}

// It asks nothing of lib:pdf, as a page may be half drawn.
view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	if !types_open() {
		wrong_set("The fonts of the system are missing")
		document().form = .None
	}
	area := draw.inset(c.surface.clip, theme.PADDING)
	if is_picking() {
		chosen := picker_draw(c, area)
		app.frame_end(c)
		if chosen {
			picker_open()
			view_draw()
		}
		return
	}
	if document().form == .None {
		g_area = {}
		wrong_draw(c, area)
		app.frame_end(c)
		return
	}
	status := ui.status_bar(c, &area)
	part: draw.Rect
	if g_outline_open {
		part = area
		if outline_is_beside() {
			part = draw.split_left(&area, ui.columns(c, OUTLINE_COLUMNS))
			draw.split_left(&area, theme.GAP_OUT)
		} else {
			area.w = 0
		}
	}
	if area.w > 0 {
		settle(area)
		whole := c.surface
		c.surface = draw.clipped(whole, area)
		if document().form == .Pages {
			pages_draw(c.surface)
		} else {
			flow_draw(&document().flow, c.surface, book_x(), page_y(0))
			if g_dark { // a book is as dark as the theme, so this makes it light
				clip := c.surface.clip
				for y in clip.y ..< clip.y + clip.h {
					inverted(c.surface.pixels[y * c.surface.pitch + clip.x:][:clip.w])
				}
			}
		}
		c.surface = whole
		bar_draw(c, area)
	}
	chosen := g_outline_open && outline_draw(c, part)
	status_draw(c, status)
	app.frame_end(c)
	if chosen {
		outline_choose()
		view_draw()
	}
}

@(private = "file")
wrong_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	area := r
	draw.split_top(&area, max(r.h / 2 - 2 * ui.line_height(c), 0))
	ui.label(c, ui.line_take(c, &area), g_name, theme.FG, .Center)
	text := ui.phrase_text(&g_wrong)
	room := max(r.w / c.text.width, 1)
	for len(text) > 0 {
		end := min(len(text), room)
		for i := end; end < len(text) && i > 0; i -= 1 {
			if text[i] == ' ' {
				end = i
				break
			}
		}
		ui.label(c, ui.line_take(c, &area), text[:end], theme.WARN, .Center)
		text = text[min(end + 1, len(text)):]
	}
}

// How far down it is, on the right edge. It is only for looking.
@(private = "file")
bar_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	WIDTH :: 3 // our choice
	if most := view_most(); most > 0 {
		length := max(r.h * r.h / document_height(), 24)
		draw.fill(c.surface, {r.x + r.w - WIDTH, r.y + (r.h - length) * view_top() / most, WIDTH, length}, theme.MUTED)
	}
}

// -- The contents --

@(private = "file")
outline_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> bool {
	d := document()
	inside := ui.panel(c, r, border = theme.BORDER_HI if g_focus == .Outline else theme.BORDER)
	now := outline_at(d, g_place)
	if g_focus != .Outline && c.wheel == 0 && !c.pressed {
		g_outline_list.picked = max(now, 0)
	}
	rows, click := ui.list(c, inside, &g_outline_list)
	for row, index in ui.list_row(&rows) {
		row, level := row, d.outline[index].level
		draw.split_left(&row, ui.columns(c, 2 * min(level, 4)))
		color := theme.ACCENT if index == now else theme.FG if level <= 1 else theme.MUTED_HI
		ui.label(c, row, title_text(d, index), color)
	}
	return click != .None
}

// -- The bar --

@(private = "file")
status_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	r := r
	page, count := page_now()
	text: ui.Phrase
	ui.phrase_add(&text, "[")
	if g_area.h > 0 {
		ui.phrase_number(&text, u64(min(page + 1, count)))
		ui.phrase_add(&text, "/")
		ui.phrase_number(&text, u64(count))
	}
	ui.phrase_add(&text, "]  ")
	ui.phrase_number(&text, u64(zoom_now()))
	ui.phrase_add(&text, "%")
	if document().form == .Pages && g_fit != .None {
		ui.phrase_add(&text, "  Fit-W" if g_fit == .Width else "  Fit-P")
	}
	place := ui.phrase_text(&text)
	#partial switch g_focus {
	case .Search, .Number:
		ui.label(c, draw.split_right(&r, ui.columns(c, len(place))), place, theme.MUTED_HI)
		if g_seeking.is_on || g_message != "" {
			seeking_say(c, &r)
		}
		ui.text_input(c, r, "/" if g_focus == .Search else ":", &g_field)
		return
	}
	switch {
	case g_failed: ui.label(c, draw.split_right(&r, ui.columns(c, 15)), "reload failed", theme.WARN, .Right)
	case g_note != "": ui.label(c, draw.split_right(&r, ui.columns(c, len(g_note) + 2)), g_note, theme.OK, .Right)
	}
	if g_seeking.is_on || g_message != "" {
		seeking_say(c, &r)
	} else if g_hover.kind == .Uri {
		ui.label(c, draw.split_right(&r, min(ui.columns(c, g_link_count + 2), r.w / 2)), string(g_link[:g_link_count]), theme.MUTED_HI, .Right)
	} else {
		note: ui.Phrase
		trouble_say(&note)
		ui.label(c, draw.split_right(&r, min(ui.columns(c, note.count + 2), r.w / 2)), ui.phrase_text(&note), theme.WARN, .Right)
	}
	// Right behind the name, which gives way to it
	room := r.w - ui.columns(c, len(place))
	ui.label(c, draw.split_left(&r, clamp(ui.columns(c, ui.text_columns(g_name) + 2), 0, max(room, 0))), g_name, theme.FG)
	ui.label(c, r, place, theme.FG_HI)
}

@(private = "file")
seeking_say :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect) {
	text: ui.Phrase
	if g_message != "" {
		ui.phrase_add(&text, g_message)
	} else {
		ui.phrase_add(&text, "Looking at page ")
		ui.phrase_number(&text, u64(g_seeking.page + 1))
	}
	ui.label(c, draw.split_right(r, min(ui.columns(c, text.count + 2), r.w * 2 / 3)), ui.phrase_text(&text), theme.WARN if g_message != "" else theme.MUTED_HI, .Right)
}

// What is not here of the document
@(private = "file")
trouble_say :: proc "contextless" (note: ^ui.Phrase) {
	d := document()
	b := &d.flow
	if b.is_cut {
		ui.phrase_add(note, "Too long: the end is missing. ")
	}
	if d.is_cut {
		ui.phrase_add(note, "The disk failed: the end is missing. ")
	}
	if b.missing > 0 {
		ui.phrase_add(note, "Chapters missing: ")
		ui.phrase_number(note, u64(b.missing))
		ui.phrase_add(note, ". ")
	}
	if b.damaged > 0 {
		ui.phrase_add(note, "Chapters damaged: ")
		ui.phrase_number(note, u64(b.damaged))
	}
}

// True if the mouse is on another link now.
hover_look :: proc "contextless" (at: [2]int) -> bool {
	target, uri, _ := link_at(at)
	if target == g_hover {
		return false
	}
	g_hover = target
	g_link_count = copy(g_link[:], uri)
	return true
}