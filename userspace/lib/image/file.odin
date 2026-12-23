#+build freestanding
#+vet !unused-procedures
package image

import "lib:ipc"

// Reads the picture in a file, which the connection leads to by itself, into memory of its own. `wrong`
// says why there is nothing to show. A damaged picture has only its good rows, and `trouble`. Not for meta/,
// which shares the rest of this package.
png_load :: proc "contextless" (files: ^ipc.Files, picture: ^Picture, ground: u32, check: proc "contextless" () = nil) -> (pixels: [^]u8, wrong: string) {
	picture^ = {}
	if error := ipc.fs_call(files, .Open); error != .None {
		return nil, ipc.fs_error_text(error)
	}
	if files.channel.is_directory {
		return nil, "This is a folder, not a picture"
	}
	size := int(files.channel.size)
	if size < 0 || size > FILE_BYTES_MOST {
		return nil, "The file is larger than 32 MiB"
	}
	data, error := ipc.fs_read(files, 0)
	if error != .None {
		return nil, ipc.fs_error_text(error)
	}
	picture^, wrong = png_header(data[:min(len(data), size)])
	if wrong != "" {
		return
	}
	// Three bytes per pixel, so that the largest file and picture fit in a task together.
	file := ipc.memory_new(size)
	defer ipc.memory_free(file, size)
	pixels_bytes := picture.width * picture.height * 3
	pixels = ipc.memory_new(pixels_bytes)
	count: int
	count, error = ipc.fs_load(files, file[:size])
	if error != .None {
		picture.trouble = ipc.fs_error_text(error)
	}
	wrong = png_decode(picture, file[:count], pixels, ground, check)
	if wrong == "" && picture.rows == 0 {
		wrong = picture.trouble
	}
	if wrong != "" {
		ipc.memory_free(pixels, pixels_bytes)
		pixels = nil
	}
	return
}
