package storage

import "lib:draw"
import "lib:strings"
import "lib:ui/theme"

// What files are for, by how their names end: how much of each there is in every folder, and the largest files of all, so
// that a map can show what is deep below without all names in memory.

Kind :: enum u8 {
	Document,
	Picture,
	Audio,
	Video,
	Archive,
	Source,
	Program,
	Other,
}

@(rodata)
KIND_NAMES := [Kind]string {
	.Document = "Documents",
	.Picture  = "Pictures",
	.Audio    = "Audio",
	.Video    = "Videos",
	.Archive  = "Archives",
	.Source   = "Source",
	.Program  = "Programs",
	.Other    = "Other",
}

kind_color :: proc "contextless" (kind: Kind) -> u32 {
	switch kind { // the code colors of some themes are too much alike
	case .Document: return theme.ACCENT
	case .Picture:  return draw.blend_plain(theme.ACCENT, theme.OK, 150)
	case .Audio:    return theme.CODE_CONSTANT
	case .Video:    return theme.ERR
	case .Archive:  return theme.WARN
	case .Source:   return theme.OK
	case .Program:  return draw.blend_plain(theme.ERR, theme.WARN, 128)
	case .Other:
	}
	return draw.blend_plain(theme.BG, theme.MUTED, 200)
}

kind_of :: proc "contextless" (name: string) -> Kind {
	Ending :: struct {
		ending: string,
		kind:   Kind,
	}
	@(static, rodata) ENDINGS := [?]Ending {
		{"pdf", .Document}, {"epub", .Document}, {"txt", .Document}, {"md", .Document}, {"doc", .Document}, {"docx", .Document}, {"odt", .Document},
		{"xls", .Document}, {"xlsx", .Document}, {"csv", .Document}, {"tsv", .Document}, {"sheet", .Document}, {"ppt", .Document}, {"pptx", .Document}, {"rtf", .Document}, {"log", .Document},
		{"png", .Picture}, {"jpg", .Picture}, {"jpeg", .Picture}, {"gif", .Picture}, {"webp", .Picture}, {"svg", .Picture}, {"ico", .Picture},
		{"bmp", .Picture}, {"tif", .Picture}, {"tiff", .Picture}, {"heic", .Picture}, {"raw", .Picture}, {"psd", .Picture},
		{"flac", .Audio}, {"wav", .Audio}, {"mp3", .Audio}, {"ogg", .Audio}, {"opus", .Audio}, {"m4a", .Audio}, {"aac", .Audio}, {"mid", .Audio},
		{"mkv", .Video}, {"mp4", .Video}, {"webm", .Video}, {"avi", .Video}, {"mov", .Video}, {"m4v", .Video}, {"mpg", .Video}, {"ts", .Video},
		{"zip", .Archive}, {"7z", .Archive}, {"rar", .Archive}, {"gz", .Archive}, {"xz", .Archive}, {"zst", .Archive}, {"tar", .Archive}, {"bz2", .Archive},
		{"iso", .Archive}, {"img", .Archive}, {"vhdx", .Archive}, {"cab", .Archive}, {"wad", .Archive}, {"tgz", .Archive},
		{"odin", .Source}, {"c", .Source}, {"h", .Source}, {"cpp", .Source}, {"hpp", .Source}, {"cs", .Source}, {"java", .Source}, {"js", .Source},
		{"rs", .Source}, {"go", .Source}, {"zig", .Source}, {"py", .Source}, {"css", .Source}, {"html", .Source}, {"htm", .Source}, {"json", .Source},
		{"xml", .Source}, {"toml", .Source}, {"yaml", .Source}, {"yml", .Source}, {"ini", .Source}, {"sh", .Source}, {"ps1", .Source}, {"rk", .Source},
		{"exe", .Program}, {"dll", .Program}, {"efi", .Program}, {"sys", .Program}, {"so", .Program}, {"wasm", .Program}, {"lib", .Program},
		{"obj", .Program}, {"o", .Program}, {"a", .Program}, {"pdb", .Program}, {"bin", .Program}, {"msi", .Program},
	}
	ending := ""
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			ending = name[i + 1:]
			break
		}
	}
	if ending == "" || len(ending) > 4 {
		return .Other
	}
	for e in ENDINGS {
		if len(e.ending) == len(ending) && strings.equal_fold(e.ending, ending) {
			return e.kind
		}
	}
	return .Other
}

Kind_Sizes :: [Kind]u64

g_kinds: []Kind_Sizes // of the files in each folder, without those in its folders

// -- The largest files of all --

KEPT_MOST       :: 8192 // our choice: smaller ones are hardly to be seen on a map of everything
KEPT_NAME_BYTES :: 50 // our choice: more is seldom in sight

Kept :: struct {
	size:       u64,
	folder:     i32, // or NONE: it is gone
	kind:       Kind,
	name_count: u8,
	name:       [KEPT_NAME_BYTES]u8, // cut at a whole character
}

// A heap with the smallest one on top, so that it is the one to go. Until it is full they are just in a row.
g_kept: []Kept // see table_fit
g_kept_count: int

kept_name :: proc "contextless" (k: ^Kept) -> string {
	return string(k.name[:k.name_count])
}

@(private = "file")
kept_make :: proc "contextless" (folder: int, name: string, kind: Kind, size: u64) -> (k: Kept) {
	k = {size = size, folder = i32(folder), kind = kind}
	count := min(len(name), KEPT_NAME_BYTES)
	for count > 0 && count < len(name) && name[count] & 0xC0 == 0x80 {
		count -= 1
	}
	k.name_count = u8(copy(k.name[:], name[:count]))
	return
}

@(private = "file")
kept_sink :: proc "contextless" (from: int) {
	at := from
	for {
		child := 2 * at + 1
		if child >= g_kept_count {
			return
		}
		if child + 1 < g_kept_count && g_kept[child + 1].size < g_kept[child].size {
			child += 1
		}
		if g_kept[at].size <= g_kept[child].size {
			return
		}
		g_kept[at], g_kept[child] = g_kept[child], g_kept[at]
		at = child
	}
}

kept_add :: proc "contextless" (folder: int, name: string, kind: Kind, size: u64) {
	if size == 0 || g_kept_count == KEPT_MOST && size <= g_kept[0].size {
		return
	}
	if g_kept_count < KEPT_MOST {
		table_fit(&g_kept, g_kept_count)
		g_kept[g_kept_count] = kept_make(folder, name, kind, size)
		g_kept_count += 1
		if g_kept_count == KEPT_MOST {
			for i := KEPT_MOST / 2 - 1; i >= 0; i -= 1 {
				kept_sink(i)
			}
		}
		return
	}
	g_kept[0] = kept_make(folder, name, kind, size)
	kept_sink(0)
}

// After a file of that folder is gone
kept_remove :: proc "contextless" (folder: int, name: string) {
	for &k in g_kept[:g_kept_count] {
		if int(k.folder) == folder && (kept_name(&k) == name || k.name_count > KEPT_NAME_BYTES - 4 && strings.starts_fold(name, kept_name(&k))) {
			k.folder = NONE
			return
		}
	}
}