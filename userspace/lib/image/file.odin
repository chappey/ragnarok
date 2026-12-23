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
Reads the picture in a file, which the connection leads to by itself, into memory of its own. Without `pixels`
there is nothing to show, and `error` says why. With both, the file is damaged and only `rows` are good. `check`
is called now and then meanwhile. Not for meta/, which shares the rest of this package.
*/
png_load :: proc "contextless" (files: ^ipc.Files, ground: u32, check: Check = nil, user_ptr: rawptr = nil) -> (picture: Picture, error: Load_Error) {
	ipc.fs_call(files, .Open) or_return
	if files.channel.is_directory {
		return {}, .Folder
	}
	size := int(files.channel.size)
	if size < 0 || size > FILE_BYTES_MOST {
		return {}, .File_Too_Large
	}
	start := ipc.fs_read(files, 0) or_return
	picture = png_header(start[:min(len(start), size)]) or_return

	// Three bytes per pixel, so that the largest file and picture fit in a task together.
	pixels_bytes := picture.width * picture.height * 3
	picture.pixels = ipc.memory_new(pixels_bytes)
	file, decoder := ipc.memory_new(size), ipc.memory_new(size_of(Decoder))
	count, broken := ipc.fs_load(files, file[:size])
	error = png_decode((^Decoder)(decoder), &picture, file[:count], ground, check, user_ptr)
	ipc.memory_free(decoder, size_of(Decoder))
	ipc.memory_free(file, size)
	if broken != .None { // which came first
		error = broken
	}
	if picture.rows == 0 {
		ipc.memory_free(picture.pixels, pixels_bytes)
		picture = {}
	}
	return
}
