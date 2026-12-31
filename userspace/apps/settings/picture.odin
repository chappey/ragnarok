package settings

import "lib:draw"
import "lib:draw/image"
import "lib:draw/svg"
import "lib:ipc"
import "lib:strings"
import "lib:ui/theme"

/*
The wallpaper for the preview, in one small size that covers a screen as the real one does. It is read once the user has
stayed on a picture for a moment, so that going through the list never waits for a large one.
*/

// Our choices
SMALL_WIDTH  :: 640
SMALL_ROWS   :: 480 // at most, on a screen that is that high
FILE_MOST    :: 16 << 20 // a larger one has no preview,
PIXELS_MOST  :: 48 << 20 // nor has one that takes more bytes
SMALL_WAIT   :: u64(150_000)
SYSTEM_OWN   :: "/wallpapers/valknut.svg" // what `init` shows if nothing was chosen. [doc:services/17-image#17] (17.4)

g_small_pixels: [SMALL_WIDTH * SMALL_ROWS]u32 // apart, as the other has values from the start, and would put all into the file
g_small: struct {
	size:   [2]int,
	of:     int, // the number of the picture, or -1
	theme:  theme.Name, // which is the ground behind it
	is_ok:  bool, // or there can be none
	wanted: int,
	due_us: u64, // 0: nothing is wanted
} = {of = -1, wanted = -1}

// The number of the picture that is behind the windows, or -1.
picture_shown :: proc "contextless" () -> int {
	if g_pictures.picked > 0 {
		return g_pictures.picked
	}
	if g_settings.wallpaper_count == 0 {
		for i in 1 ..< g_pictures.count {
			if path := picture_path(i); path[0] == '0' && strings.ends_fold(path, SYSTEM_OWN) {
				return i
			}
		}
	}
	return -1
}

small_size :: proc "contextless" () -> [2]int {
	screen := screen_size()
	return {SMALL_WIDTH, clamp(SMALL_WIDTH * screen.y / max(screen.x, 1), 1, SMALL_ROWS)}
}

// Only while there is a preview on show. True if there is a new one.
picture_look :: proc "contextless" (now: u64) -> bool {
	s := &g_small
	if !g_desk_shown {
		s.due_us = 0
		return false
	}
	shown := picture_shown()
	if s.of == shown && s.theme == theme.g_name && s.size == small_size() {
		s.due_us = 0
		return false
	}
	if s.due_us == 0 || s.wanted != shown {
		s.wanted, s.due_us = shown, now + (SMALL_WAIT if s.of >= 0 else 0)
	}
	if now < s.due_us {
		return false
	}
	s.of, s.theme, s.size, s.due_us = shown, theme.g_name, small_size(), 0
	s.is_ok = shown > 0 && small_make(&g_picture[shown])
	return true
}

picture_due :: proc "contextless" () -> u64 {
	return g_small.due_us if g_small.due_us > 0 else max(u64)
}

@(private="file")
small_make :: proc "contextless" (p: ^Picture) -> bool {
	files, name := p.files, string(p.path[p.name:p.count])
	if ipc.fs_call(files, .Open, name) != .None || files.channel.is_directory || files.channel.size == 0 || files.channel.size > FILE_MOST {
		return false
	}
	to := draw.surface(&g_small_pixels[0], SMALL_WIDTH, SMALL_WIDTH, g_small.size.y)
	draw.fill(to, to.clip, theme.BG)
	if strings.ends_fold(name, ".svg") {
		drawing, _, _ := svg.file_open(files, name)
		if drawing == nil {
			return false
		}
		defer svg.file_drop(drawing)
		bytes := svg.render_bytes(drawing, to.width, to.height)
		if bytes > PIXELS_MOST {
			return false
		}
		memory := ipc.memory_new(bytes)
		defer ipc.memory_free(memory, bytes)
		return svg.render(drawing, to, to.width, to.height, memory[:bytes], cover = true) == .None
	}
	bytes := int(files.channel.size)
	file := ipc.memory_new(bytes)
	defer ipc.memory_free(file, bytes)
	if count, _ := ipc.fs_load(files, file[:bytes]); count < bytes {
		return false
	}
	about, wrong := image.header(file[:bytes])
	if wrong != .None || about.width <= 0 || about.height <= 0 || about.width * about.height * 3 + about.work > PIXELS_MOST {
		return false
	}
	picture, _ := image.load_bytes(file[:bytes], theme.BG)
	defer image.drop(&picture)
	if picture.pixels == nil || picture.rows < picture.height {
		return false
	}
	// The part of it in the shape of the screen, each pixel the middle of all that it stands for
	w, h := picture.width, picture.height
	part := draw.Rect{0, 0, w, h}
	if w * to.height > h * to.width {
		part.w = max(h * to.width / to.height, 1)
	} else {
		part.h = max(w * to.height / to.width, 1)
	}
	part.x, part.y = (w - part.w) / 2, (h - part.h) / 2
	for y in 0 ..< to.height {
		top := part.y + y * part.h / to.height
		end := max(part.y + (y + 1) * part.h / to.height, top + 1)
		for x in 0 ..< to.width {
			left := part.x + x * part.w / to.width
			right := max(part.x + (x + 1) * part.w / to.width, left + 1)
			sum: [3]int
			for row in top ..< end {
				line := picture.pixels[(row * w + left) * 3:][:(right - left) * 3]
				for i := 0; i < len(line); i += 3 {
					sum += {int(line[i]), int(line[i + 1]), int(line[i + 2])}
				}
			}
			sum /= (end - top) * (right - left)
			to.pixels[y * to.pitch + x] = u32(sum.r) << 16 | u32(sum.g) << 8 | u32(sum.b)
		}
	}
	return true
}

// All of `from` on `r`, which is smaller, or larger by little.
picture_put :: proc "contextless" (to: draw.Surface, r: draw.Rect, from: draw.Surface) {
	seen := draw.intersect(r, to.clip)
	for y in seen.y ..< seen.y + seen.h {
		top := (y - r.y) * from.height / r.h
		end := max((y - r.y + 1) * from.height / r.h, top + 1)
		for x in seen.x ..< seen.x + seen.w {
			left := (x - r.x) * from.width / r.w
			right := max((x - r.x + 1) * from.width / r.w, left + 1)
			red, green, blue, count: u32
			for row in top ..< end {
				for pixel in from.pixels[row * from.pitch + left:][:right - left] {
					red += pixel >> 16 & 255
					green += pixel >> 8 & 255
					blue += pixel & 255
					count += 1
				}
			}
			to.pixels[y * to.pitch + x] = red / count << 16 | green / count << 8 | blue / count
		}
	}
}