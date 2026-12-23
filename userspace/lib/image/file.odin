#+build freestanding
#+vet !unused-procedures
package image

import "lib:proto"

// Reads the picture in a file, which the connection leads to by itself, into memory of its own. `wrong`
// says why there is nothing to show. A damaged picture has only its good rows, and `trouble`. Not for meta/,
// which shares the rest of this package.
png_load :: proc "contextless" (files: ^proto.Files, picture: ^Picture, ground: u32, check: proc "contextless" () = nil) -> (pixels: [^]u8, wrong: string) {
	picture^ = {}
	if error := proto.fs_call(files, .Open); error != .None {
		return nil, proto.fs_error_text(error)
	}
	if files.channel.is_directory {
		return nil, "This is a folder, not a picture"
	}
	size := int(files.channel.size)
	if size < 0 || size > FILE_BYTES_MOST {
		return nil, "The file is larger than 32 MiB"
	}
	data, error := proto.fs_read(files, 0)
	if error != .None {
		return nil, proto.fs_error_text(error)
	}
	picture^, wrong = png_header(data[:min(len(data), size)])
	if wrong != "" {
		return
	}
	// Three bytes per pixel, so that the largest file and picture fit in a task together.
	file := proto.memory_new(size)
	pixels = proto.memory_new(picture.width * picture.height * 3)
	count := 0
	for len(data) > 0 && count < size {
		count += copy(file[count:size], data)
		data, error = proto.fs_read(files, u64(count))
	}
	if error != .None {
		picture.trouble = proto.fs_error_text(error)
	}
	wrong = png_decode(picture, file[:count], pixels, ground, check)
	if wrong == "" && picture.rows == 0 {
		wrong = picture.trouble
	}
	return
}
