/*
Saves what is on the screen as a PNG picture named after the time, and ends. With four numbers it is only
that part: x, y, width and height. It has the folder for those and a picture that the window manager draws,
and sees nothing else of the screen. With a pipe instead of the folder, the picture goes there.
[doc:services/17-image#17]
*/
package screenshot

import "base:intrinsics"
import "lib:draw/image"
import "lib:ipc"
import "lib:strconv"
import "lib:sys"
import "lib:time"

WAIT_US :: u64(10_000_000) // our choice: for the picture

g_files: ipc.Files
g_pipe: ipc.Pipe_End // instead of them
g_encoder: image.Encoder
g_name: string // of the file
g_count: int // bytes that wait in the channel

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	from: ^ipc.Picture
	pages: u32
	peer: sys.Handle
	for m in ipc.message_pop() {
		#partial switch m.service {
		case .Files:      g_files = ipc.files_open(m)
		case .Output:     ipc.pipe_open(&g_pipe, m)
		case .Screenshot: from, pages, peer = ipc.connect(ipc.Picture, m), m.pages, m.peer
		}
	}
	if (g_files.channel == nil && g_pipe.pipe == nil) || from == nil {
		ipc.exit("Only the window manager can start it")
	}
	from.part = part_read()
	intrinsics.atomic_store(&from.wished, true)
	sys.event_raise(peer)
	for end := ipc.now_us() + WAIT_US; !intrinsics.atomic_load(&from.ready); {
		if ipc.now_us() > end {
			ipc.exit("There is no picture")
		}
		ipc.wake_wait(end)
	}
	width, height := int(intrinsics.volatile_load(&from.width)), int(intrinsics.volatile_load(&from.height))
	if width == 0 {
		ipc.exit("That part is not on the screen")
	}
	if !ipc.picture_fits(width, height, pages) {
		ipc.exit("The picture makes no sense")
	}

	if g_pipe.pipe != nil {
		ipc.pipe_file(&g_pipe, "")
	} else if error := file_create(); error != .None {
		ipc.exit(ipc.fs_error_text(error))
	}
	pixels := ipc.picture_pixels(from)
	image.png_begin(&g_encoder, width, height, file_put if g_pipe.pipe == nil else pipe_put)
	for y in 0 ..< height {
		image.png_row(&g_encoder, pixels[y * width:][:width])
	}
	good := image.png_end(&g_encoder)
	if g_pipe.pipe != nil {
		if !good {
			ipc.exit("No screenshot was requested")
		}
		ipc.pipe_end(&g_pipe, last = true)
		ipc.exit()
	}
	good = good && file_flush()
	if ipc.fs_call(&g_files, .Keep if good else .Forget) != .None || !good {
		ipc.exit("The picture could not be written")
	}
	ipc.status_set("Saved /screenshots/", g_name)
	ipc.exit()
}

// The part of the screen that was asked for, or zeroes for all of it.
part_read :: proc "contextless" () -> (part: [4]i32) {
	at := 0
	for &side, i in part {
		word, there := ipc.arg_next(&at)
		if !there && i == 0 {
			return
		}
		value, ok := strconv.parse_u64(word)
		if !ok || value > 1 << 15 {
			ipc.exit("A part is x, y, width and height")
		}
		side = i32(value)
	}
	if part[2] == 0 || part[3] == 0 {
		ipc.exit("A part has a width and a height")
	}
	return
}

// A name that is still free: the time in UTC, and a letter for more in the same second.
file_create :: proc "contextless" () -> ipc.Fs_Error {
	@(static) name := [?]u8{'0', '0', '0', '0', '-', '0', '0', '-', '0', '0', '_', '0', '0', '-', '0', '0', '-', '0', '0', '.', 'p', 'n', 'g'}
	d := time.date(ipc.now_unix())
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
		if ipc.fs_call(&g_files, .Open, path) == .Not_Found {
			break
		}
		copy(other[:], name[:19])
		other[19] = letter
		copy(other[20:], name[19:])
		path = string(other[:])
	}
	g_name = path
	return ipc.fs_call(&g_files, .Create, path)
}

file_put :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
	for left := bytes; len(left) > 0; {
		n := copy(g_files.channel.data.bytes[g_count:], left)
		g_count += n
		left = left[n:]
		if g_count == ipc.FILE_BYTES {
			file_flush() or_return
		}
	}
	return true
}

pipe_put :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
	return ipc.pipe_write(&g_pipe, bytes)
}

file_flush :: proc "contextless" () -> bool {
	g_files.channel.count = u32(g_count)
	g_count = 0
	return ipc.fs_call(&g_files, .Write) == .None
}
