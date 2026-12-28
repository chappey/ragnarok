package vid

import "lib:draw/image"
import "lib:ipc"
import "lib:media/mkv"
import "lib:strings"
import "lib:system/utility"

/*
GIF files that move. https://www.w3.org/Graphics/GIF/spec-gif89a.txt (version 89a, July 1990), whose sections have no
anchors, so they are given by number.

Each picture has 255 colors of its own, and only has what has changed since the one before: the smallest rectangle
around that, in which all other pixels are transparent. One in which nothing has changed only makes the one before
stay longer. So a picture is kept until it is known how long it stays, and none but that one is in memory.
*/

GIF_FPS     :: 10_000 // our choice, in thousandths, as are the next ones
GIF_WIDTH   :: 480
GIF_PIXELS  :: 4_000_000
GIF_CLEAR   :: 255 // the color that leaves what is there
@(private="file")
BINS        :: 1 << 15 // colors with the same 5 upper bits of each part count as one
@(private="file")
HUNDREDTHS  :: 10_000 // in microseconds

@(private="file")
g: struct {
	width, height: int,
	seen:          []u32, // the last picture, in all its colors
	indexes:       []u8, // of the one that is kept
	kept:          bool,
	kept_at:       u64, // when it begins, in hundredths of a second
	low, high:     [2]int, // the rectangle of it that has changed. `high` is behind it
	palette:       [256][3]u8,
	bins:          [BINS]Bin,
	used:          [BINS]u16, // the bins that have colors, sorted into boxes
	index_of:      [BINS]u8,
	writer:        Lzw_Writer,
}

@(private="file")
Bin :: struct {
	count:   u32,
	r, g, b: u32, // sums
}

gif :: proc "contextless" () {
	fps := u64(GIF_FPS)
	if word, given := utility.option("fps"); given {
		if fps = decimal(word.text); fps < 100 || fps > 50_000 { // many programs show less than 2 hundredths as 10
			utility.fail("a GIF has 0.1 to 50 pictures a second")
		}
	}
	out, _ := utility.option("o")
	if !strings.ends_fold(out.text, ".gif") {
		utility.fail(out.text, ": the name has to end in .gif")
	}
	i := &g_in
	input_open(i, g_words[0])
	picture_need(i)
	i.sound = -1
	t := &i.demuxer.tracks[i.picture]
	g.width = number_option("width", min(GIF_WIDTH, t.width), 1, image.SIDE_MOST)
	g.height = height_shown(t, g.width)
	if g.width * g.height > GIF_PIXELS {
		utility.fail("a GIF has at most 4 million pixels, so take a smaller --width")
	}
	pixels_open(t.width, t.height)
	count := g.width * g.height
	from, to := [2]int{t.width, t.height}, [2]int{g.width, g.height}
	scaler: image.Scaler
	image.scale_begin(&scaler, from, to, ipc.memory_new(image.scale_bytes(from, to)), pixels_row)
	memory := ipc.memory_new(count * (2 * size_of(u32) + 1))
	small := ([^]u32)(memory)[:count]
	g.seen = ([^]u32)(memory[count * size_of(u32):])[:count]
	g.indexes = memory[2 * count * size_of(u32):][:count]

	utility.save_begin(out.files, "", out.text)
	head := [13]u8{'G', 'I', 'F', '8', '9', 'a', u8(g.width), u8(g.width >> 8), u8(g.height), u8(g.height >> 8), 0x70, 0, 0} // sections 17 and 18
	utility.save_put(head[:])
	// Again and again, for ever. Section 26 only has the frame: what is in it is from Netscape, and in no specification.
	utility.save_put(transmute([]u8)string("\x21\xFF\x0BNETSCAPE2.0\x03\x01\x00\x00\x00"))

	// Of the pictures between two that are wanted only the last one is.
	due :: proc "contextless" (us, fps: u64) -> (number: u64) { // the first that is wanted from a time on
		return ((max(us, 1000) - 1000) * fps + 999_999_999) / 1_000_000_000 // 1 ms early, as the times in a file are rounded
	}
	begin :: proc "contextless" (number, fps: u64) -> (us: u64) {
		return number * 1_000_000_000 / fps
	}
	show :: proc "contextless" (i: ^Input, p: mkv.Packet, from: [2]int, scaler: ^image.Scaler, small: []u32, at: u64) {
		picture_decode(i, p, from)
		image.scale_restart(scaler)
		for y in 0 ..< g.height {
			image.scale_row(scaler, y, small[y * g.width:][:g.width])
		}
		picture_add(small, at)
	}
	ending: Ending
	held: mkv.Packet
	number := u64(0)
	for p in input_next(i) {
		ending_add(&ending, i, p)
		next := due(p.pts_us, fps)
		if held.size > 0 && next > number {
			show(i, held, from, &scaler, small, (begin(number, fps) + HUNDREDTHS / 2) / HUNDREDTHS)
		}
		if held.size > 0 {
			number = next
		}
		held = p
	}
	if held.size == 0 {
		utility.fail(i.name, ": there is no picture in it")
	}
	end := ending_us(&ending, i)
	if begin(number, fps) + 2 * HUNDREDTHS <= end || !g.kept {
		show(i, held, from, &scaler, small, (begin(number, fps) + HUNDREDTHS / 2) / HUNDREDTHS)
	}
	picture_put(max((end + HUNDREDTHS / 2) / HUNDREDTHS, g.kept_at + 2))
	utility.save_put({0x3B}) // section 27
	utility.save_keep()
}

// Takes the picture that begins at a time.
@(private="file")
picture_add :: proc "contextless" (now: []u32, at: u64) {
	is_first := !g.kept
	low, high := [2]int{g.width, g.height}, [2]int{}
	if is_first {
		low, high = high, low
	} else {
		for y in 0 ..< g.height {
			for pixel, x in now[y * g.width:][:g.width] {
				if pixel != g.seen[y * g.width + x] {
					low, high = {min(low.x, x), min(low.y, y)}, {max(high.x, x + 1), y + 1}
				}
			}
		}
		if high.y == 0 {
			return
		}
		picture_put(at)
	}
	g.kept, g.kept_at, g.low, g.high = true, at, low, high

	for &bin in g.bins {
		bin = {}
	}
	bin_of :: #force_inline proc "contextless" (pixel: u32) -> u32 {
		return pixel >> 9 & 0x7C00 | pixel >> 6 & 0x3E0 | pixel >> 3 & 0x1F
	}
	for y in low.y ..< high.y {
		for x in low.x ..< high.x {
			pixel := now[y * g.width + x]
			if is_first || pixel != g.seen[y * g.width + x] {
				bin := &g.bins[bin_of(pixel)]
				bin.count += 1
				bin.r += pixel >> 16 & 255
				bin.g += pixel >> 8 & 255
				bin.b += pixel & 255
			}
		}
	}
	palette_make()
	at := 0
	for y in low.y ..< high.y {
		for x in low.x ..< high.x {
			pixel, seen := now[y * g.width + x], &g.seen[y * g.width + x]
			if is_first || pixel != seen^ {
				g.indexes[at] = g.index_of[bin_of(pixel)]
				seen^ = pixel
			} else {
				g.indexes[at] = GIF_CLEAR
			}
			at += 1
		}
	}
}

@(private="file")
Color_Box :: struct {
	from, to: int, // in `used`
	spread:   f64, // the sum over its pixels of how far they are from the middle, squared, for the part with most
	part:     uint, // that part: how far its bits are up in the number of a bin
	middle:   f64,
}

/*
Finds the colors that stand for all. It begins with one box around all of them, and cuts the box that is wrong by the
most in the middle, until there are as many as a palette has. Each box becomes the mean of its pixels.
*/
@(private="file")
palette_make :: proc "contextless" () {
	boxes: [GIF_CLEAR]Color_Box
	count := 0
	for bin, i in g.bins {
		if bin.count > 0 {
			g.used[count] = u16(i)
			count += 1
		}
	}
	boxes[0] = box_make(0, count)
	count = 1
	for count < len(boxes) {
		worst := 0
		for box, i in boxes[:count] {
			if box.spread > boxes[worst].spread {
				worst = i
			}
		}
		box := boxes[worst]
		if box.spread <= 0 {
			break
		}
		at := box.from
		for i in box.from ..< box.to {
			if f64(g.used[i] >> box.part & 31) <= box.middle {
				g.used[at], g.used[i] = g.used[i], g.used[at]
				at += 1
			}
		}
		if at == box.from || at == box.to { // it cannot be, but for how numbers are rounded
			boxes[worst].spread = 0
			continue
		}
		boxes[worst], boxes[count] = box_make(box.from, at), box_make(at, box.to)
		count += 1
	}
	g.palette = {}
	for box, i in boxes[:count] {
		sum: [4]u64
		for number in g.used[box.from:box.to] {
			bin := &g.bins[number]
			sum += {u64(bin.r), u64(bin.g), u64(bin.b), u64(bin.count)}
			g.index_of[number] = u8(i)
		}
		half := sum[3] / 2
		g.palette[i] = {u8((sum[0] + half) / sum[3]), u8((sum[1] + half) / sum[3]), u8((sum[2] + half) / sum[3])}
	}
}

@(private="file")
box_make :: proc "contextless" (from, to: int) -> (box: Color_Box) {
	box = {from = from, to = to}
	for part := uint(0); part <= 10; part += 5 {
		count, sum, squares: u64
		for number in g.used[from:to] {
			weight, level := u64(g.bins[number].count), u64(number >> part & 31)
			count += weight
			sum += weight * level
			squares += weight * level * level
		}
		middle := f64(sum) / f64(count)
		if spread := f64(squares) - f64(sum) * middle; spread > box.spread {
			box.spread, box.part, box.middle = spread, part, middle
		}
	}
	if box.spread < 1e-6 {
		box.spread = 0
	}
	return
}

// Writes the picture that is kept, which stays until `end`.
@(private="file")
picture_put :: proc "contextless" (end: u64) {
	delay := end - g.kept_at
	LONGEST :: 65535
	frame_put(g.low, g.high, u16(min(delay, LONGEST)), g.indexes)
	for delay > LONGEST { // then a pixel follows that changes nothing
		delay -= LONGEST
		frame_put({0, 0}, {1, 1}, u16(clamp(delay, 2, LONGEST)), {GIF_CLEAR})
	}
}

@(private="file")
frame_put :: proc "contextless" (low, high: [2]int, delay: u16, indexes: []u8) {
	size := high - low
	control := [8]u8{0x21, 0xF9, 4, 1 << 2 | 1, u8(delay), u8(delay >> 8), GIF_CLEAR, 0} // section 23: it stays, and has a clear color
	place := [10]u8{0x2C, u8(low.x), u8(low.x >> 8), u8(low.y), u8(low.y >> 8), u8(size.x), u8(size.x >> 8), u8(size.y), u8(size.y >> 8), 0x80 | 7} // section 20: 2^8 colors
	utility.save_put(control[:])
	utility.save_put(place[:])
	for &color in g.palette { // section 21
		utility.save_put(color[:])
	}
	lzw_put(&g.writer, indexes[:size.x * size.y])
}

// -- LZW, section 22 and Appendix F --

@(private="file")
LZW_CLEAR :: 256
@(private="file")
LZW_END :: 257
@(private="file")
LZW_CODES :: 4096 // of at most 12 bits
@(private="file")
LZW_SLOTS :: 1 << 13 // our choice: twice the codes

@(private="file")
Lzw_Writer :: struct {
	bits:      u32,
	bit_count: uint,
	width:     uint, // of a code
	next:      u32, // the code that is made next
	slots:     [LZW_SLOTS]u32, // a code and a pixel behind it, and in the lower 12 bits the code for both. 0 is empty
	block:     [256]u8, // its length and up to 255 bytes. Section 15
	count:     int,
}

@(private="file")
lzw_put :: proc "contextless" (w: ^Lzw_Writer, indexes: []u8) {
	w.bits, w.bit_count, w.count = 0, 0, 0
	utility.save_put({8}) // the bits of a pixel
	lzw_reset(w)
	code_put(w, LZW_CLEAR)
	before := u32(indexes[0])
	for index in indexes[1:] {
		key := before << 8 | u32(index)
		at := key * 0x9E3779B1 >> 19 // the upper 13 bits of a product with 2^32 over the golden ratio
		for w.slots[at] != 0 && w.slots[at] >> 12 != key {
			at = (at + 1) % LZW_SLOTS
		}
		if w.slots[at] != 0 {
			before = w.slots[at] & 0xFFF
			continue
		}
		code_put(w, before)
		if w.next < LZW_CODES {
			w.slots[at] = key << 12 | w.next
			lzw_grow(w)
		} else {
			code_put(w, LZW_CLEAR)
			lzw_reset(w)
		}
		before = u32(index)
	}
	code_put(w, before)
	lzw_grow(w) // whoever reads it makes one more here
	code_put(w, LZW_END)
	if w.bit_count > 0 {
		byte_put(w, u8(w.bits))
	}
	block_put(w)
	utility.save_put({0}) // section 16
}

@(private="file")
lzw_reset :: proc "contextless" (w: ^Lzw_Writer) {
	w.slots = {}
	w.width, w.next = 9, LZW_END + 1
}

// A code more. Codes are wider from the first on that does not fit.
@(private="file")
lzw_grow :: proc "contextless" (w: ^Lzw_Writer) {
	if w.next == 1 << w.width && w.width < 12 {
		w.width += 1
	}
	w.next += 1
}

@(private="file")
code_put :: proc "contextless" (w: ^Lzw_Writer, code: u32) {
	w.bits |= code << w.bit_count
	w.bit_count += w.width
	for w.bit_count >= 8 {
		byte_put(w, u8(w.bits))
		w.bits >>= 8
		w.bit_count -= 8
	}
}

@(private="file")
byte_put :: proc "contextless" (w: ^Lzw_Writer, byte: u8) {
	w.count += 1
	w.block[w.count] = byte
	if w.count == 255 {
		block_put(w)
	}
}

@(private="file")
block_put :: proc "contextless" (w: ^Lzw_Writer) {
	if w.count > 0 {
		w.block[0] = u8(w.count)
		utility.save_put(w.block[:w.count + 1])
	}
	w.count = 0
}
