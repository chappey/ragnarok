package files

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:theme"
import "lib:ui"

// The order of a folder, and the small menu that chooses it. Services 23.14

Sort :: enum u8 {
	Name,
	Size,
	Modified,
	Extension,
}

@(rodata)
SORT_NAMES := [Sort]string{.Name = "Name", .Size = "Size", .Modified = "Modified", .Extension = "Extension"}
@(rodata)
SORT_KEYS := [Sort]string{.Name = "n", .Size = "s", .Modified = "m", .Extension = "e"}

g_sort_list: ui.List

// Folders come first either way. What is alike goes by name, from the first on, so that the order is always the same.
entry_before :: proc "contextless" (a, b: ^Entry, sort: Sort, descending: bool) -> bool {
	if a.is_folder != b.is_folder {
		return a.is_folder
	}
	x, y := (b if descending else a), (a if descending else b)
	switch sort {
	case .Name:
		return name_before(ui.field_text(&x.name), ui.field_text(&y.name))
	case .Size:
		if x.size != y.size && !a.is_folder { // no size of a folder is shown
			return x.size < y.size
		}
	case .Modified:
		if x.modified != y.modified {
			return x.modified < y.modified
		}
	case .Extension:
		p, q := ending_of(ui.field_text(&x.name)), ending_of(ui.field_text(&y.name))
		if !a.is_folder && !fmt.equal_fold(p, q) {
			return fmt.before_fold(p, q)
		}
	}
	return name_before(ui.field_text(&a.name), ui.field_text(&b.name))
}

// As people count: 2 in front of 10.
name_before :: proc "contextless" (a, b: string) -> bool {
	if fmt.before_natural(a, b) {
		return true
	}
	return !fmt.before_natural(b, a) && a < b
}

// Where the ending of a name begins, with its point, or the end of the name. One in front makes a hidden file.
ending_at :: proc "contextless" (name: string) -> int {
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			return i
		}
	}
	return len(name)
}

ending_of :: proc "contextless" (name: string) -> string {
	return name[min(ending_at(name) + 1, len(name)):]
}

// -- The menu --

sort_ask :: proc "contextless" () {
	if g.at == TOP {
		message_set("Open a folder first")
		return
	}
	g_mode = .Sort
	g_sort_list = {count = len(Sort), picked = int(g.sort)}
}

sort_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case 'n': sort_set(.Name)
	case 's': sort_set(.Size)
	case 'm': sort_set(.Modified)
	case 'e': sort_set(.Extension)
	case 'r': sort_set(g.sort)
	case '\n': sort_set(Sort(g_sort_list.picked))
	case 'q', keys.ESCAPE: g_mode = .List
	case: ui.list_key(&g_sort_list, key)
	}
}

// The one that it is already turns around. New is first by date and large first by size, as that is what one looks for.
sort_set :: proc "contextless" (sort: Sort) {
	g_mode = .List
	g.descending = !g.descending if sort == g.sort else sort == .Size || sort == .Modified
	g.sort = sort
	g_view.sort, g_view.descending = g.sort, g.descending
	entries_order()
	filter_apply()
	view_keep()
}

// For Name, Size and the like above a list: what is clicked there. False if nothing was.
sort_head_draw :: proc "contextless" (r: draw.Rect, text: string, sort: Sort, align := ui.Align.Left) -> bool {
	if g.sort != sort {
		ui.label(&g_ui, r, text, theme.MUTED_HI, align)
	} else {
		phrase: ui.Phrase
		ui.phrase_add(&phrase, text, " -" if g.descending else " +")
		ui.label(&g_ui, r, ui.phrase_text(&phrase), theme.ACCENT, align)
	}
	return ui.clicked(&g_ui, r) && g_mode == .List && g_job.what == ""
}

// Returns what was clicked, for after the picture.
sort_draw :: proc "contextless" () -> (sort: Sort, ok: bool) {
	area := popup_begin(34, len(Sort) + 3)
	ui.label(&g_ui, ui.line_take(&g_ui, &area), "Sort by", theme.FG_HI)
	about := draw.split_bottom(&area, ui.line_height(&g_ui))
	ui.label(&g_ui, about, "r turns it around", theme.MUTED_HI)
	rows, click := ui.list(&g_ui, area, &g_sort_list)
	for row, index in ui.list_row(&rows) {
		row, each := row, Sort(index)
		ui.label_next(&g_ui, &row, SORT_KEYS[each], theme.ACCENT)
		draw.split_left(&row, ui.columns(&g_ui, 2))
		ui.label(&g_ui, row, SORT_NAMES[each], theme.FG)
		if each == g.sort {
			ui.label(&g_ui, row, "descending" if g.descending else "ascending", theme.MUTED_HI, .Right)
		}
	}
	return Sort(clamp(g_sort_list.picked, 0, len(Sort) - 1)), click != .None
}

// -- What tells about a file in words --

// 1.4 MiB
size_add :: proc "contextless" (p: ^ui.Phrase, bytes: u64) {
	if bytes < 1024 {
		ui.phrase_number(p, bytes)
		ui.phrase_add(p, " byte" if bytes == 1 else " bytes")
		return
	}
	@(static, rodata) units := [6]string{" KiB", " MiB", " GiB", " TiB", " PiB", " EiB"}
	unit, i := u64(1024), 0
	for i < len(units) - 1 && bytes / unit >= 1024 {
		unit *= 1024
		i += 1
	}
	ui.phrase_number(p, bytes / unit)
	if bytes / unit < 100 {
		ui.phrase_add(p, ".")
		ui.phrase_number(p, bytes % unit / (unit / 32) * 10 / 32) // in this order it fits in 64 bits
	}
	ui.phrase_add(p, units[i])
}

kind_text :: proc "contextless" (name: string, is_folder: bool) -> string {
	if is_folder {
		return "Folder"
	}
	Ending :: struct {
		ending, kind: string,
	}
	@(static, rodata) KINDS := [?]Ending {
		{".png", "PNG picture"}, {".jpg", "JPEG picture"}, {".jpeg", "JPEG picture"}, {".gif", "GIF picture"}, {".webp", "WebP picture"},
		{".svg", "SVG drawing"}, {".ico", "Icon"}, {".pdf", "PDF document"}, {".epub", "Book"}, {".md", "Markdown text"}, {".txt", "Text"},
		{".odin", "Odin program"}, {".html", "Web page"}, {".htm", "Web page"}, {".css", "Style sheet"}, {".json", "JSON data"}, {".ini", "Settings"},
		{".zip", "ZIP archive"}, {".mp3", "MP3 audio"}, {".flac", "FLAC audio"}, {".wav", "WAV audio"}, {".mkv", "Matroska video"}, {".m3u", "Playlist"}, {".m3u8", "Playlist"},
		{".sheet", "Spreadsheet"}, {".csv", "CSV table"}, {".tsv", "TSV table"}, {".xlsx", "Workbook"}, {".xlsm", "Workbook"}, {".docx", "Text document"}, {".docm", "Text document"}, {".wad", "DOOM game data"}, {".exe", "Program"}, {".wasm", "WebAssembly module"}, {".rk", "Shell script"}, {".typ", "Typst text"},
	}
	for k in KINDS {
		if fmt.ends_fold(name, k.ending) {
			return k.kind
		}
	}
	@(static) other: [NAME_MOST + 8]u8
	ending := ending_of(name)
	return fmt.bprintf(other[:], "%s file", ending) if ending != "" && !ipc.has(ending, ' ') else "File"
}
