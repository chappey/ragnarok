package read

import "lib:draw"
import "lib:image"
import "lib:ipc"
import "lib:office"
import "lib:theme"

/*
Pictures in a text. They are decoded once, not larger than a window shows them, and made to fit when they are first
drawn. All that has no room says what it is instead.
*/

// Our choices
PICTURES_MOST :: 512
STORE_BYTES   :: 4 << 20 // of one store, and so of one picture
STORES_MOST   :: 6
FITTED_BYTES  :: 8 << 20 // of those that were made to fit
SIDE_MOST     :: 1600
HEIGHT_MOST   :: 4096 // as it is drawn
PICTURE_PAD   :: 6 // above and below
PICTURE_GROUND :: 0xFFFFFF // what is clear is as on paper, which is what it was made for

Picture :: struct {
	path:        string, // only while the file is read
	natural:     [2]int, // in 1/96 of an inch, or 0
	about:       [120]u8,
	about_count: int,
	size:        [2]int, // of `pixels`
	pixels:      [^]u32,
	fitted:      [2]int, // of its place in the fitted ones
	fitted_at:   int, // pixels
	round:       u32, // it is there if this is that of Fitted
}

Fitted :: struct {
	pixels: [^]u32, // or nil
	count:  int,
	round:  u32, // each begins with all of the room
}

// How large it is in the window
picture_size :: proc "contextless" (f: ^Flow, block: ^Block) -> (size: [2]int) {
	p := &f.pictures[block.number]
	size = p.natural if p.natural.x > 0 && p.natural.y > 0 else p.size
	size = size * f.size / 16 // our choice: 1/96 of an inch is a pixel for letters of that size
	if room := max(f.width - left_of(block, f.width), 1); size.x > room {
		size = {room, size.y * room / size.x}
	}
	return {max(size.x, 1), clamp(size.y, 1, HEIGHT_MOST)}
}

pictures_load :: proc "contextless" (d: ^Document, w: ^office.Document) {
	f := &d.flow
	store: []u32
	stores := 0
	for &p, i in f.pictures[:f.picture_count] {
		loading_check()
		found := false
		for &other in f.pictures[:i] { // the same one again, such as a logo
			if other.path == p.path {
				p.pixels, p.size, found = other.pixels, other.size, true
				break
			}
		}
		if found {
			continue
		}
		bytes, error := office.document_picture(w, p.path)
		if error != .None {
			continue
		}
		head, bad := image.header(bytes)
		if bad != .None {
			continue
		}
		by := 1
		for max(head.width, head.height) / by > SIDE_MOST || shrunk(head, by).x * shrunk(head, by).y * 4 > STORE_BYTES {
			by += 1
		}
		size := shrunk(head, by)
		if size.x * size.y > len(store) {
			if stores == STORES_MOST {
				continue
			}
			at := ([^]u32)(piece_take(d, STORE_BYTES))
			if at == nil {
				continue
			}
			store = at[:STORE_BYTES / 4]
			stores += 1
		}
		if picture_decode(bytes, head, by, store) {
			p.pixels, p.size = raw_data(store), size
			store = store[size.x * size.y:]
		}
	}
	for &block in f.blocks[:f.block_count] {
		if block.kind == .Picture && f.pictures[block.number].pixels == nil {
			block.kind, block.number = .Paragraph, 0 // its name is there already
			d.extras += {.Pictures}
		}
	}
}

@(private = "file")
shrunk :: proc "contextless" (head: image.Picture, by: int) -> [2]int {
	return {(head.width + by - 1) / by, (head.height + by - 1) / by}
}

// One picture on its way into the store: rows come from the top, and `by` of them become one.
@(private = "file")
Shrink :: struct {
	into:  []u32,
	by:    int,
	width: int, // of the picture
	size:  [2]int,
	sums:  [SIDE_MOST][3]u32,
}

@(private = "file")
g_shrink: Shrink
@(private = "file")
g_row: [image.SIDE_MOST]u32

@(private = "file")
picture_decode :: proc "contextless" (bytes: []u8, head: image.Picture, by: int, store: []u32) -> bool {
	s := &g_shrink
	s^ = {into = store, by = by, width = head.width, size = shrunk(head, by)}
	for &pixel in store[:s.size.x * s.size.y] {
		pixel = PICTURE_GROUND // where a damaged one ends
	}
	if image.kind_of(bytes) == .Jpeg { // a band at a time, as a photo can be larger than memory
		band := head.width * image.JPEG_BAND_ROWS * size_of(u32)
		if !memory_fits(size_of(image.Jpeg_Decoder) + band) {
			return false
		}
		decoder := ([^]u8)(ipc.memory_new(size_of(image.Jpeg_Decoder)))
		defer ipc.memory_free(decoder, size_of(image.Jpeg_Decoder))
		rows_at := ipc.memory_new(band)
		defer ipc.memory_free(rows_at, band)
		j, rows := (^image.Jpeg_Decoder)(decoder), ([^]u32)(rows_at)[:band / 4]
		if _, error := image.jpeg_open(j, bytes); error != .None {
			return false
		}
		y := 0
		for y < head.height {
			count, _ := image.jpeg_band(j, rows)
			if count == 0 {
				break
			}
			for i in 0 ..< count {
				row_take(s, y + i, rows[i * head.width:][:head.width], head.height)
			}
			y += count
		}
		return y > 0
	}
	if !memory_fits(head.width * head.height * 3 + head.work + 1 << 20) { // and its decoder
		return false
	}
	p, _ := image.load_bytes(bytes, PICTURE_GROUND)
	if p.pixels == nil {
		return false
	}
	defer image.drop(&p)
	shape := image.shape_whole(&p)
	for y in 0 ..< min(p.rows, p.height) {
		image.shape_row(&p, shape, y, g_row[:])
		row_take(s, y, g_row[:p.width], p.height)
	}
	return true
}

@(private = "file")
row_take :: proc "contextless" (s: ^Shrink, y: int, row: []u32, height: int) {
	if s.by == 1 {
		copy(s.into[y * s.size.x:], row)
		return
	}
	for pixel, x in row {
		s.sums[x / s.by] += {pixel >> 16 & 0xFF, pixel >> 8 & 0xFF, pixel & 0xFF}
	}
	rows := y % s.by + 1
	if rows < s.by && y + 1 < height {
		return
	}
	for &sum, x in s.sums[:s.size.x] {
		count := u32(rows * min(s.by, s.width - x * s.by))
		sum = (sum + count / 2) / count
		s.into[y / s.by * s.size.x + x] = sum.r << 16 | sum.g << 8 | sum.b
		sum = {}
	}
}

// Draws one, made to fit if there is room for that, or else as it comes.
picture_draw :: proc "contextless" (d: ^Document, to: draw.Surface, block: ^Block, x, y: int, is_found: bool) {
	f := &d.flow
	p, size := &f.pictures[block.number], picture_size(f, block)
	if is_found {
		draw.stroke(to, {x - theme.BORDER_SIZE, y - theme.BORDER_SIZE, size.x + 2 * theme.BORDER_SIZE, size.y + 2 * theme.BORDER_SIZE}, theme.BORDER_SIZE, theme.ACCENT)
	}
	from := draw.surface(p.pixels, p.size.x, p.size.x, p.size.y)
	if size == p.size {
		draw.blit(to, x, y, from, {0, 0, size.x, size.y})
		return
	}
	c := &f.fitted
	if p.round != c.round || p.fitted != size {
		if !picture_fit(d, p, size) {
			draw.stretch(to, {x, y, size.x, size.y}, from, from.clip)
			return
		}
	}
	draw.blit(to, x, y, draw.surface(c.pixels[p.fitted_at:], size.x, size.x, size.y), {0, 0, size.x, size.y})
}

@(private = "file")
picture_fit :: proc "contextless" (d: ^Document, p: ^Picture, size: [2]int) -> bool {
	c := &d.flow.fitted
	pixels, work := size.x * size.y, image.scale_bytes(p.size, size)
	if pixels > FITTED_BYTES / 4 || !memory_fits(work) {
		return false
	}
	if c.pixels == nil {
		c.pixels = ([^]u32)(piece_take(d, FITTED_BYTES))
		c.round = 1
		if c.pixels == nil {
			return false
		}
	}
	if c.count + pixels > FITTED_BYTES / 4 {
		c.count = 0
		c.round += 1
	}
	memory := ipc.memory_new(work)
	defer ipc.memory_free(memory, work)
	s: image.Scaler
	image.scale_begin(&s, p.size, size, memory, proc "contextless" (user_ptr: rawptr, y: int, into: []u32) {
		p := (^Picture)(user_ptr)
		for &pixel, x in into {
			pixel = p.pixels[y * p.size.x + x] | 0xFF00_0000
		}
	}, p)
	for y in 0 ..< size.y {
		image.scale_row(&s, y, c.pixels[c.count + y * size.x:][:size.x])
	}
	p.fitted, p.fitted_at, p.round = size, c.count, c.round
	c.count += pixels
	return true
}