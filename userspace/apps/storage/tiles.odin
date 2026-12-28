package storage

import "lib:draw"
import "lib:dsa"

/*
A map of rectangles, each as large as what it stands for. The items of a folder fill its rectangle in rows that are as
near to squares as they get: Bruls, Huizing and van Wijk, "Squarified Treemaps". Each cut is rounded from what is left, so
the tiles of a folder meet everywhere, never overlap, and have all of its pixels. It knows nothing of a window.
*/

TILES_MOST  :: 8192 // our choice
AREA_LEAST  :: 24 // pixels: what is smaller becomes one tile with all others of that folder that are
SPLIT_LEAST :: 16 // pixels, each way: a smaller folder shows nothing of what is in it
#assert(TILES_MOST >= 2 * LARGE_MOST)

@(private = "file")
LARGE_MOST :: 4096 // our choice: tiles of the least area that there is room for. More pixels make that larger

What :: enum u8 {
	Folder, // `at` is its number
	File, // in g_files
	Kept, // in g_kept
	Rest, // the files of one kind that are in none of these
	Moved, // to the trash after all was read
	Small, // `count` items that are too small to be seen
}

Item :: struct {
	size:  u64,
	at:    i32,
	count: i32,
	what:  What,
	kind:  Kind,
}

Tile :: struct {
	using item: Item,
	r:          draw.Rect,
	folder:     i32, // that it is in, or NONE
	depth:      i32,
	is_split:   bool, // others lie in it, and come later in the table
	has_title:  bool,
}

g_tiles: []Tile // see table_fit
g_tile_count: int
@(private = "file")
g_items: []Item // of one folder. It has either files of g_files or of g_kept
@(private = "file")
g_kept_order: [KEPT_MOST]u16 // by folder
@(private = "file")
g_kept_there: int

// The largest first. What is as large comes in the order of the tables, which stays.
@(private = "file")
item_before :: proc "contextless" (a, b: ^Item) -> bool {
	if a.size != b.size {
		return a.size > b.size
	}
	return a.what < b.what if a.what != b.what else a.at < b.at if a.at != b.at else a.kind < b.kind
}

// Lays out what is in a folder, or with NONE all that were given. `title` is how high the name of a folder is, and
// `title_width` how wide the folder has to be for that. `has_files`: g_files has all of this folder.
map_lay :: proc "contextless" (folder: int, r: draw.Rect, title, title_width: int, has_files: bool) {
	g_tile_count = 0
	if draw.is_empty(r) {
		return
	}
	g_kept_there = 0
	for k, i in g_kept[:g_kept_count] {
		if k.folder != NONE {
			g_kept_order[g_kept_there] = u16(i)
			g_kept_there += 1
		}
	}
	dsa.sort(g_kept_order[:g_kept_there], proc "contextless" (a, b: ^u16) -> bool {
		x, y := g_kept[a^].folder, g_kept[b^].folder
		return x < y if x != y else a^ < b^
	})
	least := max(AREA_LEAST, r.w * r.h / LARGE_MOST)
	tiles_fill(folder, 0, r, least, has_files)
	for at := 0; at < g_tile_count; at += 1 { // the table is the queue
		t := &g_tiles[at]
		if t.what != .Folder {
			continue
		}
		inside := draw.inset(t.r, 2)
		has_title := inside.h >= 3 * title && inside.w >= title_width
		if has_title {
			draw.split_top(&inside, title)
		}
		if inside.w >= SPLIT_LEAST && inside.h >= SPLIT_LEAST && tiles_fill(int(t.at), int(t.depth) + 1, inside, least, false) {
			g_tiles[at].is_split, g_tiles[at].has_title = true, has_title // the table may have moved
		}
	}
}

@(private = "file")
items_find :: proc "contextless" (folder: int, has_files: bool) -> (count: int) {
	first, end := 0, 0
	if folder == NONE {
		for end < len(g_folders) && end < g_folder_count && g_folders[end].parent == NONE {
			end += 1
		}
	} else {
		first, end = folders_in(folder)
	}
	table_fit(&g_items, end - first + max(g_file_count, g_kept_there) + len(Kind) + 1)
	for at in first ..< end {
		if f := &g_folders[at]; !f.is_removed && f.size > 0 {
			g_items[count] = {size = f.size, at = i32(at), what = .Folder}
			count += 1
		}
	}
	if folder == NONE {
		return
	}
	rest := g_kinds[folder]
	if has_files {
		for &f, i in g_files[:g_file_count] {
			if f.size > 0 {
				g_items[count] = {size = f.size, at = i32(i), what = .File, kind = f.kind}
				count += 1
				rest[f.kind] -= min(f.size, rest[f.kind])
			}
		}
	} else {
		low, high := 0, g_kept_there
		for low < high {
			middle := (low + high) / 2
			if int(g_kept[g_kept_order[middle]].folder) < folder {
				low = middle + 1
			} else {
				high = middle
			}
		}
		for i in g_kept_order[low:g_kept_there] {
			k := &g_kept[i]
			if int(k.folder) != folder {
				break
			}
			g_items[count] = {size = k.size, at = i32(i), what = .Kept, kind = k.kind}
			count += 1
			rest[k.kind] -= min(k.size, rest[k.kind])
		}
	}
	for size, kind in rest {
		if size > 0 {
			g_items[count] = {size = size, what = .Rest, kind = kind}
			count += 1
		}
	}
	known: u64
	for item in g_items[:count] {
		known = size_add(known, item.size)
	}
	if whole := g_folders[folder].size; whole > known {
		g_items[count] = {size = whole - known, what = .Moved, kind = .Other}
		count += 1
	}
	return
}

// False if there is nothing in it, or no room in the table.
@(private = "file")
tiles_fill :: proc "contextless" (folder, depth: int, r: draw.Rect, least: int, has_files: bool) -> bool {
	count := items_find(folder, has_files)
	if count == 0 {
		return false
	}
	dsa.sort(g_items[:count], item_before)
	whole: u64
	for item in g_items[:count] {
		whole = size_add(whole, item.size)
	}
	shift := uint(0) // so that no product with an area is too large
	for whole >> shift >= 1 << 32 {
		shift += 1
	}
	// What is too small to be seen, which are the last ones, becomes one.
	area, large := u64(r.w * r.h), 0
	for large < count && (g_items[large].size >> shift) * area >= u64(least) * (whole >> shift) {
		large += 1
	}
	if count - large > 1 {
		small := Item{what = .Small, count = i32(count - large)}
		for item in g_items[large:count] {
			small.size = size_add(small.size, item.size)
		}
		g_items[large] = small
		count = large + 1
	}
	if count > TILES_MOST - g_tile_count {
		return false
	}
	table_fit(&g_tiles, g_tile_count + count)
	return items_place(g_items[:count], shift, folder, depth, r)
}

@(private = "file")
items_place :: proc "contextless" (items: []Item, shift: uint, folder, depth: int, r: draw.Rect) -> (any: bool) {
	rest, area := u64(0), r
	for item in items {
		rest += item.size >> shift
	}
	for first := 0; first < len(items) && rest > 0 && !draw.is_empty(area); {
		// How many go into the next row, across the shorter side: as long as that makes the worst one of it no worse
		is_tall := area.h > area.w
		side, long := min(area.w, area.h), max(area.w, area.h)
		sum, end, worst := u64(0), first, max(f64)
		most, fewest := u64(0), max(u64)
		for end < len(items) {
			value := items[end].size >> shift
			most, fewest = max(most, value), min(fewest, value)
			new := sum + value
			if new > 0 {
				thick := f64(long) * f64(new) / f64(rest)
				longest, shortest := f64(side) * f64(most) / f64(new), f64(side) * f64(fewest) / f64(new)
				ratio := max(longest / thick, thick / max(shortest, 1e-9))
				if ratio > worst {
					break
				}
				worst = ratio
			}
			sum = new
			end += 1
		}
		thick := long
		if end < len(items) && sum < rest {
			thick = clamp(int((u64(long) * sum + rest / 2) / rest), 1, max(long - 1, 1)) // so that what is thin can still be seen
		}
		row := draw.split_top(&area, thick) if is_tall else draw.split_left(&area, thick)
		before := u64(0)
		for item in items[first:end] {
			after := before + item.size >> shift
			if sum == 0 {
				break
			}
			from, to := int(u64(side) * before / sum), int(u64(side) * after / sum)
			before = after
			place := draw.Rect{row.x + from, row.y, to - from, row.h} if is_tall else draw.Rect{row.x, row.y + from, row.w, to - from}
			if !draw.is_empty(place) {
				g_tiles[g_tile_count] = {item = item, r = place, folder = i32(folder), depth = i32(depth)}
				g_tile_count += 1
				any = true
			}
		}
		rest -= sum
		first = end
	}
	return
}

// The innermost tile at a place, or NONE
tile_at :: proc "contextless" (at: [2]int) -> int {
	for i := g_tile_count - 1; i >= 0; i -= 1 {
		if draw.contains(g_tiles[i].r, at) {
			return i
		}
	}
	return NONE
}