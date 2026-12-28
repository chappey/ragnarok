package img

import "lib:draw/image"
import "lib:ipc"
import "lib:system/utility"

/*
Many pictures in one, in rows. Each column is as wide as its widest picture and each row as high as its highest, and a
picture stands in the middle of its place. If that is more than there is room for, all get smaller by the same part.
The whole is in memory, and beside it one picture at a time.
*/

GAP            :: 8 // our choice, as are the next ones
GAP_MOST       :: 1000
MONTAGE_PIXELS :: 8_000_000 // of the whole, if no picture needs the room itself
MONTAGE_LEAST  :: 1_000_000
BESIDE_BYTES   :: 12 << 20 // of our memory, what is not for the whole and the largest picture
PARTS          :: 1 << 16 // sizes get smaller by so many parts of 1

// Where the columns and rows begin, and as the last one how large the whole is.
Cells :: [utility.FILES_MOST + 1][2]int

montage :: proc "contextless" () {
	columns_word, _ := utility.option("cols")
	columns := min(option_number("cols", columns_word.text, 1, 1000), len(g_words))
	gap := GAP
	if value, given := utility.option("gap"); given {
		gap = option_number("gap", value.text, 0, GAP_MOST)
	}
	rows := (len(g_words) + columns - 1) / columns
	most: Cells // the width of each column and the height of each row
	largest := 0
	for word, i in g_words {
		size, bytes := size_read(word)
		most[i % columns].x = max(most[i % columns].x, size.x)
		most[i / columns].y = max(most[i / columns].y, size.y)
		largest = max(largest, bytes)
	}
	scaled :: proc "contextless" (size: [2]int, part: int) -> [2]int {
		return {max(size.x * part / PARTS, 1), max(size.y * part / PARTS, 1)}
	}
	place :: proc "contextless" (most: ^Cells, columns, rows, gap, part: int) -> (cells: Cells, whole: [2]int) {
		for i in 0 ..< columns {
			cells[i + 1].x = cells[i].x + scaled(most[i], part).x + gap
		}
		for i in 0 ..< rows {
			cells[i + 1].y = cells[i].y + scaled(most[i], part).y + gap
		}
		return cells, {cells[columns].x - gap, cells[rows].y - gap}
	}
	room := clamp((ipc.memory_most() - BESIDE_BYTES - largest) / size_of(u32), MONTAGE_LEAST, MONTAGE_PIXELS)
	low, high := 0, PARTS + 1 // the largest part that fits is from the first up to the second
	for high - low > 1 {
		middle := PARTS if high > PARTS else (low + high) / 2
		if _, whole := place(&most, columns, rows, gap, middle); whole.x <= image.SIDE_MOST && whole.y <= image.SIDE_MOST && whole.x * whole.y <= room {
			low = middle
		} else {
			high = middle
		}
	}
	part := low
	if part == 0 {
		utility.fail("the gaps alone are too large")
	}
	cells, whole := place(&most, columns, rows, gap, part)
	pixels := ([^]u32)(ipc.memory_new(whole.x * whole.y * size_of(u32)))[:whole.x * whole.y]
	for &pixel in pixels {
		pixel = 0xFF000000 | PAPER
	}
	for word, i in g_words {
		g_picture = load(word)
		g_shape = image.shape_whole(&g_picture)
		from := [2]int{g_picture.width, g_picture.height}
		to := scaled(from, part)
		column, row := i % columns, i / columns
		at := [2]int{cells[column].x + cells[column + 1].x - gap - to.x, cells[row].y + cells[row + 1].y - gap - to.y} / 2
		bytes := image.scale_bytes(from, to) + to.x * size_of(u32)
		memory := ipc.memory_new(bytes)
		line := ([^]u32)(memory[image.scale_bytes(from, to):])[:to.x]
		image.scale_begin(&g_scaler, from, to, memory, proc "contextless" (_: rawptr, y: int, into: []u32) {
			shape_source(y, into)
		})
		for y in 0 ..< to.y {
			if from == to {
				shape_source(y, line)
			} else {
				image.scale_row(&g_scaler, y, line)
			}
			for pixel, x in line {
				below := &pixels[(at.y + y) * whole.x + at.x + x]
				below^ = over(pixel, below^)
			}
		}
		ipc.memory_free(memory, bytes)
		image.drop(&g_picture)
	}
	@(static) all: []u32
	all = pixels
	save(whole.x, whole.y, proc "contextless" (y: int, into: []u32) {
		copy(into, all[y * len(into):][:len(into)])
	})
}

// How large it is, and what it takes to load it, without its pixels.
size_read :: proc "contextless" (word: utility.Word) -> (size: [2]int, bytes: int) {
	if d := drawing_open(word); d != nil {
		size = drawing_size(d)
		bytes = d.memory_bytes + 4 * size.x * size.y + DRAWING_WORK
		ipc.memory_free(([^]u8)(d), d.memory_bytes)
		return
	}
	f := word.files // that drawing_open has opened
	file_bytes := int(f.channel.size)
	if f.channel.is_directory || file_bytes < 1 || file_bytes > image.FILE_BYTES_MOST {
		utility.fail(word.text, ": not a picture, or too large")
	}
	file := ipc.memory_new(file_bytes)
	count, disk := ipc.fs_load(f, file[:file_bytes])
	if disk != .None {
		utility.fail(word.text, ": ", ipc.fs_error_text(disk))
	}
	picture, error := image.header(file[:count])
	if error != .None {
		utility.fail(word.text, ": ", image.error_text(error))
	}
	ipc.memory_free(file, file_bytes)
	return {picture.width, picture.height}, file_bytes + picture.work + 4 * picture.width * picture.height
}

DRAWING_WORK :: 16 << 20 // our choice, for what lib:draw/svg takes besides
