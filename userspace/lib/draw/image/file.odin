#+build freestanding
#+vet !unused-procedures
package image

import "lib:ipc"

@(private)
TOGETHER_MOST :: 112 << 20 // our choice: a file, its pixels and their transparency, of the 128 MiB that a task has

Load_Error :: union #shared_nil {Error, ipc.Fs_Error}

load_error_text :: proc "contextless" (error: Load_Error) -> string {
	switch e in error {
	case Error:        return error_text(e)
	case ipc.Fs_Error: return ipc.fs_error_text(e)
	}
	return ""
}

/*
Reads the picture in a file, PNG, JPEG, GIF, WebP or ICO by what is in it, which the connection leads to by itself, into memory
of its own. Without `pixels` there is nothing to show, and `error` says why. With both, the file is damaged and
only `rows` are good. `check` is called now and then meanwhile. Not for meta/, which shares the rest of this
package. If the connection leads to a folder, `path` is the file in it. With `alpha` the transparency is kept, if
the picture has any and there is room for it; `blended` tells if not.
*/
load :: proc "contextless" (files: ^ipc.Files, ground: u32, check: Check = nil, user_ptr: rawptr = nil, path := "", alpha := false) -> (picture: Picture, error: Load_Error) {
	ipc.fs_call(files, .Open, path) or_return
	if files.channel.is_directory {
		return {}, .Folder
	}
	size := int(files.channel.size)
	if size < 0 || size > FILE_BYTES_MOST {
		return {}, .File_Too_Large
	}
	start := ipc.fs_read(files, 0) or_return
	if kind_of(start[:min(len(start), size)]) == .Unknown {
		return {}, .Unknown_Kind
	}
	file := ipc.memory_new(size)
	defer ipc.memory_free(file, size)
	count, broken := ipc.fs_load(files, file[:size])
	found: Error
	picture, found = load_bytes(file[:count], ground, check, user_ptr, alpha)
	error = found
	if broken != .None { // which came first
		error = broken
	}
	return
}

Kind :: enum u8 {
	Unknown,
	Png,
	Jpeg,
	Gif,
	Webp,
	Ico,
}

// By the first bytes of a file.
kind_of :: proc "contextless" (data: []u8) -> Kind {
	return .Png if is_png(data) else .Jpeg if is_jpeg(data) else .Gif if is_gif(data) else .Webp if is_webp(data) else .Ico if is_ico(data) else .Unknown
}

// Reads all but the pixels.
header :: proc "contextless" (file: []u8, side := 0) -> (picture: Picture, error: Error) {
	_, _, picture, error = part_of(file, side)
	return
}

// What there is to decode: the file, or the picture in it that is the best to be shown `side` pixels wide
@(private)
part_of :: proc "contextless" (file: []u8, side: int) -> (part: []u8, kind: Kind, picture: Picture, error: Error) {
	part, kind = file, kind_of(file)
	if kind == .Ico {
		part = ico_part(file, side) or_return
		kind = .Png if is_png(part) else .Ico
	}
	switch kind {
	case .Unknown: error = .Unknown_Kind
	case .Png:     picture, error = png_header(part)
	case .Jpeg:    picture, error = jpeg_header(part)
	case .Gif:     picture, error = gif_header(part)
	case .Webp:    picture, error = webp_header(part)
	case .Ico:     picture, error = ico_header(part)
	}
	return
}

// The same for a file that is in memory already. An icon has several pictures: `side` tells how wide it will be seen.
load_bytes :: proc "contextless" (whole: []u8, ground: u32, check: Check = nil, user_ptr: rawptr = nil, alpha := false, side := 0) -> (picture: Picture, error: Error) {
	file: []u8
	kind: Kind
	file, kind, picture = part_of(whole, side) or_return
	// Three bytes per pixel, so that the largest file and picture fit in a task together.
	pixels_bytes := picture.width * picture.height * 3
	if pixels_bytes + picture.work + len(file) > TOGETHER_MOST {
		return {}, .Too_Large
	}
	picture.pixels = ipc.memory_new(pixels_bytes)
	alpha_bytes := picture.width * picture.height
	is_clear := kind == .Gif || kind == .Ico || (kind == .Png && png_is_clear(file)) || (kind == .Webp && webp_is_clear(file))
	if alpha && is_clear && pixels_bytes + alpha_bytes + picture.work + len(file) <= TOGETHER_MOST {
		picture.alpha = ipc.memory_new(alpha_bytes)
	}
	Any_Decoder :: struct #raw_union {
		png:  Decoder,
		jpeg: Jpeg_Decoder,
		gif:  Gif_Decoder,
		webp: Webp_Decoder,
	}
	d := (^Any_Decoder)(ipc.memory_new(size_of(Any_Decoder)))
	#partial switch kind {
	case .Png:  error = png_decode(&d.png, &picture, file, ground, check, user_ptr)
	case .Jpeg: error = jpeg_decode(&d.jpeg, &picture, file, check, user_ptr)
	case .Gif:  error = gif_decode(&d.gif, &picture, file, ground, check, user_ptr)
	case .Ico:  error = ico_decode(&picture, file, ground)
	case .Webp:
		if work := ipc.memory_new(picture.work); work != nil {
			error = webp_decode(&d.webp, &picture, file, work[:picture.work], ground, check, user_ptr)
			ipc.memory_free(work, picture.work)
		} else {
			error = .Too_Large
		}
	}
	ipc.memory_free(([^]u8)(d), size_of(Any_Decoder))
	if picture.rows == 0 {
		drop(&picture)
	}
	return
}

// Gives back its memory.
drop :: proc "contextless" (p: ^Picture) {
	if p.pixels != nil {
		ipc.memory_free(p.pixels, p.width * p.height * 3)
	}
	if p.alpha != nil {
		ipc.memory_free(p.alpha, p.width * p.height)
	}
	p^ = {}
}

/*
Writes what `shape` shows of a picture as a new file, in place of one that is there once it is complete. If there is
transparency, a PNG keeps it. With a `quality` it is a JPEG.
*/
save :: proc "contextless" (files: ^ipc.Files, path: string, p: ^Picture, shape: Shape, quality := 0) -> ipc.Fs_Error {
	Work :: struct {
		encoder: struct #raw_union {
			png:  Encoder,
			jpeg: Jpeg_Encoder,
		},
		save:    ipc.Save,
		row:     [SIDE_MOST]u32,
	}
	put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		return ipc.save_put((^ipc.Save)(user_ptr), bytes)
	}
	w := (^Work)(ipc.memory_new(size_of(Work)))
	defer ipc.memory_free(([^]u8)(w), size_of(Work))
	ipc.save_begin(&w.save, files, path) or_return
	if quality > 0 {
		jpeg_begin(&w.encoder.jpeg, shape.width, shape.height, quality, put, &w.save)
	} else {
		png_begin(&w.encoder.png, shape.width, shape.height, put, &w.save, alpha = p.alpha != nil)
	}
	for y in 0 ..< shape.height {
		shape_row(p, shape, y, w.row[:])
		if quality > 0 {
			jpeg_row(&w.encoder.jpeg, w.row[:shape.width])
		} else {
			png_row(&w.encoder.png, w.row[:shape.width])
		}
	}
	if !(jpeg_end(&w.encoder.jpeg) if quality > 0 else png_end(&w.encoder.png)) {
		ipc.save_forget(&w.save)
		return w.save.error if w.save.error != .None else .Broken
	}
	return ipc.save_keep(&w.save)
}