#+build freestanding
#+vet !unused-procedures
package image

import "lib:ipc"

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
package. If the connection leads to a folder, `path` is the file in it.
*/
load :: proc "contextless" (files: ^ipc.Files, ground: u32, check: Check = nil, user_ptr: rawptr = nil, path := "") -> (picture: Picture, error: Load_Error) {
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
		ipc.memory_free(picture.pixels, pixels_bytes)
		picture = {}
	}
	return
}
