/*
Looks at pictures and changes them, one step for each start. Services 52

  img.odin     the verbs
  source.odin  the rows that each of them makes
  blur.odin    rows that are made of many
  montage.odin many pictures in one

A picture is loaded whole. What comes out is made row by row and written as it is made, so that the largest one
needs no second place in memory. The new file only takes its place once it is complete.
*/
package img

import "lib:draw/font"
import "lib:draw/image"
import "lib:draw/svg"
import "lib:encoding/ini"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:system/utility"

QUALITY    :: 85 // our choice, of a JPEG
PAPER      :: u32(0xFFFFFF) // our choice: behind what is transparent, in a JPEG
OFFSET_MOST :: 1 << 20 // our choice: how far outside something may lie

g_picture, g_top: image.Picture
g_shape: image.Shape
g_scaler: image.Scaler
g_words: []utility.Word

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	verb: string
	_, verb, g_words = utility.open(start)
	switch verb {
	case "info":     info()
	case "crop":     crop()
	case "resize":   resize()
	case "rotate":   rotate()
	case "flip":     flip()
	case "pad":      pad()
	case "overlay":  overlay()
	case "annotate": annotate()
	case "adjust":   adjust()
	case "convert":  convert()
	case "blur":     blur()
	case "sharpen":  sharpen()
	case "invert":
		picture_open()
		save(g_shape.width, g_shape.height, invert_source)
	case "border":   border()
	case "montage":  montage()
	}
	utility.finish()
}

info :: proc "contextless" () {
	word := g_words[0]
	if d := drawing_open(word); d != nil {
		size := drawing_size(d)
		utility.put("format  svg\nwidth   ")
		utility.put_number(u64(size.x))
		utility.put("\nheight  ")
		utility.put_number(u64(size.y))
		utility.put("\nbytes   ")
		utility.put_number(word.files.channel.size)
		utility.put("\n")
		return
	}
	picture, error := image.load(word.files, 0)
	if picture.pixels == nil {
		utility.fail(word.text, ": ", image.load_error_text(error))
	}
	@(static, rodata)
	COLORS := [7]string{"gray", "", "rgb", "palette", "gray and alpha", "", "rgba"}
	@(static, rodata)
	KINDS := [image.Kind]string{.Unknown = "unknown", .Png = "png", .Jpeg = "jpeg", .Gif = "gif", .Webp = "webp", .Ico = "ico"}
	utility.put("format  ")
	start, _ := ipc.fs_read(word.files, 0)
	utility.put(KINDS[image.kind_of(start)])
	utility.put("\nwidth   ")
	utility.put_number(u64(picture.width))
	utility.put("\nheight  ")
	utility.put_number(u64(picture.height))
	utility.put("\ncolor   ")
	utility.put(COLORS[picture.color])
	utility.put("\ndepth   ")
	utility.put_number(u64(picture.depth))
	utility.put("\nbytes   ")
	utility.put_number(word.files.channel.size)
	utility.put("\n")
	if error != nil {
		utility.put("damaged ")
		utility.put(image.load_error_text(error))
		utility.put("\n")
		utility.finish(code = 1)
	}
}

convert :: proc "contextless" () {
	size: [2]int
	for name, i in ([2]string{"width", "height"}) {
		if value, given := utility.option(name); given {
			size[i] = option_number(name, value.text, 1, image.SIDE_MOST)
		}
	}
	d := drawing_open(g_words[0])
	if d == nil {
		if size != {} {
			utility.fail("only a drawing (SVG) has no size of its own. For a picture there is: img resize")
		}
		picture_open()
	} else {
		own := drawing_size(d)
		switch { // one side alone keeps the proportions
		case size == {}:   size = own
		case size.x == 0:  size.x = clamp((own.x * size.y + own.y / 2) / own.y, 1, image.SIDE_MOST)
		case size.y == 0:  size.y = clamp((own.y * size.x + own.x / 2) / own.x, 1, image.SIDE_MOST)
		}
		g_picture = drawing_draw(d, g_words[0].text, size)
		g_shape = image.shape_whole(&g_picture)
	}
	save(g_shape.width, g_shape.height, shape_source)
}

crop :: proc "contextless" () {
	picture_open()
	if !image.shape_cut(&g_shape, number(1), number(2), number(3), number(4)) {
		utility.fail("that part is not all in the picture, or it is empty")
	}
	save(g_shape.width, g_shape.height, shape_source)
}

rotate :: proc "contextless" () {
	turns: int
	switch g_words[1].text {
	case "90":  turns = 1
	case "180": turns = 2
	case "270": turns = 3
	case:       utility.fail("it turns by 90, 180 or 270, clockwise")
	}
	picture_open()
	for _ in 0 ..< turns {
		image.shape_turn(&g_shape)
	}
	save(g_shape.width, g_shape.height, shape_source)
}

flip :: proc "contextless" () {
	way := g_words[1].text
	if way != "h" && way != "v" {
		utility.fail("it flips h, left and right, or v, top and bottom")
	}
	picture_open()
	image.shape_flip(&g_shape, across = way == "h")
	save(g_shape.width, g_shape.height, shape_source)
}

resize :: proc "contextless" () {
	width, height := side(1), side(2)
	picture_open()
	if _, fit := utility.option("fit"); fit { // the largest with the same proportions
		w, h := g_shape.width, g_shape.height
		if width * h <= height * w {
			height = max((width * h + w / 2) / w, 1)
		} else {
			width = max((height * w + h / 2) / h, 1)
		}
	}
	size_check(width, height)
	from, to := [2]int{g_shape.width, g_shape.height}, [2]int{width, height}
	image.scale_begin(&g_scaler, from, to, ipc.memory_new(image.scale_bytes(from, to)), proc "contextless" (_: rawptr, y: int, into: []u32) {
		shape_source(y, into)
	})
	save(width, height, proc "contextless" (y: int, into: []u32) {
		image.scale_row(&g_scaler, y, into)
	})
}

pad :: proc "contextless" () {
	width, height := side(1), side(2)
	picture_open()
	if width < g_shape.width || height < g_shape.height {
		utility.fail("the picture is larger than that")
	}
	g_pad = {ground = 0, x = (width - g_shape.width) / 2, y = (height - g_shape.height) / 2, width = width}
	if g_picture.alpha == nil {
		g_pad.ground = 0xFF000000
	}
	if bg, given := utility.option("bg"); given {
		g_pad.ground = 0xFF000000 | color(bg.text)
	}
	size_check(width, height)
	save(width, height, pad_source)
}

border :: proc "contextless" () {
	thick := number(1)
	if thick < 1 || thick > image.SIDE_MOST / 2 {
		utility.fail("a border has 1 to 8192 pixels")
	}
	g_pad.ground = 0xFF000000 | color(g_words[2].text)
	picture_open()
	width, height := g_shape.width + 2 * thick, g_shape.height + 2 * thick
	if width > image.SIDE_MOST || height > image.SIDE_MOST {
		utility.fail("a side has 1 to 16384 pixels")
	}
	size_check(width, height)
	g_pad.x, g_pad.y = thick, thick
	save(width, height, border_source)
}

overlay :: proc "contextless" () {
	at := [2]int{number(2), number(3)}
	picture_open()
	g_top = load(g_words[1])
	g_overlay_at = at
	save(g_shape.width, g_shape.height, overlay_source)
}

annotate :: proc "contextless" () {
	kind, words := g_words[1].text, g_words[2:]
	need: int
	switch kind {
	case "rect": need = 5
	case "line": need = 5
	case "text": need = 4
	case:        utility.fail("it draws rect x y w h color, line x1 y1 x2 y2 color, or text x y color words")
	}
	if len(words) != need {
		utility.fail("use: annotate <in> ", "text x y color words -o <out>" if kind == "text" else "rect x y w h color -o <out>" if kind == "rect" else "line x1 y1 x2 y2 color -o <out>")
	}
	m := &g_mark
	m.thick, m.size = 3, 24 // our choice
	if value, given := utility.option("width"); given {
		m.thick = option_number("width", value.text, 1, 256)
	}
	if value, given := utility.option("size"); given {
		m.size = option_number("size", value.text, 6, 128)
	}
	m.a = {number(2), number(3)}
	if kind == "text" {
		m.color, m.text = color(words[2].text), words[3].text
		mark_text_open()
	} else {
		m.is_line = kind == "line"
		m.b = {number(4), number(5)}
		m.color = color(words[4].text)
		if !m.is_line && (m.b.x < 1 || m.b.y < 1) {
			utility.fail("a rectangle has a width and a height")
		}
	}
	picture_open()
	mark_begin()
	save(g_shape.width, g_shape.height, mark_source)
}

adjust :: proc "contextless" () {
	brightness, contrast := 0, 0
	if value, given := utility.option("brightness"); given {
		brightness = option_number("brightness", value.text, -100, 100)
	}
	if value, given := utility.option("contrast"); given {
		contrast = option_number("contrast", value.text, -100, 100)
	}
	_, g_adjust.gray = utility.option("gray")
	// Contrast goes from none at -100 to twice as much at 100, around the middle; brightness to black and white.
	for &to, from in g_adjust.levels {
		value := (from - 128) * (100 + contrast) / 100 + 128 + brightness * 255 / 100
		to = u8(clamp(value, 0, 255))
	}
	picture_open()
	save(g_shape.width, g_shape.height, adjust_source)
}

// -- Words --

// A whole number, which may be below zero. Services 22.10 has how to write one that is.
number :: proc "contextless" (index: int) -> int {
	value, ok := number_read(g_words[index].text)
	if !ok {
		utility.fail(g_words[index].text, " is not a number that fits here")
	}
	return value
}

number_read :: proc "contextless" (text: string) -> (value: int, ok: bool) {
	below := len(text) > 0 && text[0] == '-'
	amount := strconv.parse_u64(text[1:] if below else text) or_return
	return -int(amount) if below else int(amount), amount <= OFFSET_MOST
}

option_number :: proc "contextless" (name, text: string, least, most: int) -> int {
	value, ok := number_read(text)
	if !ok || value < least || value > most {
		utility.fail("--", name, " does not go to ", text)
	}
	return value
}

side :: proc "contextless" (index: int) -> int {
	value := number(index)
	if value < 1 || value > image.SIDE_MOST {
		utility.fail("a side has 1 to 16384 pixels")
	}
	return value
}

size_check :: proc "contextless" (width, height: int) {
	if width * height > image.PIXELS_MOST {
		utility.fail("a picture has at most 24 million pixels")
	}
}

color :: proc "contextless" (text: string) -> u32 {
	value, ok := ini.parse_color(text)
	if !ok {
		utility.fail(text, " is not a color like #FF8000")
	}
	return value
}

// -- Files --

picture_open :: proc "contextless" () {
	g_picture = load(g_words[0])
	g_shape = image.shape_whole(&g_picture)
}

// Nothing is made of a damaged picture, as nobody would see it in what comes out.
load :: proc "contextless" (word: utility.Word) -> image.Picture {
	if d := drawing_open(word); d != nil {
		return drawing_draw(d, word.text, drawing_size(d))
	}
	picture, error := image.load(word.files, 0, alpha = true)
	if error != nil {
		utility.fail(word.text, ": ", image.load_error_text(error))
	}
	if picture.blended {
		utility.fail(word.text, ": the picture is too large to keep its transparency")
	}
	return picture
}

DRAWING_PIXELS :: 16_000_000 // our choice: 64 MiB, beside which there is room for all that drawing takes

// Nil if it is no drawing, but maybe a picture.
drawing_open :: proc "contextless" (word: utility.Word) -> ^svg.Drawing {
	d, wrong, disk := svg.file_open(word.files)
	if disk != .None {
		utility.fail(word.text, ": ", ipc.fs_error_text(disk))
	}
	if d == nil && wrong != .Not_Svg && wrong != .None {
		utility.fail(word.text, ": ", svg.error_text(wrong))
	}
	return d
}

// In whole pixels, as it says itself.
drawing_size :: proc "contextless" (d: ^svg.Drawing) -> [2]int {
	return {int(clamp(d.width, 1, f64(image.SIDE_MOST)) + 0.5), int(clamp(d.height, 1, f64(image.SIDE_MOST)) + 0.5)}
}

drawing_draw :: proc "contextless" (d: ^svg.Drawing, name: string, size: [2]int) -> image.Picture {
	if size.x * size.y > DRAWING_PIXELS {
		utility.fail(name, ": a drawing becomes a picture of at most 16 million pixels")
	}
	if strings.find_fold(d.text, "<text") >= 0 {
		@(static) fonts: [svg.Family]font.Font
		@(static, rodata) FONTS := [svg.Family]ipc.Font_Name{.Sans = .Sans, .Serif = .Serif, .Mono = .Mono}
		for which, family in FONTS {
			if fonts[family].glyphs == 0 {
				ok: bool
				if fonts[family], ok = font.open(ipc.font_request(which)); !ok {
					utility.fail("the fonts for the text in it cannot be read")
				}
			}
			d.fonts[family] = &fonts[family]
		}
	}
	picture, error := svg.picture(d, size.x, size.y)
	if error != .None {
		utility.fail(name, ": ", svg.error_text(error))
	}
	svg.file_drop(d)
	return picture
}

// Makes row `y` of what comes out, as 0xAARRGGBB
Source :: #type proc "contextless" (y: int, into: []u32)

// Writes the file behind -o, of the kind that its name says.
save :: proc "contextless" (width, height: int, source: Source) {
	out, _ := utility.option("o")
	jpeg := strings.ends_fold(out.text, ".jpg") || strings.ends_fold(out.text, ".jpeg")
	if !jpeg && !strings.ends_fold(out.text, ".png") {
		utility.fail(out.text, ": the name has to end in .png, .jpg or .jpeg")
	}
	quality := QUALITY
	if value, given := utility.option("quality"); given {
		quality = option_number("quality", value.text, 1, 100)
	}
	put :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		utility.save_put(bytes) // which ends the program if it fails
		return true
	}
	row := ([^]u32)(ipc.memory_new(width * size_of(u32)))[:width]
	encoder := ipc.memory_new(max(size_of(image.Encoder), size_of(image.Jpeg_Encoder)))
	png, jpg := (^image.Encoder)(encoder), (^image.Jpeg_Encoder)(encoder)
	utility.save_begin(out.files, "", out.text)
	if jpeg {
		image.jpeg_begin(jpg, width, height, quality, put)
	} else {
		image.png_begin(png, width, height, put, alpha = g_picture.alpha != nil)
	}
	for y in 0 ..< height {
		source(y, row)
		if jpeg {
			for &pixel in row {
				pixel = over(pixel, 0xFF000000 | PAPER)
			}
			image.jpeg_row(jpg, row)
		} else {
			image.png_row(png, row)
		}
	}
	if !(image.jpeg_end(jpg) if jpeg else image.png_end(png)) {
		utility.save_forget()
		utility.fail(out.text, ": it could not be written")
	}
	utility.save_keep()
}

// One color over another, neither multiplied with its alpha. PNG 3rd edition, 13.16
over :: proc "contextless" (top, below: u32) -> u32 {
	a := top >> 24
	if a == 255 || below >> 24 == 0 {
		return top
	}
	if a == 0 {
		return below
	}
	rest := (255 - a) * (below >> 24) // in 255 parts of 255
	whole := a * 255 + rest
	mixed := (whole + 127) / 255 << 24
	for shift := uint(0); shift < 24; shift += 8 {
		t, b := top >> shift & 255, below >> shift & 255
		mixed |= (t * a * 255 + b * rest + whole / 2) / whole << shift
	}
	return mixed
}
