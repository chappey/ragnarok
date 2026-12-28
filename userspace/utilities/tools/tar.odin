package tools

import "lib:compress/inflate"
import "lib:filepath"
import "lib:ipc"
import archive "lib:compress/tar"
import "lib:system/utility"
import "lib:fs/walk"
import "lib:compress/zstd"

// tar archives, also packed with gzip or Zstandard. lib:compress/tar reads them and checks every name. As they can only be read from
// the front, all of one is gone through before the first file is written, and then once more. Services 7.15

NAMES_MOST :: NAMES_SLOTS / 2 // of files and of the folders that they are in

g_tar: archive.Reader
g_tar_from: u64 // how far the file was read
g_name_count: int
g_unpacker: enum {None, Gzip, Zstd}
g_zstd: zstd.Decoder

tar :: proc "contextless" () {
	switch g_entry.name {
	case "c": tar_make()
	case "t": tar_list()
	case "x": tar_unpack()
	}
}

tar_list :: proc "contextless" () {
	tar_begin()
	for e in archive.entry_next(&g_tar) {
		put_number(e.size, 12)
		put("  ")
		tar_name_put(e)
	}
	tar_check()
}

tar_name_put :: proc "contextless" (e: archive.Entry) {
	put(e.name)
	switch e.kind {
	case .File:   put("\n")
	case .Folder: put("/\n")
	case .Link:   put(" (a link, left out)\n")
	case .Other:  put(" (no file, left out)\n")
	}
}

tar_unpack :: proc "contextless" () {
	g_names = ([^]u64)(ipc.memory_new(NAMES_SLOTS * size_of(u64)))[:NAMES_SLOTS]
	folder := &utility.g_files[1]
	if folder.channel == nil {
		archive_fail("it needs a folder to unpack to")
	}

	// First everything is looked at, and nothing written.
	tar_begin()
	for e in archive.entry_next(&g_tar) {
		if e.kind != .File && e.kind != .Folder {
			continue
		}
		tar_name_add(e.name, e.kind == .Folder)
		error := ipc.fs_call(folder, .Open, e.name)
		if error == .None && !(e.kind == .Folder && bool(folder.channel.is_directory)) {
			archive_fail("there is one already: ", e.name)
		}
		if error != .None && error != .Not_Found {
			archive_fail(e.name, ": ", ipc.fs_error_text(error))
		}
		for above := filepath.dir(e.name); above != ""; above = filepath.dir(above) {
			if ipc.fs_call(folder, .Open, above) == .None && !folder.channel.is_directory {
				archive_fail("there is a file instead of a folder: ", above)
			}
		}
	}
	tar_check()

	tar_begin()
	for e in archive.entry_next(&g_tar) {
		#partial switch e.kind {
		case .Folder:
			folders_make(folder, e.name, e.modified)
		case .File:
			folders_make(folder, filepath.dir(e.name), 0)
			if ipc.fs_call(folder, .Open, e.name) != .Not_Found { // the volume knows more letters that are the same
				archive_fail("there is one already: ", e.name)
			}
			save_begin(folder, e.name, e.name)
			for part in archive.data_next(&g_tar) {
				save_put(part)
			}
			tar_check() // before it gets its name
			save_keep(e.modified)
		}
		tar_name_put(e)
	}
	tar_check()
}

// A folder can come more than once, but no file, and none can be a folder as well.
tar_name_add :: proc "contextless" (name: string, is_folder: bool) {
	found, was_folder := name_find(name)
	if found && !(is_folder && was_folder) {
		archive_fail("a name is there twice: ", name)
	}
	name_count(name, is_folder)
	for above := filepath.dir(name); above != ""; above = filepath.dir(above) {
		found, was_folder = name_find(above)
		if found && !was_folder {
			archive_fail("a file in it is also a folder: ", above)
		}
		if found { // and so are those above it
			break
		}
		name_count(above, true)
	}
}

name_count :: proc "contextless" (name: string, is_folder: bool) {
	if g_name_count += int(name_add(name, is_folder)); g_name_count > NAMES_MOST {
		archive_fail("there are too many files in it")
	}
}

tar_check :: proc "contextless" () {
	text := ""
	switch {
	case g_piece.error != .None:                                     text = ipc.fs_error_text(g_piece.error)
	case g_unpacker == .Gzip && g_decoder.error != .None:            text = inflate.error_text(g_decoder.error)
	case g_unpacker == .Zstd && g_zstd.error != .None:               text = zstd.error_text(g_zstd.error)
	case g_unpacker == .None && g_tar_from > inflate.UNPACKED_BYTES_MOST: text = inflate.error_text(.Too_Long)
	case g_tar.error != .None:
		if g_tar.about != "" && g_tar.error >= .Name_Leads_Out && g_tar.error <= .Sparse {
			archive_fail(archive.error_text(g_tar.error), ": ", g_tar.about)
		}
		text = archive.error_text(g_tar.error)
	}
	if text != "" {
		archive_fail(text)
	}
}

// Begins at the front, for the first time or again.
tar_begin :: proc "contextless" () {
	f := &utility.g_files[0]
	if error := ipc.fs_call(f, .Open); error != .None {
		archive_fail(ipc.fs_error_text(error))
	}
	if f.channel.is_directory {
		archive_fail("a folder")
	}
	g_tar_from = 0
	first, error := ipc.fs_read(f, 0)
	if error != .None {
		archive_fail(ipc.fs_error_text(error))
	}
	starts :: proc "contextless" (data: []u8, with: string) -> bool {
		return len(data) >= len(with) && string(data[:len(with)]) == with
	}
	g_unpacker = .None
	switch {
	case starts(first, "\x1F\x8B"): // https://www.rfc-editor.org/rfc/rfc1952.html#section-2.3.1
		g_unpacker = .Gzip
		inflate.decode_begin(&g_decoder, .Gzip, nil, inflate.UNPACKED_BYTES_MOST, tar_read)
	case starts(first, "\x28\xB5\x2F\xFD"): // https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1
		g_unpacker = .Zstd
		zstd.decode_begin(&g_zstd, nil, g.work[:zstd.RING_BYTES], inflate.UNPACKED_BYTES_MOST, tar_read)
	case starts(first, "BZh"), starts(first, "\xFD7zXZ"):
		archive_fail("packed with bzip2 or xz, which are not known here")
	}
	archive.read_begin(&g_tar, proc "contextless" (_: rawptr) -> (part: []u8) {
		switch g_unpacker {
		case .None: return tar_read(nil) if g_tar_from <= inflate.UNPACKED_BYTES_MOST else nil
		case .Gzip: part, _ = inflate.decode_next(&g_decoder)
		case .Zstd: part, _ = zstd.decode_next(&g_zstd)
		}
		return
	})
}
#assert(zstd.RING_BYTES <= WORK_BYTES)

// The next bytes of the file as it is
tar_read :: proc "contextless" (_: rawptr) -> []u8 {
	data, error := ipc.fs_read(&utility.g_files[0], g_tar_from)
	g_piece.error = error
	g_tar_from += u64(len(data))
	return data
}

// -- Making one --

tar_make :: proc "contextless" () {
	f := &utility.g_files[0]
	if error := ipc.fs_call(f, .Open); error != .None {
		archive_fail(ipc.fs_error_text(error))
	}
	name: [2 * ipc.PATH_BYTES_MOST]u8
	above := name_make(g_words[0][:min(len(g_words[0]), ipc.PATH_BYTES_MOST)], name[:])
	if !f.channel.is_directory {
		tar_put(f, "", {name = above, size = f.channel.size, modified = i64(f.channel.modified)})
	} else {
		if above != "" {
			tar_put(f, "", {name = above, kind = .Folder, modified = i64(f.channel.modified)})
			name[len(above)] = '/'
		}
		from := len(above) + (1 if above != "" else 0)
		@(static) w: walk.Walk
		walk.begin(&w, f, "", g.work[REST_AT:], hidden = true)
		for e in walk.next(&w) {
			count := from + copy(name[from:], e.path)
			tar_put(f, e.path, {name = string(name[:count]), size = e.size, modified = e.modified, kind = .Folder if e.is_folder else .File})
		}
		if w.is_cut {
			fail("there is more in it than it can go through")
		}
		if w.failed > 0 {
			fail("a folder in it cannot be read: ", ipc.fs_error_text(w.error))
		}
	}
	zeros: [archive.END_BYTES]u8
	put(zeros[:])
}

tar_put :: proc "contextless" (f: ^ipc.Files, path: string, entry: archive.Entry) {
	e := entry
	e.size = e.size if e.kind == .File else 0
	room: [archive.HEAD_BYTES_MOST]u8
	head := archive.head_make(&room, e)
	if head == nil {
		fail("too large, or its name is too long: ", e.name)
	}
	put(head)
	if e.kind != .File {
		return
	}
	if error := ipc.fs_call(f, .Open, path); error != .None {
		fail(e.name, ": ", ipc.fs_error_text(error))
	}
	for at := u64(0); at < e.size; {
		data, error := ipc.fs_read(f, at, int(min(e.size - at, ipc.FILE_BYTES)))
		if error != .None {
			fail(e.name, ": ", ipc.fs_error_text(error))
		}
		if len(data) == 0 {
			fail("it has become shorter meanwhile: ", e.name)
		}
		put(data)
		at += u64(len(data))
	}
	zeros: [archive.BLOCK]u8
	put(zeros[:archive.padding(e.size)])
}
