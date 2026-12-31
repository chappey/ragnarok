package maps

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:math"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

PIN_HEIGHT    :: 16 // pixels from the point to the middle of the head, our choice as all of these
PIN_RADIUS    :: 7
NAME_COLUMNS  :: 32 // of a pin
LABELS_MOST   :: 64 // names in sight. Pins without one can be clicked
PLACE_COLUMNS :: 26 // of the bar
TILE_FROM     :: 60 // columns that are left of the bar, to name the tile too
DOTS_US       :: u64(300_000)
BUTTON_SIDE   :: 32
BUTTONS_FROM  :: 160 // pixels that the map is high, to have buttons

@(rodata)
look_hints := [?]string{"+ - zoom", "/ go to", "m measure", "a add pin", "p next pin", "d delete pin", "hjkl move", "g start", "R reload", "q quit"}
@(rodata)
type_hints := [?]string{"Enter save", "Escape cancel"}

// A click on something in the picture changes what it should show.
window_draw :: proc "contextless" () {
	for view_draw() {
	}
}

// True if something was clicked.
view_draw :: proc "contextless" () -> (changed: bool) {
	c := &g_ui
	if !app.frame_begin(c) {
		return
	}
	defer app.frame_end(c)
	if g_asks {
		ui.dialog_begin(c)
	}
	area := draw.inset(c.surface.clip, theme.PADDING)
	bar := ui.status_bar(c, &area)
	g_map = area
	g_view.size = {area.w, area.h}
	if !has_levels() {
		g_started, g_asks = false, false
		guide_draw(c, area)
		bar_draw(c, bar)
		return
	}
	tiles_fit(g_view.size)
	if !g_started {
		view_start()
	}
	view_fit(&g_view)

	whole := c.surface
	c.surface = draw.clipped(whole, area)
	g_waiting = false
	tiles := tiles_in(g_view)
	for tile, r in tiles_next(&tiles) {
		tile_draw(c, tile, {r.x + area.x, r.y + area.y, r.w, r.h})
	}
	pins_draw(c)
	ruler_draw(c)
	if at, by_pointer := place_meant(); !by_pointer && g_typing != .Pin {
		middle_draw(c, at)
	}
	attribution_draw(c, area)
	scale_draw(c, area)
	changed = buttons_draw(c)
	c.surface = whole
	bar_draw(c, bar)
	if g_asks {
		name := pin_name(g_pins[g_pin]) if g_pin >= 0 else ""
		answer := ui.dialog(c, "Delete this pin?", name, "Delete (y)")
		answer_take(answer)
		changed |= answer != .None
	}
	return
}

tile_draw :: proc "contextless" (c: ^ui.Context, tile: Tile, r: draw.Rect) {
	i := cache_find(&g_cache, tile)
	if i >= 0 && g_cache.slots[i].state == .Ready {
		draw.blit(c.surface, r.x, r.y, slot_surface(i), {0, 0, TILE_SIDE, TILE_SIDE})
		return
	}
	is_awaited := i >= 0 && g_cache.slots[i].state == .Awaited
	if i < 0 || is_awaited { // not loaded yet
		if parent, up := parent_find(tile); parent >= 0 {
			_, part := tile_parent(tile, up)
			draw.stretch(c.surface, r, slot_surface(parent), part)
		} else {
			empty_draw(c, r)
		}
		children_draw(c, tile, r)
		if is_awaited && tile_is_fetched(tile) {
			g_waiting = true
			dots_draw(c, r)
		}
		return
	}
	empty_draw(c, r)
	what, color := "", theme.WARN
	switch g_cache.slots[i].state {
	case .None, .Ready, .Awaited:
	case .Missing:    what, color = "No tile", theme.MUTED
	case .Damaged:    what = "Damaged"
	case .Wrong_Size: what = "Not 256x256"
	case .Unreadable: what = "Cannot be read"
	}
	path: [48]u8
	line := ui.line_height(c)
	ui.label(c, {r.x, r.y + r.h / 2 - line, r.w, line}, what, color, .Center)
	ui.label(c, {r.x, r.y + r.h / 2, r.w, line}, fmt.bprintf(path[:], "%i/%i/%i", tile.z, tile.x, tile.y), theme.MUTED, .Center)
}

// After zooming out the tiles of before are still there, smaller and sharper than anything from above.
children_draw :: proc "contextless" (c: ^ui.Context, tile: Tile, r: draw.Rect) {
	#reverse for down in ([?]uint{1, 2}) { // our choice: from there on it would be a look at 64 of them
		if int(tile.z) + int(down) > LEVEL_MOST || !level_there(int(tile.z) + int(down)) {
			continue
		}
		side, n := TILE_SIDE >> down, i32(1) << down
		for i in 0 ..< n * n {
			x, y := i % n, i / n
			slot := cache_find(&g_cache, {tile.z + i32(down), tile.x << down + x, tile.y << down + y})
			if slot >= 0 && g_cache.slots[slot].state == .Ready {
				place := draw.Rect{r.x + int(x) * side, r.y + int(y) * side, side, side}
				draw.stretch(c.surface, place, slot_surface(slot), {0, 0, TILE_SIDE, TILE_SIDE})
			}
		}
	}
}

empty_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	draw.fill(c.surface, r, theme.SURFACE)
	draw.hline(c.surface, r.x, r.y, r.w, theme.BORDER)
	draw.fill(c.surface, {r.x, r.y, 1, r.h}, theme.BORDER)
}

g_waiting: bool // there are dots in the last picture

// Three in the middle, one of them brighter, by turns.
dots_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	bright := int(ipc.now_us() / DOTS_US % 3)
	for i in 0 ..< 3 {
		at := [2]int{r.x + r.w / 2 + (i - 1) * 12, r.y + r.h / 2}
		draw.circle(c.surface, at, 4, theme.SURFACE) // so that they show on any map
		draw.circle(c.surface, at, 3, theme.ACCENT if i == bright else theme.MUTED)
	}
}

slot_surface :: proc "contextless" (slot: int) -> draw.Surface {
	return draw.surface(raw_data(tile_pixels(slot)), TILE_SIDE, TILE_SIDE, TILE_SIDE)
}

// -- Pins --

// Where a pin is seen first from the left, in the view. It is there again for each time around the world. Those that
// are a little outside count too, as their heads and names can be inside.
pin_first :: proc "contextless" (pin: Pin) -> int {
	side := level_side(g_view.z)
	x := int(math.round(point_of(pin.place).x * f64(side))) - view_origin(g_view).x
	return (x + PIN_RADIUS) %% side - PIN_RADIUS
}

pin_y :: proc "contextless" (pin: Pin) -> int {
	return int(math.round(point_of(pin.place).y * f64(level_side(g_view.z)))) - view_origin(g_view).y
}

g_labels: [LABELS_MOST]draw.Rect // the names that are drawn
g_label_count: int

// All heads are below all names. The chosen pin is on top, and its name comes first.
pins_draw :: proc "contextless" (c: ^ui.Context) {
	for i in 0 ..< g_pin_count {
		if i != g_pin {
			pin_heads_draw(c, i)
		}
	}
	g_label_count = 0
	if g_pin >= 0 {
		pin_heads_draw(c, g_pin)
		pin_names_draw(c, g_pin)
	}
	for i in 0 ..< g_pin_count {
		if i != g_pin {
			pin_names_draw(c, i)
		}
	}
	if g_typing == .Pin {
		new := Pin{place = place_of(g_new)}
		for x := pin_first(new); x < g_view.size.x + PIN_RADIUS; x += level_side(g_view.z) {
			pin_draw(c, {g_map.x + x, g_map.y + pin_y(new)}, theme.OK)
		}
	}
}

// Once for each time around the world.
pin_heads_draw :: proc "contextless" (c: ^ui.Context, i: int) {
	for x := pin_first(g_pins[i]); x < g_view.size.x + PIN_RADIUS; x += level_side(g_view.z) {
		pin_draw(c, {g_map.x + x, g_map.y + pin_y(g_pins[i])}, theme.ACCENT if i == g_pin else theme.ERR)
	}
}

// A name that would lie on another one is left out.
pin_names_draw :: proc "contextless" (c: ^ui.Context, i: int) {
	pin := g_pins[i]
	y := pin_y(pin)
	if y < 0 || y > g_view.size.y + PIN_HEIGHT {
		return
	}
	for x := pin_first(pin); x < g_view.size.x + PIN_RADIUS && g_label_count < len(g_labels); x += level_side(g_view.z) {
		r := label_place(c, {g_map.x + x, g_map.y + y}, pin_name(pin))
		if !label_hits(g_labels[:g_label_count], r) {
			g_labels[g_label_count] = r
			g_label_count += 1
			label_draw(c, r, pin_name(pin), theme.FG_HI, theme.ACCENT if i == g_pin else theme.BORDER)
		}
	}
}
// Its point is there.
pin_draw :: proc "contextless" (c: ^ui.Context, at: [2]int, color: u32) {
	head := [2]int{at.x, at.y - PIN_HEIGHT}
	for part in ([2][2]int{{1, 0}, {0, 1}}) { // a border, so that it shows on any map
		more := part.x
		shade := theme.WHITE if more == 1 else color
		draw.triangle(c.surface, {head.x - PIN_RADIUS + 1 - more, head.y + 3}, {head.x + PIN_RADIUS + more, head.y + 3}, {at.x, at.y + more}, shade)
		draw.circle(c.surface, head, PIN_RADIUS + more, shade)
	}
	draw.circle(c.surface, head, 2, theme.WHITE)
}

// To the right of the head, or to the left if there is no room.
label_place :: proc "contextless" (c: ^ui.Context, at: [2]int, name: string) -> (r: draw.Rect) {
	if name == "" {
		return
	}
	r.w = ui.columns(c, min(ui.text_columns(name), NAME_COLUMNS)) + 2 * theme.GAP_IN
	r.h = c.text.height + theme.GAP_IN
	r.x, r.y = at.x + PIN_RADIUS + theme.GAP_IN, at.y - PIN_HEIGHT - r.h / 2
	if left := at.x - PIN_RADIUS - theme.GAP_IN - r.w; r.x + r.w > g_map.x + g_map.w && left >= g_map.x {
		r.x = left
	}
	return
}

label_hits :: proc "contextless" (labels: []draw.Rect, r: draw.Rect) -> bool {
	for other in labels {
		if !draw.is_empty(draw.intersect(other, r)) {
			return true
		}
	}
	return draw.is_empty(r)
}

label_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, text: string, color, border: u32) {
	draw.rounded_rect(c.surface, r, theme.GAP_IN, border)
	draw.rounded_rect(c.surface, draw.inset(r, 1), theme.GAP_IN - 1, theme.SURFACE)
	ui.label(c, {r.x + theme.GAP_IN, r.y, r.w - 2 * theme.GAP_IN, r.h}, text, color)
}

// -- What lies on the map --

// A small cross: the keys zoom and add there.
middle_draw :: proc "contextless" (c: ^ui.Context, at: [2]int) {
	x, y := g_map.x + at.x, g_map.y + at.y
	ARM :: 7
	draw.fill(c.surface, {x - ARM - 1, y - 1, 2 * ARM + 3, 3}, theme.BG)
	draw.fill(c.surface, {x - 1, y - ARM - 1, 3, 2 * ARM + 3}, theme.BG)
	draw.fill(c.surface, {x - ARM, y, 2 * ARM + 1, 1}, theme.FG_HI)
	draw.fill(c.surface, {x, y - ARM, 1, 2 * ARM + 1}, theme.FG_HI)
}

g_credit: draw.Rect // where that is, if it can be clicked

// To whom the map is owed, or nothing if nobody said.
credit_text :: proc "contextless" () -> string {
	if g_attribution_count > 0 {
		return string(g_attribution[:g_attribution_count])
	}
	return STREAM_CREDIT if g_streams else ""
}

// At the left, as the raven of the guide sits at the right, and this has to be seen. [doc:services/51-maps#51] (51.10)
attribution_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	g_credit = {}
	text := credit_text()
	if text == "" {
		return
	}
	w := min(ui.columns(c, ui.text_columns(text)) + 2 * theme.GAP_IN, area.w)
	h := c.text.height + theme.GAP_IN
	r := draw.Rect{area.x, area.y + area.h - h, w, h}
	label_draw(c, r, text, theme.FG, theme.BORDER)
	if g_streams {
		g_credit = r // a click tells more
	}
}

// How long a round distance is here. It is another one further north, so it goes by the middle of the window.
scale_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	SPAN :: 120 // pixels at most, our choice
	below := c.text.height + theme.GAP_IN if credit_text() != "" else 0
	if area.w < SPAN + 60 || area.h < BUTTONS_FROM {
		return
	}
	lat := place_of(g_view.center).lat
	each := math.TAU * RADIUS * math.cos(math.radians(lat)) / f64(level_side(g_view.z)) // meters in a pixel
	round := 1.0
	for ten := 1.0; ten < 1e8; ten *= 10 {
		for step in ([3]f64{1, 2, 5}) {
			round = step * ten if step * ten <= each * SPAN else round
		}
	}
	text: ui.Phrase
	distance_add(&text, round)
	w := int(round / each)
	box := draw.Rect{area.x + theme.GAP_IN, area.y + area.h - below - c.text.height - 12, max(w, ui.columns(c, text.count)) + 12, c.text.height + 8}
	draw.rounded_rect(c.surface, box, theme.GAP_IN, theme.SURFACE)
	ui.label(c, {box.x + 6, box.y, box.w - 12, c.text.height}, ui.phrase_text(&text), theme.FG)
	draw.fill(c.surface, {box.x + 6, box.y + box.h - 4, w, 2}, theme.FG_HI)
}

// Of both together. Empty if there is no room.
buttons_rect :: proc "contextless" () -> draw.Rect {
	if g_map.h < BUTTONS_FROM || g_map.w < BUTTONS_FROM {
		return {}
	}
	return {g_map.x + g_map.w - BUTTON_SIDE - theme.GAP_OUT, g_map.y + theme.GAP_OUT, BUTTON_SIDE, 2 * BUTTON_SIDE + theme.GAP_IN}
}

buttons_draw :: proc "contextless" (c: ^ui.Context) -> (changed: bool) {
	rest := buttons_rect()
	for text, i in ([2]string{"+", "-"}) {
		by := 1 - 2 * i
		r := draw.split_top(&rest, BUTTON_SIDE)
		draw.split_top(&rest, theme.GAP_IN)
		can := level_next(g_view.z, by) >= 0
		draw.rounded_rect(c.surface, r, theme.RADIUS, theme.BORDER)
		draw.rounded_rect(c.surface, draw.inset(r, 1), theme.RADIUS - 1, theme.SURFACE)
		if ui.button(c, r, text, color = theme.FG_HI if can else theme.MUTED) && can {
			zoom_middle(by)
			changed = true
		}
	}
	return
}

// -- The rest of the window --

bar_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	r := r
	if g_message != "" {
		ui.label(c, r, g_message, theme.OK if g_message_good else theme.ERR)
		return
	}
	if g_typing != .None {
		hints := draw.split_right(&r, ui.columns(c, 26) if r.w >= ui.columns(c, 60) else 0)
		ui.text_input(c, r, ("Go to: " if g_typing == .Goal else "Name of the pin: " if r.w >= ui.columns(c, 40) else "Name: "), &g_typed)
		hints_draw(c, hints, type_hints[:])
		return
	}
	if g_ruler.on {
		ruler_bar_draw(c, r)
		return
	}
	if g_started {
		point := point_meant()
		place := place_of(point)
		text: ui.Phrase
		degrees_add(&text, place.lat, " N", " S")
		ui.phrase_add(&text, "  ")
		degrees_add(&text, place.lon, " E", " W")
		ui.label(c, draw.split_left(&r, ui.columns(c, PLACE_COLUMNS)), ui.phrase_text(&text))
		level: [48]u8
		if r.w >= ui.columns(c, TILE_FROM) { // the file with what is there
			tile, _ := tile_at(point, g_view.z)
			ui.label(c, draw.split_left(&r, ui.columns(c, 21)), fmt.bprintf(level[:], "%i/%i/%i", tile.z, tile.x, tile.y), theme.ACCENT)
		} else {
			ui.label(c, draw.split_left(&r, ui.columns(c, 5)), fmt.bprintf(level[:], "z%i", g_view.z), theme.ACCENT)
		}
	}
	if badge := "The server refuses us" if g_refused != 0 else "Offline" if is_offline() else ""; badge != "" {
		ui.label_next(c, &r, badge, theme.WARN)
		draw.split_left(&r, ui.columns(c, 2))
	}
	hints_draw(c, r, look_hints[:] if g_started else {"R look again", "q quit"})
}

hints_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, hints: []string) {
	r := r
	for hint in hints {
		if ui.columns(c, len(hint)) > r.w {
			break
		}
		ui.label_next(c, &r, hint, theme.MUTED_HI)
		draw.split_left(&r, ui.columns(c, 2))
	}
}

degrees_add :: proc "contextless" (p: ^ui.Phrase, value: f64, above, below: string) {
	buffer: [32]u8
	ui.phrase_add(p, string(buffer[:degrees_write(buffer[:], abs(value))]), below if value < 0 else above)
}

// What to do as long as there is no map.
guide_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	COLUMNS :: [2]int{34, 62} // in a narrow window, and else
	Line :: struct {
		text:  string,
		color: u32,
	}
	where_buffer: [ipc.PATH_BYTES_MOST + 32]u8
	place := "a folder: open maps from the launcher"
	if app.g_folder_count > 0 {
		f := &app.g_folders[0]
		place = fmt.bprintf(where_buffer[:], "%i:/%s", f.volume, string(f.root[:f.root_count]))
	}
	short := [?]Line {
		{"There is no map yet", theme.FG_HI},
		{"Tiles of 256x256 pixels go", theme.FG},
		{"into this folder:", theme.FG},
		{place, theme.ACCENT},
		{"", 0},
		{"<zoom>/<x>/<y>.png or .jpg", theme.FG},
		{"pins.txt: lat lon name", theme.FG},
		{"attribution.txt: its maker", theme.FG},
	}
	long := [?]Line {
		{"There is no map yet", theme.FG_HI},
		{"Put tiles of 256x256 pixels, PNG or JPEG, into", theme.FG},
		{place, theme.ACCENT},
		{"", 0},
		{"<zoom>/<x>/<y>.png   for example 3/4/2.png", theme.FG},
		{"pins.txt             51.5074 -0.1278 London", theme.FG},
		{"attribution.txt      who made the map", theme.FG},
		{"", 0},
		{"Zoom 0 is the world in one tile, and each level", theme.MUTED_HI},
		{"has twice as many each way. y counts from the north.", theme.MUTED_HI},
	}
	columns, lines := COLUMNS, long[:]
	line, wide := ui.line_height(c), columns[1]
	if area.w < ui.columns(c, wide - 6) { // which is still enough for the text
		lines, wide = short[:], columns[0]
	}
	w := min(ui.columns(c, wide), area.w)
	h := min(len(lines) * line + 4 * theme.PADDING, area.h)
	inside := draw.inset(ui.panel(c, {area.x + (area.w - w) / 2, area.y + (area.h - h) / 2, w, h}), theme.PADDING)
	for text in lines {
		row := ui.line_take(c, &inside)
		if row.h < line {
			break
		}
		ui.label(c, row, text.text, text.color, .Tail if text.text == place else .Left)
	}
}
