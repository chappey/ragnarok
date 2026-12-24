#+build freestanding
#+vet !unused-procedures
package svg

import "lib:draw"
import "lib:image"
import "lib:ipc"

@(private)
BAND_PIXELS :: 512 * 1024 // our choice: drawn at once for a picture

// Reads the drawing that the connection leads to, or the file `path` below it. It takes memory until file_drop. If it
// is no SVG, only the beginning was read.
file_open :: proc "contextless" (files: ^ipc.Files, path := "") -> (d: ^Drawing, error: Error, disk: ipc.Fs_Error) {
	if disk = ipc.fs_call(files, .Open, path); disk != .None {
		return
	}
	size := int(files.channel.size)
	if files.channel.is_directory || size <= 0 {
		return nil, .Not_Svg, .None
	}
	start: []u8
	if start, disk = ipc.fs_read(files, 0); disk != .None {
		return
	}
	if !is_svg(start[:min(len(start), size)]) {
		return nil, .Not_Svg, .None
	}
	if size > FILE_BYTES_MOST {
		return nil, .Too_Large, .None
	}
	memory := ipc.memory_new(size_of(Drawing) + size)
	text := memory[size_of(Drawing):][:size]
	d = (^Drawing)(memory)
	count: int
	count, disk = ipc.fs_load(files, text)
	if disk == .None {
		error = open(d, string(text[:count]))
	}
	d.memory_bytes = size_of(Drawing) + size
	if disk != .None || error != .None {
		file_drop(d)
		d = nil
	}
	return
}

file_drop :: proc "contextless" (d: ^Drawing) {
	if d != nil {
		ipc.memory_free(([^]u8)(d), d.memory_bytes)
	}
}

/*
Draws it as a picture of that size, which image.drop frees. Each part is drawn on black and on white: where they differ
is what can be seen through. If it takes too much work, only `rows` are good.
*/
picture :: proc "contextless" (d: ^Drawing, width, height: int, check: Check = nil, user_ptr: rawptr = nil) -> (p: image.Picture, error: Error) {
	if width < 1 || height < 1 || width > image.SIDE_MOST || height > image.SIDE_MOST || width * height > image.PIXELS_MOST {
		return {}, .Too_Large
	}
	p = {width = width, height = height, depth = 8, color = 6, rows = height}
	p.pixels, p.alpha = ipc.memory_new(width * height * 3), ipc.memory_new(width * height)
	rows := clamp(BAND_PIXELS / width, 1, height)
	bytes := render_bytes(width, rows)
	room := ipc.memory_new(bytes)
	band := ([^]u32)(ipc.memory_new(2 * width * rows * size_of(u32)))
	defer {
		ipc.memory_free(room, bytes)
		ipc.memory_free(([^]u8)(band), 2 * width * rows * size_of(u32))
	}
	work := 2 * work_most(width, height)
	for top := 0; top < height && work > 0; top += rows {
		count := min(rows, height - top) * width
		black, white := band[:count], band[count:][:count]
		for i in 0 ..< count {
			black[i], white[i] = 0, 0xFFFFFF
		}
		p.rows = top + count / width
		for one in ([2][]u32{black, white}) {
			if found := render(d, draw.surface(raw_data(one), width, width, count / width), width, height, room[:bytes], top, check = check, user_ptr = user_ptr, work = &work); found != .None {
				error = found
			}
		}
		for i in 0 ..< count {
			// The largest of three, as each of them is rounded
			alpha := 255
			for shift := uint(0); shift < 24; shift += 8 {
				alpha = min(alpha, 255 - clamp(int(white[i] >> shift & 0xFF) - int(black[i] >> shift & 0xFF), 0, 255))
			}
			at := top * width + i
			p.alpha[at] = u8(alpha)
			for k in 0 ..< 3 {
				level := int(black[i] >> uint(16 - 8 * k) & 0xFF)
				p.pixels[at * 3 + k] = u8(min((level * 255 + alpha / 2) / alpha, 255)) if alpha > 0 else 0
			}
		}
	}
	return
}
