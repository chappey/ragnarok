package vid

import "lib:draw"
import "lib:draw/font"
import "lib:draw/image"
import "lib:fmt"
import "lib:ipc"
import "lib:media/mkv"
import "lib:strings"
import "lib:system/utility"

// One picture that shows all of a video: some from even places in it, each with its time below. Services 53.8

SHEET_COLUMNS :: 4 // our choice, as are the next ones
SHEET_ROWS    :: 3
SHEET_MOST    :: 20 // of each
CELL_WIDTH    :: 320
SHEET_PIXELS  :: 8_000_000
SHEET_GAP     :: 8
SHEET_GROUND  :: u32(0x181818)
SHEET_INK     :: u32(0xE8E8E8)
LABEL_SIZE    :: 16
LABEL_SMALL   :: 9 // where the other does not fit
LABEL_LETTERS :: 11 // "10:23:45.678"

sheet :: proc "contextless" () {
	columns := number_option("cols", SHEET_COLUMNS, 1, SHEET_MOST)
	rows := number_option("rows", SHEET_ROWS, 1, SHEET_MOST)
	quality := number_option("quality", STILL_QUALITY, 1, 100)
	out, jpeg := still_name()
	i := &g_in
	input_open(i, g_words[0])
	picture_need(i)
	i.sound = -1
	end := min(i.demuxer.duration_ns / 1000, MS_MOST * 1000)
	if end == 0 { // it does not say
		ending: Ending
		for p in input_next(i) {
			ending_add(&ending, i, p)
		}
		end = ending_us(&ending, i)
	}

	t := &i.demuxer.tracks[i.picture]
	pixels_open(t.width, t.height)
	letters := (^font.Renderer)(ipc.memory_new(size_of(font.Renderer)))
	file := ipc.font_request(.Mono)
	if file == nil || !font.text_open(letters, file, LABEL_SIZE) {
		utility.fail("the font cannot be used")
	}
	cell := [2]int{min(CELL_WIDTH, t.width), 0}
	whole: [2]int
	for {
		cell.y = height_shown(t, cell.x)
		whole = {columns * (cell.x + SHEET_GAP) + SHEET_GAP, rows * (cell.y + letters.height + SHEET_GAP) + SHEET_GAP}
		if (whole.x * whole.y <= SHEET_PIXELS && whole.y <= image.SIDE_MOST) || cell.x == 1 {
			break
		}
		cell.x = max(cell.x * 7 / 8, 1)
	}
	if cell.x < letters.width * LABEL_LETTERS {
		font.text_resize(letters, LABEL_SMALL)
	}
	pixels := ([^]u32)(ipc.memory_new(whole.x * whole.y * size_of(u32)))[:whole.x * whole.y]
	to := draw.surface(raw_data(pixels), whole.x, whole.x, whole.y)
	draw.fill(to, {0, 0, whole.x, whole.y}, SHEET_GROUND)
	scaler: image.Scaler
	from := [2]int{t.width, t.height}
	image.scale_begin(&scaler, from, cell, ipc.memory_new(image.scale_bytes(from, cell)), pixels_row)
	label_height := (whole.y - SHEET_GAP) / rows - cell.y - SHEET_GAP
	for n in 0 ..< columns * rows {
		at := [2]int{n % columns, n / columns} * {cell.x + SHEET_GAP, cell.y + label_height + SHEET_GAP} + SHEET_GAP
		p := packet_at(i, end * u64(2 * n + 1) / u64(2 * columns * rows)) // the middle of each part
		picture_decode(i, p, from)
		image.scale_restart(&scaler)
		for y in 0 ..< cell.y {
			image.scale_row(&scaler, y, pixels[(at.y + y) * whole.x + at.x:][:cell.x])
		}
		buffer: [32]u8
		ms := ms_of(p.pts_us)
		label := fmt.bprintf(buffer[:], "%i:%i%i:%i%i.%i%i%i", ms / 3_600_000, ms / 600_000 % 6, ms / 60_000 % 10, ms / 10_000 % 6, ms / 1000 % 10, ms / 100 % 10, ms / 10 % 10, ms % 10)
		x := at.x + max((cell.x - len(label) * letters.width) / 2, 0)
		within := draw.clipped(to, {at.x, at.y + cell.y, cell.x, label_height})
		for letter in label {
			font.ink_put(letters, within, x, at.y + cell.y + (label_height - letters.height) / 2, letter, SHEET_INK, SHEET_GROUND)
			x += letters.width
		}
	}
	still_save(out, jpeg, pixels, whole.x, whole.y, quality)
}

// The picture that is on the screen at a time.
packet_at :: proc "contextless" (i: ^Input, us: u64) -> (found: mkv.Packet) {
	mkv.seek(&i.demuxer, us)
	for p in input_next(i) {
		if found.size == 0 || p.pts_us <= us {
			found = p
		}
		if p.pts_us >= us {
			break
		}
	}
	if found.size == 0 {
		utility.fail(i.name, ": there is no picture in it")
	}
	return
}

// How high a picture of that width is in the shape that the file asks for.
height_shown :: proc "contextless" (t: ^mkv.Track, width: int) -> int {
	w, h := u64(t.width), u64(t.height)
	if t.shown_w > 0 && t.shown_h > 0 && t.shown_w <= 1 << 16 && t.shown_h <= 1 << 16 {
		w, h = t.shown_w, t.shown_h
	}
	return int(clamp((u64(width) * h + w / 2) / w, 1, u64(image.SIDE_MOST)))
}

// -- One picture as a file --

still_name :: proc "contextless" () -> (out: utility.Word, jpeg: bool) {
	out, _ = utility.option("o")
	jpeg = strings.ends_fold(out.text, ".jpg") || strings.ends_fold(out.text, ".jpeg")
	if !jpeg && !strings.ends_fold(out.text, ".png") {
		utility.fail(out.text, ": the name has to end in .png, .jpg or .jpeg")
	}
	return
}

still_save :: proc "contextless" (out: utility.Word, jpeg: bool, pixels: []u32, width, height, quality: int) {
	put :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		utility.save_put(bytes) // which ends the program if it fails
		return true
	}
	encoder := ipc.memory_new(max(size_of(image.Encoder), size_of(image.Jpeg_Encoder)))
	png, jpg := (^image.Encoder)(encoder), (^image.Jpeg_Encoder)(encoder)
	utility.save_begin(out.files, "", out.text)
	if jpeg {
		image.jpeg_begin(jpg, width, height, quality, put, nil)
	} else {
		image.png_begin(png, width, height, put)
	}
	for y in 0 ..< height {
		if jpeg {
			image.jpeg_row(jpg, pixels[y * width:][:width])
		} else {
			image.png_row(png, pixels[y * width:][:width])
		}
	}
	if !(image.jpeg_end(jpg) if jpeg else image.png_end(png)) {
		utility.save_forget()
		utility.fail(out.text, ": it could not be written")
	}
	utility.save_keep()
}
