package browse

import "lib:draw"
import "lib:ui"
import "lib:ui/theme"

// What an empty tab shows: a place to type, and the first of the bookmarks as cards. Nothing on it is asked for from the
// network. [doc:services/65-browse#65] (65.17)

@(private = "file")
CARDS_MOST   :: 8 // our choice, like the next two: two rows
@(private = "file")
CARDS_ACROSS :: 4
@(private = "file")
CARD_COLUMNS :: 18

@(private = "file")
g_cards: [CARDS_MOST]draw.Rect
@(private = "file")
g_card_count: int

is_start :: proc "contextless" () -> bool {
	e := entry()
	return e != nil && address_text(&e.address) == START
}

// The number of the bookmark whose card is at a place, or -1.
card_at :: proc "contextless" (at: [2]int) -> int {
	if is_start() && draw.contains(g_view, at) && !covers(at) {
		for card, i in g_cards[:g_card_count] {
			if draw.contains(card, at) {
				return i
			}
		}
	}
	return -1
}

card_place :: proc "contextless" (number: int) -> draw.Rect {
	return g_cards[number] if number < g_card_count else {}
}

start_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, wish: ^Wish) {
	draw.fill(c.surface, area, theme.BG)
	line := ui.line_height(c)
	field_h := line + 3 * theme.GAP_OUT
	card_w, card_h := ui.columns(c, CARD_COLUMNS) + 2 * theme.PADDING, 2 * line + 3 * theme.GAP_OUT + 2 * ICON_SIDE
	gap := theme.GAP_OUT + theme.GAP_IN
	across := clamp((area.w - 2 * theme.GAP_OUT + gap) / (card_w + gap), 1, CARDS_ACROSS)
	g_card_count = min(g_bookmark_count, CARDS_MOST)
	across = min(across, max(g_card_count, 1))
	if across > 2 && g_card_count % across == 1 { // no card is alone in its row
		across -= 1
	}
	mark := clamp(area.h / 5, 0, 120)
	mark = 0 if mark < 40 else mark
	rows := (g_card_count + across - 1) / across
	for rows > 0 && field_h + 2 * gap + rows * (card_h + gap) > area.h {
		rows -= 1
	}
	g_card_count = min(g_card_count, rows * across)
	if field_h + 2 * gap + rows * (card_h + gap) + mark + 3 * gap > area.h {
		mark = 0
	}
	high := (mark + 3 * gap if mark > 0 else 0) + field_h + 2 * gap + rows * (card_h + gap)
	y := area.y + max((area.h - high) * 2 / 5, 0)
	if mark > 0 {
		mark_draw(c.surface, {area.x, y, area.w, mark}, theme.MUTED, theme.BORDER_HI, theme.ACCENT)
		y += mark + 3 * gap
	}

	width := min(ui.columns(c, 64), area.w - 2 * theme.GAP_OUT)
	field := draw.Rect{area.x + (area.w - width) / 2, y, width, field_h}
	typing := g_keys == .Bar && g_bar_inside
	if typing {
		g_field = field
	}
	over := draw.contains(field, c.pointer)
	draw.rounded_box(c.surface, field, theme.RADIUS_HIGH, 1, theme.SURFACE, theme.ACCENT if typing else theme.BORDER_HI if over else theme.LINE)
	if ui.clicked(c, field) && !typing {
		wish.what = .Type_Inside
	}
	inside := draw.Rect{field.x + 2 * theme.PADDING, field.y, field.w - 4 * theme.PADDING, field.h}
	size := sign_size(c)
	draw.icon(c.surface, inset_square(draw.split_left(&inside, size), size), .Search, theme.MUTED_HI)
	draw.split_left(&inside, theme.PADDING + theme.GAP_IN)
	if !typing || g_bar.count == 0 {
		ui.label(c, {inside.x + theme.GAP_IN, inside.y, inside.w - theme.GAP_IN, inside.h}, "Search, or type an address", theme.MUTED)
	}
	if typing {
		typing_draw(c, inside, &g_bar)
	}
	y += field_h + 2 * gap

	left := area.x + (area.w - across * card_w - (across - 1) * gap) / 2
	for i in 0 ..< g_card_count {
		r := draw.Rect{left + i % across * (card_w + gap), y + i / across * (card_h + gap), card_w, card_h}
		g_cards[i] = r
		card_draw(c, r, &g_bookmarks[i])
		if ui.clicked(c, r) {
			wish^ = {.Bookmark, i}
		}
	}
	if g_card_count == 0 && area.h > high + 2 * line {
		ui.label(c, {area.x, y, area.w, line}, "Ctrl+D or the star keeps a page here", theme.MUTED, .Center)
	}
}

@(private = "file")
card_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, b: ^Bookmark) {
	over := draw.contains(r, c.pointer)
	draw.rounded_box(c.surface, r, theme.RADIUS_HIGH, 1, theme.HOVER if over else theme.SURFACE, theme.BORDER_HI if over else theme.LINE)
	rest := draw.inset(r, theme.GAP_OUT)
	address, title := address_text(&b.address), string(b.title[:b.title_count])
	SIDE :: 2 * ICON_SIDE
	place := inset_square(draw.split_top(&rest, SIDE), SIDE)
	if name := icon_of_site(address); name != 0 {
		draw.rounded_rect(c.surface, place, theme.RADIUS, theme.BG)
		icon := inset_square(place, ICON_SIDE)
		icon.w = 2 * ICON_SIDE // as much as it wants to see before it draws
		icon_draw(c, &icon, name)
	} else {
		letter_draw(c, place, address, title)
	}
	draw.split_top(&rest, theme.GAP_IN)
	line := ui.line_height(c)
	ui.label(c, draw.split_top(&rest, line), title if title != "" else address_plain(address), theme.FG_HI, .Center)
	ui.label(c, draw.split_top(&rest, line), address_host(address) if address != LOCAL else "from the disk", theme.MUTED_HI, .Center)
}