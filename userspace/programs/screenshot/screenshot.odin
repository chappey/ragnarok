/*
Saves what is on the screen as a PNG picture named after the time, and ends. It has the folder for those
and a picture that the window manager draws, and sees nothing else of the screen. With a pipe instead of
the folder, the picture goes there. Services 17
*/
package screenshot

import "base:intrinsics"
import "lib:image"
import "lib:proto"
import "lib:time"

WAIT_US :: u64(10_000_000) // our choice: for the picture

g_files: proto.Files
g_pipe: proto.Pipe_End // instead of them
g_name: string // of the file
g_count: int // bytes that wait in the channel

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
	proto.start_open(start)
	from: ^proto.Picture
	pages: u32
	for m in proto.message_pop() {
		#partial switch m.service {
		case .Files:      g_files = proto.files_open(m)
		case .Output:     proto.pipe_open(&g_pipe, m)
		case .Screenshot: from, pages = proto.connect(proto.Picture, m), m.pages
		}
	}
	if (g_files.channel == nil && g_pipe.pipe == nil) || from == nil {
		proto.exit("Only the window manager can start it")
	}
	for end := proto.now_us() + WAIT_US; !intrinsics.atomic_load(&from.ready); {
		if proto.now_us() > end {
			proto.exit("There is no picture")
		}
		proto.wake_wait(end)
	}
	width, height := int(intrinsics.volatile_load(&from.width)), int(intrinsics.volatile_load(&from.height))
	if !proto.picture_fits(width, height, pages) {
		proto.exit("The picture makes no sense")
	}

	if g_pipe.pipe != nil {
		proto.pipe_file(&g_pipe, "")
	} else if error := file_create(); error != .None {
		proto.exit(proto.fs_error_text(error))
	}
	pixels := proto.picture_pixels(from)
	image.png_begin(width, height, file_put if g_pipe.pipe == nil else pipe_put)
	for y in 0 ..< height {
		image.png_row(pixels[y * width:][:width])
	}
	good := image.png_end()
	if g_pipe.pipe != nil {
		if !good {
			proto.exit("Nobody wants the picture")
		}
		proto.pipe_end(&g_pipe, last = true)
		proto.exit()
	}
	good = good && file_flush()
	if proto.fs_call(&g_files, .Keep if good else .Forget) != .None || !good {
		proto.exit("The picture could not be written")
	}
	proto.status_set("Saved /screenshots/", g_name)
	proto.exit()
}

// A name that is still free: the time in UTC, and a letter for more in the same second.
file_create :: proc "contextless" () -> proto.Fs_Error {
	@(static) name := [?]u8{'0', '0', '0', '0', '-', '0', '0', '-', '0', '0', '_', '0', '0', '-', '0', '0', '-', '0', '0', '.', 'p', 'n', 'g'}
	d := time.date(proto.now_unix())
	ends := [6]int{3, 6, 9, 12, 15, 18} // of each number
	for value, i in d {
		value := value
		for at := ends[i]; value > 0; at -= 1 {
			name[at] = u8('0' + value % 10)
			value /= 10
		}
	}
	path := string(name[:])
	@(static) other: [len(name) + 1]u8
	for letter in u8('b') ..= 'z' {
		if proto.fs_call(&g_files, .Open, path) == .Not_Found {
			break
		}
		copy(other[:], name[:19])
		other[19] = letter
		copy(other[20:], name[19:])
		path = string(other[:])
	}
	g_name = path
	return proto.fs_call(&g_files, .Create, path)
}

file_put :: proc "contextless" (bytes: []u8) -> bool {
	for left := bytes; len(left) > 0; {
		n := copy(g_files.channel.data.bytes[g_count:], left)
		g_count += n
		left = left[n:]
		if g_count == proto.FILE_BYTES {
			file_flush() or_return
		}
	}
	return true
}

pipe_put :: proc "contextless" (bytes: []u8) -> bool {
	return proto.pipe_write(&g_pipe, bytes)
}

file_flush :: proc "contextless" () -> bool {
	g_files.channel.count = u32(g_count)
	g_count = 0
	return proto.fs_call(&g_files, .Write) == .None
}
