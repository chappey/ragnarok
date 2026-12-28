package storage

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/theme"

/*
Draws the map of tiles.odin. The picture of it is kept, so the pointer only puts a frame on it: a new one is made when
there is something else to show, or the window has another size.
*/

@(private = "file")
g_picture: ipc.Buffer
@(private = "file")
g_made: struct { // for what
	area:  draw.Rect,
	theme: theme.Name,
	text:  i32,
	is_ok: bool,
}
@(private = "file")
g_hover := NONE // the tile in the last picture

// After the sums or the folder have changed
map_forget :: proc "contextless" () {
	g_made.is_ok = false
	g_hover = NONE
}

// True if the pointer is on another tile than in the last picture.
map_touched :: proc "contextless" () -> bool {
	return g_as_map && g_made.is_ok && g_asks == .None && tile_at(g_ui.pointer) != g_hover
}

tile_name :: proc "contextless" (t: ^Tile) -> (text: ui.Phrase) {
	switch t.what {
	case .Folder:
		ui.phrase_add(&text, path_full(int(t.at)) if t.folder == NONE else folder_name(int(t.at)))
	case .File: ui.phrase_add(&text, file_name(int(t.at)))
	case .Kept: ui.phrase_add(&text, kept_name(&g_kept[t.at]))
	case .Moved: ui.phrase_add(&text, "Moved to the trash")
	case .Rest: ui.phrase_add(&text, "Smaller files: ", KIND_NAMES[t.kind])
	case .Small:
		ui.phrase_number(&text, u64(t.count))
		ui.phrase_add(&text, " more")
	}
	return
}

// The tile that was clicked, or NONE
map_draw :: proc "contextless" (area: draw.Rect) -> (clicked: int) {
	c := &g_ui
	if draw.is_empty(area) {
		g_tile_count, g_hover = 0, NONE
		return NONE
	}
	if !g_made.is_ok || g_made.area != area || g_made.theme != theme.g_name || g_made.text != c.text.size {
		has_files := g_open != NONE && !g_files_due && !g_listing.shows
		map_lay(g_open, area, c.text.height + 2, ui.columns(c, 6), has_files)
		ipc.buffer_fit(&g_picture, area.w * area.h)
		g_made = {area, theme.g_name, c.text.size, true}
		// The tiles have their places in the window, so the picture begins that much earlier.
		surface := c.surface
		c.surface = {g_picture.pixels, area.w, area.w, area.h, {0, 0, area.w, area.h}}
		draw.fill(c.surface, c.surface.clip, theme.SURFACE)
		for &t in g_tiles[:g_tile_count] {
			tile_draw(&t, {t.r.x - area.x, t.r.y - area.y, t.r.w, t.r.h})
		}
		c.surface = surface
	}
	draw.blit(c.surface, area.x, area.y, draw.surface(g_picture.pixels, area.w, area.w, area.h), {0, 0, area.w, area.h})
	if g_tile_count == 0 {
		return NONE
	}
	if g_list.count > 0 {
		row := g_rows[g_list.picked]
		for &t in g_tiles[:g_tile_count] {
			if t.depth > 0 {
				break
			}
			if row < FOLDERS_MOST && t.what == .Folder && t.at == row || row >= FOLDERS_MOST && t.what == .File && t.at == row - FOLDERS_MOST {
				draw.stroke(c.surface, t.r, 2, theme.ACCENT)
			}
		}
	}
	g_hover = tile_at(c.pointer)
	if g_hover != NONE {
		draw.stroke(c.surface, g_tiles[g_hover].r, 2, theme.FG_HI)
		if ui.clicked(c, area) && tile_at(c.pressed_at) == g_hover {
			return g_hover
		}
	}
	return NONE
}

@(private = "file")
tile_draw :: proc "contextless" (t: ^Tile, r: draw.Rect) {
	c, to := &g_ui, g_ui.surface
	line := c.text.height
	if t.what == .Folder {
		draw.fill(to, r, theme.BG)
		ground := draw.blend_plain(theme.SURFACE, theme.ACCENT, 22 if t.depth % 2 == 0 else 48)
		draw.fill(to, draw.inset(r, 1) if min(r.w, r.h) > 3 else r, ground)
		if t.is_split && !t.has_title {
			return
		}
	} else {
		color := draw.blend_plain(theme.SURFACE, theme.MUTED, 60) if t.what == .Small else kind_color(t.kind)
		inside := r
		if r.w > 3 && r.h > 3 {
			draw.fill(to, r, theme.BG)
			inside.w -= 1
			inside.h -= 1
		}
		for y in 0 ..< inside.h { // light from above
			draw.hline(to, inside.x, inside.y + y, inside.w, draw.blend_plain(theme.BG, color, u32(165 - 75 * y / inside.h)))
		}
	}
	if r.w < ui.columns(c, 4) || r.h < line + 4 {
		return
	}
	place := draw.inset(r, theme.GAP_IN)
	place.y, place.h = r.y + 2, r.h - 4
	name, size := tile_name(t), size_text(t.size, false)
	head := draw.split_top(&place, line)
	size_width := ui.columns(c, ui.text_columns(ui.phrase_text(&size)))
	if t.what == .Folder {
		if head.w >= size_width + ui.columns(c, 8) {
			ui.label(c, draw.split_right(&head, size_width), ui.phrase_text(&size), theme.MUTED_HI, .Right)
			draw.split_right(&head, c.text.width)
		}
		ui.label(c, head, ui.phrase_text(&name), theme.FG_HI)
		return
	}
	ui.label(c, head, ui.phrase_text(&name), theme.FG_HI)
	if place.h >= line && place.w >= size_width {
		ui.label(c, draw.split_top(&place, line), ui.phrase_text(&size), theme.FG)
	}
}

// What is under the pointer, or else picked: where it is, its size, and its share of what is on show
map_head_draw :: proc "contextless" (r: draw.Rect) {
	c, rest := &g_ui, r
	size: u64
	name: ui.Phrase
	where_ := ""
	kind := ""
	if g_hover != NONE && g_hover < g_tile_count {
		t := &g_tiles[g_hover]
		size, name = t.size, tile_name(t)
		if t.folder != NONE {
			where_ = path_full(int(t.folder))
		}
		kind = KIND_NAMES[t.kind] if t.what == .File || t.what == .Kept else ""
	} else if g_list.count > 0 {
		row := g_rows[g_list.picked]
		size = row_size(row)
		ui.phrase_add(&name, path_full(int(row)) if g_open == NONE else row_name(row))
	} else {
		return
	}
	text := size_text(size, false)
	share := share_of(size, whole_size())
	ui.phrase_add(&text, "  ")
	ui.phrase_number(&text, share / 10)
	ui.phrase_add(&text, ".")
	ui.phrase_number(&text, share % 10)
	ui.phrase_add(&text, "%")
	ui.label(c, draw.split_right(&rest, ui.columns(c, text.count + 1)), ui.phrase_text(&text), theme.FG_HI, .Right)
	if width := ui.columns(c, len(kind) + 2); kind != "" && rest.w >= width + ui.columns(c, 40) {
		ui.label(c, draw.split_right(&rest, width), kind, theme.MUTED_HI, .Right)
	}
	name_width := ui.columns(c, ui.text_columns(ui.phrase_text(&name)))
	if where_ != "" && rest.w >= name_width + ui.columns(c, 12) {
		folder := rest
		folder.w = min(rest.w - name_width - c.text.width, ui.columns(c, ui.text_columns(where_)))
		end := ui.label(c, folder, where_, theme.MUTED_HI, .Tail)
		draw.split_left(&rest, end - rest.x)
		if where_[len(where_) - 1] != '/' {
			ui.label_next(c, &rest, "/", theme.MUTED_HI)
		}
	}
	ui.label(c, rest, ui.phrase_text(&name), theme.FG_HI)
}

legend_width :: proc "contextless" () -> (columns: int) {
	for name in KIND_NAMES {
		columns += len(name) + 4
	}
	return
}

legend_draw :: proc "contextless" (r: draw.Rect) {
	c, rest := &g_ui, r
	side := c.text.width
	for name, kind in KIND_NAMES {
		mark := draw.split_left(&rest, 2 * side)
		draw.rounded_rect(c.surface, {mark.x, mark.y + (mark.h - side) / 2, side, side}, 2, kind_color(kind))
		ui.label_next(c, &rest, name, theme.MUTED_HI)
		draw.split_left(&rest, 2 * side)
	}
}