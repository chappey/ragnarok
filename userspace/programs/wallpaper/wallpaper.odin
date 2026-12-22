/*
Puts one PNG picture behind the windows, and ends. It has that file, memory for a picture as large as
the screen, and nothing else: whatever a bad file does to it stays here. Services 17
*/
package wallpaper

import "base:intrinsics"
import "lib:image"
import "lib:proto"
import "lib:sys"
import "lib:theme"

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
	proto.start_open(start)
	files: proto.Files
	to: ^proto.Picture
	peer: sys.Handle
	for m in proto.message_pop() {
		#partial switch m.service {
		case .Files:     files = proto.files_open(m)
		case .Wallpaper: to, peer = proto.connect(proto.Picture, m), m.peer
		}
	}
	if files.channel == nil || to == nil {
		proto.exit("Start it with: wallpaper <path>")
	}
	picture: image.Picture
	pixels, wrong := image.png_load(&files, &picture, theme.BG)
	if wrong != "" {
		proto.exit(wrong)
	}
	if picture.trouble != "" {
		proto.exit("The picture is damaged: ", picture.trouble)
	}
	to.width, to.height = start.screen.width, start.screen.height
	fill(proto.picture_pixels(to), int(to.width), int(to.height), pixels, picture.width, picture.height)
	intrinsics.atomic_store(&to.ready, true)
	sys.event_raise(peer)
	proto.exit()
}

// Scales a picture so that it covers all of another, and cuts off what is left over at two sides.
fill :: proc "contextless" (to: [^]u32, to_width, to_height: int, from: [^]u8, width, height: int) {
	used_width, used_height := width, height
	if width * to_height > height * to_width {
		used_width = max(height * to_width / to_height, 1)
	} else {
		used_height = max(width * to_height / to_width, 1)
	}
	left, top := (width - used_width) / 2, (height - used_height) / 2
	for y in 0 ..< to_height {
		row := to[y * to_width:][:to_width]
		if used_width >= to_width {
			first := top + y * used_height / to_height
			end := max(top + (y + 1) * used_height / to_height, first + 1)
			row_shrink(row, y, from, width, left, used_width, first, end)
		} else {
			// In 1/256 pixel, from middle to middle
			at := clamp(top * 256 + (2 * y + 1) * used_height * 128 / to_height - 128, 0, (height - 1) * 256)
			row_stretch(row, y, from, width, height, left, used_width, at)
		}
	}
}

// Each pixel is the average of all that it covers.
row_shrink :: proc "contextless" (row: []u32, y: int, from: [^]u8, width, left, used, first, end: int) {
	for &pixel, x in row {
		start := left + x * used / len(row)
		stop := max(left + (x + 1) * used / len(row), start + 1)
		sum: [3]u32
		for source in first ..< end {
			line := from[source * width * 3:]
			for i in start ..< stop {
				sum += {u32(line[i * 3]), u32(line[i * 3 + 1]), u32(line[i * 3 + 2])}
			}
		}
		count := u32((end - first) * (stop - start))
		sum = (sum + count * threshold(x, y) / 64) / count
		pixel = sum.r << 16 | sum.g << 8 | sum.b
	}
}

// Each pixel is a mixture of the four around its middle.
row_stretch :: proc "contextless" (row: []u32, y: int, from: [^]u8, width, height, left, used, at: int) {
	above := from[at / 256 * width * 3:]
	below := from[min(at / 256 + 1, height - 1) * width * 3:]
	down := u32(at % 256)
	for &pixel, x in row {
		across := clamp(left * 256 + (2 * x + 1) * used * 128 / len(row) - 128, 0, (width - 1) * 256)
		i, next, right := across / 256 * 3, min(across / 256 + 1, width - 1) * 3, u32(across % 256)
		pixel = 0
		for part in 0 ..< 3 {
			high := u32(above[i + part]) * (256 - right) + u32(above[next + part]) * right
			low := u32(below[i + part]) * (256 - right) + u32(below[next + part]) * right
			pixel = pixel << 8 | (high * (256 - down) + low * down + threshold(x, y) << 10) >> 16
		}
	}
}

// What to add to a number before its fraction is cut off, in 64th, so that on average nothing is lost and a
// slow gradient shows no steps. Ordered dithering: neighbors get numbers that are far apart.
threshold :: proc "contextless" (x, y: int) -> (value: u32) {
	a, b := u32(x ~ y), u32(y)
	for bit in u32(0) ..< 3 {
		value = value << 2 | (a >> bit & 1) << 1 | b >> bit & 1
	}
	return
}
