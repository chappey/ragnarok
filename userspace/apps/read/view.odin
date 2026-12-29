package read

import "lib:document/pdf"
import "lib:document/pdf_export"
import "lib:draw"
import "lib:encoding/charset"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

// Our choices, in characters
OUTLINE_COLUMNS :: 34
BESIDE_COLUMNS  :: OUTLINE_COLUMNS + 48 // from here on the contents stand beside the text, and not in its place

NAME_LEAST  :: 8 // the bar has no name if there is less room for it
TYPED_LEAST :: 16 // and no page while something is typed

@(private = "file")
ENCODING :: "Encoding "

FLASH_US   :: u64(700_000) // our choice, of the bar after a reload
FLASH_PART :: 90 // our choice, of 255: how much of its color there is at first

g_flash_us: u64 // when that began; 0: it is over
g_hover: pdf.Target // the link below the mouse
g_link: [256]u8
g_link_count: int

outline_is_beside :: proc "contextless" () -> bool {
	return g_ui.text != nil && g_ui.surface.width >= ui.columns(&g_ui, BESIDE_COLUMNS)
}

draw_contains_area :: proc "contextless" (at: [2]int) -> bool {
	return draw.contains(g_area, at)
}

// It asks nothing of lib:document/pdf, as a page may be half drawn.
view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	c := &g_ui
	if !types_open() {
		wrong_set("The fonts of the system are missing")
		document().form = .None
	}
	pdf_export.panel_begin(c)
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
	whole_area := area
	flash_draw(c, status)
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
	page_chosen := false
	if area.w > 0 && g_overview {
		settle(area)
		page_chosen = overview_draw(c, area)
	} else if area.w > 0 {
		settle(area)
		whole := c.surface
		c.surface = draw.clipped(whole, area)
		if document().form == .Pages {
			pages_draw(c.surface)
		} else {
			flow_draw(document(), c.surface, book_x(), page_y(0))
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
	paper_ended := pdf_export.panel_draw(c, whole_area)
	app.frame_end(c)
	if paper_ended {
		paper_say()
		view_draw()
		return
	}
	if chosen || page_chosen {
		if chosen {
			outline_choose()
		} else {
			overview_choose()
		}
		view_draw()
	}
}

// A new version of the file has come in: the bar lights up, and goes back to what it was.
@(private = "file")
flash_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	if g_flash_us == 0 {
		return
	}
	left := FLASH_US - min(ipc.now_us() - g_flash_us, FLASH_US)
	color := draw.blend(theme.SURFACE, theme.OK, u32(left * FLASH_PART / FLASH_US))
	draw.rounded_rect(c.surface, {r.x - theme.PADDING, r.y, r.w + 2 * theme.PADDING, r.h}, theme.RADIUS, color)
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
	if g_focus == .Encoding {
		ui.text_input(c, ui.line_take(c, &area), ENCODING, &g_field)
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
	if pdf_export.is_open() {
		ui.label(c, r, pdf_export.hint(), theme.MUTED_HI)
		return
	}
	page, count := page_now()
	last := page
	if document().form == .Pages {
		page, last = row_first(&document().paged, page), row_end(&document().paged, page) - 1
	}
	text: ui.Phrase
	switch g_awaits {
	case .Nothing:
	case .Mark: ui.phrase_add(&text, "m_ ")
	case .Go:   ui.phrase_add(&text, "'_ ")
	}
	ui.phrase_add(&text, "[")
	if g_overview {
		page = clamp(g_overview_list.picked, 0, count - 1)
		last = page
	}
	if g_area.h > 0 {
		ui.phrase_number(&text, u64(min(page + 1, count)))
		if last > page {
			ui.phrase_add(&text, "-")
			ui.phrase_number(&text, u64(last + 1))
		}
		ui.phrase_add(&text, "/")
		ui.phrase_number(&text, u64(count))
	}
	ui.phrase_add(&text, "]  ")
	if g_overview {
		ui.phrase_add(&text, "Enter goes there  t back")
	} else {
		ui.phrase_number(&text, u64(zoom_now()))
		ui.phrase_add(&text, "%")
		if e := document().encoding; e != .Unknown && e != .Utf8 {
			ui.phrase_add(&text, "  ", charset.names[e])
		}
	}
	if !g_overview && document().form == .Pages && g_fit != .None {
		ui.phrase_add(&text, "  Fit-W" if g_fit == .Width else "  Fit-P")
	}
	place := ui.phrase_text(&text)
	tally: ui.Phrase
	tally_say(&tally)
	if tally.count > 0 && !g_overview {
		ui.label(c, draw.split_right(&r, min(ui.columns(c, tally.count + 2), r.w / 2)), ui.phrase_text(&tally), theme.ACCENT, .Right)
	}
	#partial switch g_focus {
	case .Search, .Number, .Encoding:
		if r.w >= ui.columns(c, len(place) + TYPED_LEAST) {
			ui.label(c, draw.split_right(&r, ui.columns(c, len(place))), place, theme.MUTED_HI)
		}
		if g_seeking.is_on || g_message != "" {
			seeking_say(c, &r)
		}
		ui.text_input(c, r, "/" if g_focus == .Search else ENCODING if g_focus == .Encoding else ":", &g_field)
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
	if room < ui.columns(c, NAME_LEAST) {
		room = 0
	}
	name := draw.split_left(&r, clamp(ui.columns(c, ui.text_columns(g_name) + 2), 0, max(room, 0)))
	name.w = max(name.w - ui.columns(c, 2), 0) / c.text.width * c.text.width // whole letters, and a gap
	ui.label(c, name, g_name, theme.FG, .Tail)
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
	ui.label(c, draw.split_right(r, min(ui.columns(c, text.count + 2), r.w * 2 / 3)), ui.phrase_text(&text), theme.MUTED_HI if g_message == "" else theme.OK if paper_is_saved() else theme.WARN, .Right)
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
		ui.phrase_add(note, "Sheets" if d.is_workbook else "Chapters", " missing: ")
		ui.phrase_number(note, u64(b.missing))
		ui.phrase_add(note, ". ")
	}
	if b.damaged > 0 {
		ui.phrase_add(note, "Sheets" if d.is_workbook else "Chapters", " damaged: ")
		ui.phrase_number(note, u64(b.damaged))
		ui.phrase_add(note, ". ")
	}
	ui.phrase_add(note, "The file is damaged: parts may be missing. " if .Recovered in d.extras else "")
	ui.phrase_add(note, "Its macros never run. " if .Macros in d.extras else "")
	ui.phrase_add(note, "Its changes are shown as accepted. " if .Changes in d.extras else "")
	is_first := true
	NAMES := EXTRA_NAMES
	for other in NAMES {
		if other.extra in d.extras && other.extra != .Headers { // nearly every text has those, so only its end says it
			ui.phrase_add(note, "Not shown: " if is_first else ", ", other.name)
			is_first = false
		}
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