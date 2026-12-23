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
Reads the picture in a file, PNG or JPEG by what is in it, which the connection leads to by itself, into memory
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
	start = start[:min(len(start), size)]
	png := is_png(start)
	if png {
		picture = png_header(start) or_return
	} else if !is_jpeg(start) {
		return {}, .Unknown_Kind
	}

	file := ipc.memory_new(size)
	defer ipc.memory_free(file, size)
	count, broken := ipc.fs_load(files, file[:size])
	if !png { // what a camera has to say can stand in front of the header, and be long
		found: Error
		if picture, found = jpeg_header(file[:count]); found != .None {
			error = found
			if broken != .None { // which came first
				error = broken
			}
			return {}, error
		}
	}
	// Three bytes per pixel, so that the largest file and picture fit in a task together.
	pixels_bytes := picture.width * picture.height * 3
	picture.pixels = ipc.memory_new(pixels_bytes)
	alpha_bytes := picture.width * picture.height
	if alpha && png && pixels_bytes + alpha_bytes + size <= TOGETHER_MOST && png_is_clear(file[:count]) {
		picture.alpha = ipc.memory_new(alpha_bytes)
	}
	decoder_bytes := size_of(Decoder) if png else size_of(Jpeg_Decoder)
	decoder := ipc.memory_new(decoder_bytes)
	if png {
		error = png_decode((^Decoder)(decoder), &picture, file[:count], ground, check, user_ptr)
	} else {
		error = jpeg_decode((^Jpeg_Decoder)(decoder), &picture, file[:count], check, user_ptr)
	}
	ipc.memory_free(decoder, decoder_bytes)
	if broken != .None {
		error = broken
	}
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
		files:   ^ipc.Files,
		count:   int, // in its channel
		error:   ipc.Fs_Error,
		row:     [SIDE_MOST]u32,
	}
	flush :: proc "contextless" (w: ^Work) -> bool {
		w.files.channel.count = u32(w.count)
		w.count = 0
		w.error = ipc.fs_call(w.files, .Write)
		return w.error == .None
	}
	put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		w := (^Work)(user_ptr)
		for left := bytes; len(left) > 0; {
			n := copy(w.files.channel.data.bytes[w.count:], left)
			w.count += n
			left = left[n:]
			if w.count == ipc.FILE_BYTES {
				flush(w) or_return
			}
		}
		return true
	}
	ipc.fs_call(files, .Create, path) or_return
	w := (^Work)(ipc.memory_new(size_of(Work)))
	defer ipc.memory_free(([^]u8)(w), size_of(Work))
	w.files = files
	if quality > 0 {
		jpeg_begin(&w.encoder.jpeg, shape.width, shape.height, quality, put, w)
	} else {
		png_begin(&w.encoder.png, shape.width, shape.height, put, w, alpha = p.alpha != nil)
	}
	for y in 0 ..< shape.height {
		shape_row(p, shape, y, w.row[:])
		if quality > 0 {
			jpeg_row(&w.encoder.jpeg, w.row[:shape.width])
		} else {
			png_row(&w.encoder.png, w.row[:shape.width])
		}
	}
	good := jpeg_end(&w.encoder.jpeg) if quality > 0 else png_end(&w.encoder.png)
	good = good && (w.count == 0 || flush(w))
	end := ipc.fs_call(files, .Keep if good else .Forget)
	return end if w.error == .None else w.error
}
