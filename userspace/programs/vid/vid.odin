/*
Looks at Matroska videos and changes them, one step for each start. Services 53

  vid.odin     the verbs
  input.odin   packets and pictures out of the files that it reads
  sound.odin   sound that has to become other sound
  output.odin  the new file

What can stay as it is gets copied, packet by packet. So cutting and joining lose nothing and take no longer than
reading the file. Pictures are only made anew if their size changes, and sound only if its speed does.
*/
package vid

import "lib:fmt"
import "lib:image"
import "lib:ipc"
import "lib:math"
import "lib:mkv"
import "lib:tool"

QUALITY       :: 90 // our choice, of pictures that are made anew
STILL_QUALITY :: 95 // our choice, of one that is taken out as a JPEG
MS_MOST       :: 1 << 32 // our choice: 49 days

g_words: []tool.Word
g_in: Input

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	verb: string
	_, verb, g_words = tool.open(start)
	switch verb {
	case "info":   info()
	case "trim":   trim()
	case "concat": concat()
	case "frame":  frame()
	case "frames": frames()
	case "crop":   crop()
	case "resize": resize()
	case "speed":  speed()
	case "mute":   mute()
	case "audio":  audio()
	}
	tool.finish()
}

info :: proc "contextless" () {
	i := &g_in
	input_open(i, g_words[0])
	count := 0
	ending: Ending
	for p in input_next(i) {
		count += 1 if p.track == i.picture else 0
		ending_add(&ending, i, p)
	}
	ms := ms_of(ending_us(&ending, i))
	line :: proc "contextless" (name: string, value: u64) {
		tool.put(name)
		tool.put_number(value)
		tool.put("\n")
	}
	line("duration_ms ", ms)
	if i.picture >= 0 {
		t := &i.demuxer.tracks[i.picture]
		tool.put("video       mjpeg\n")
		line("width       ", u64(t.width))
		line("height      ", u64(t.height))
		line("frames      ", u64(count))
		buffer: [32]u8
		rate := (u64(count) * 100_000 + ms / 2) / max(ms, 1)
		tool.put("fps         ")
		tool.put(fmt.bprintf(buffer[:], "%i.%i%i\n", rate / 100, rate / 10 % 10, rate % 10))
	}
	if i.sound >= 0 {
		t := &i.demuxer.tracks[i.sound]
		tool.put("audio       flac\n" if t.codec == .Flac else "audio       pcm\n")
		line("rate        ", u64(t.rate))
		line("channels    ", u64(t.channels))
		line("depth       ", u64(t.depth))
	}
	line("bytes       ", i.size)
}

trim :: proc "contextless" () {
	i := &g_in
	from, to := time_us(1), time_us(2)
	if to <= from {
		tool.fail("the end has to come after the start")
	}
	file_open(i, g_words[0])
	out := out_name()
	c := (^mkv.Cut)(ipc.memory_new(size_of(mkv.Cut)))
	memory := ipc.memory_new(MUX_BYTES + PACKET_BYTES)[:MUX_BYTES + PACKET_BYTES]
	tool.save_begin(out.files, "", out.text)
	mkv.cut_begin(c, from, to, i.size, memory[:MUX_BYTES], memory[MUX_BYTES:], i, input_read, out_write, out_patch)
	for mkv.cut_next(c) {}
	if c.error != .None {
		tool.save_forget()
		tool.fail(i.name, ": ", mkv.cut_error_text(c))
	}
	tool.save_keep()
}
concat :: proc "contextless" () {
	i := &g_in
	@(static) first: Input
	@(static) header, other: mkv.Flac_Header
	input_open(&first, g_words[0])
	if first.sound >= 0 && first.demuxer.tracks[first.sound].codec == .Flac {
		flac_header_read(&first, &header)
	}
	for word in g_words[1:] { // all of them, before anything is written
		input_open(i, word)
		if (i.picture < 0) != (first.picture < 0) || (i.sound < 0) != (first.sound < 0) {
			tool.fail(word.text, ": only one of the files has a picture, or sound")
		}
		if i.picture >= 0 {
			a, b := &first.demuxer.tracks[first.picture], &i.demuxer.tracks[i.picture]
			if a.width != b.width || a.height != b.height {
				tool.fail(word.text, ": its picture has another size than the first")
			}
			a.frame_ns = a.frame_ns if a.frame_ns == b.frame_ns else 0
		}
		if i.sound >= 0 {
			a, b := &first.demuxer.tracks[first.sound], &i.demuxer.tracks[i.sound]
			same := a.codec == b.codec && a.rate == b.rate && a.channels == b.channels && a.depth == b.depth
			if same && a.codec == .Flac {
				flac_header_read(i, &other)
				same = mkv.flac_header_join(&header, &other)
			}
			if !same {
				tool.fail(word.text, ": its sound is of another kind than the first")
			}
		}
	}
	out_open()
	if first.picture >= 0 {
		g_out.picture = out_track(first.demuxer.tracks[first.picture])
	}
	if first.sound >= 0 {
		t := first.demuxer.tracks[first.sound]
		mkv.flac_header_cut(&header)
		g_out.sound = out_track(t, header[:] if t.codec == .Flac else nil)
	}
	out_begin()
	start := u64(0)
	for word in g_words {
		input_open(i, word)
		ending: Ending
		for p in input_next(i) {
			ending_add(&ending, i, p)
			packet_copy(i, p, start + p.pts_us)
		}
		start += ms_of(ending_us(&ending, i)) * 1000
	}
	out_end(start)
}

mute :: proc "contextless" () {
	i := &g_in
	input_open(i, g_words[0])
	picture_need(i)
	i.sound = -1
	out_open()
	tracks_copy(i)
	out_begin()
	ending: Ending
	for p in input_next(i) {
		ending_add(&ending, i, p)
		packet_copy(i, p, p.pts_us)
	}
	out_end(ending_us(&ending, i))
}

audio :: proc "contextless" () {
	i := &g_in
	input_open(i, g_words[0])
	picture_need(i)
	i.sound = -1
	voice_open(g_words[1])
	out_open()
	tracks_copy(i)
	voice_begin()
	out_begin()
	ending: Ending
	for p in input_next(i) {
		ending_add(&ending, i, p)
		voice_put(p.pts_us)
		packet_copy(i, p, p.pts_us)
	}
	end := ending_us(&ending, i)
	voice_put(end, last = true)
	out_end(end)
}

speed :: proc "contextless" () {
	i := &g_in
	factor := decimal(g_words[1].text)
	if factor < 100 || factor > 10_000 {
		tool.fail("the speed goes from 0.1 to 10, and 2 is twice as fast")
	}
	input_open(i, g_words[0])
	has_sound := i.sound >= 0
	if has_sound {
		voice_open(g_words[0])
	}
	i.sound = -1
	out_open()
	if i.picture >= 0 {
		t := i.demuxer.tracks[i.picture]
		t.frame_ns = t.frame_ns * 1000 / factor
		g_out.picture = out_track(t)
	}
	if has_sound {
		voice_begin(factor)
	}
	out_begin()
	ending: Ending
	if i.picture >= 0 {
		for p in input_next(i) {
			ending_add(&ending, i, p)
			at := p.pts_us * 1000 / factor
			if has_sound {
				voice_put(at)
			}
			packet_copy(i, p, at)
		}
	}
	end := ending_us(&ending, i) * 1000 / factor
	if has_sound {
		voice_put(MS_MOST * 1000)
		end = max(end, voice_end_us())
	}
	out_end(end)
}

crop :: proc "contextless" () {
	x, y, width, height := number(1), number(2), number(3), number(4)
	i := &g_in
	input_open(i, g_words[0])
	picture_need(i)
	t := &i.demuxer.tracks[i.picture]
	if width < 1 || height < 1 || width > t.width || height > t.height || x > t.width - width || y > t.height - height {
		tool.fail("that part is not all in the picture, or it is empty")
	}
	// Its pixels keep their shape.
	if t.shown_w > 0 && t.shown_h > 0 && t.shown_w <= 1 << 16 && t.shown_h <= 1 << 16 {
		w, h := t.shown_w * u64(t.height * width), t.shown_h * u64(t.width * height)
		common := u64(math.gcd(int(w), int(h)))
		t.shown_w, t.shown_h = w / common, h / common
	}
	remake(i, width, height, x, y, scaled = false)
}

resize :: proc "contextless" () {
	width, height := number(1), number(2)
	if width < 1 || height < 1 || width > image.SIDE_MOST || height > image.SIDE_MOST || width * height > PIXELS_MOST {
		tool.fail("a picture has at least one pixel, and at most as many as 4096 x 2304")
	}
	i := &g_in
	input_open(i, g_words[0])
	picture_need(i)
	t := &i.demuxer.tracks[i.picture]
	t.shown_w, t.shown_h = u64(width), u64(height)
	remake(i, width, height, 0, 0, scaled = true)
}

// Copies the sound, and makes each picture anew: scaled, or the part of it at x and y.
remake :: proc "contextless" (i: ^Input, width, height, x, y: int, scaled: bool) {
	quality := quality_option()
	t := &i.demuxer.tracks[i.picture]
	pitch := t.width
	pixels_open(t.width, t.height)
	small: []u32
	@(static) scaler: image.Scaler
	if scaled {
		from, to := [2]int{t.width, t.height}, [2]int{width, height}
		small = ([^]u32)(ipc.memory_new(width * height * size_of(u32)))[:width * height]
		image.scale_begin(&scaler, from, to, ipc.memory_new(image.scale_bytes(from, to)), proc "contextless" (_: rawptr, y: int, into: []u32) {
			for pixel, x in g_pixels[y * len(into):][:len(into)] {
				into[x] = pixel | 0xFF000000
			}
		})
	}
	old := [2]int{t.width, t.height}
	t.width, t.height = width, height
	out_open()
	tracks_copy(i)
	out_begin()
	ending: Ending
	for p in input_next(i) {
		ending_add(&ending, i, p)
		if p.track != i.picture {
			packet_copy(i, p, p.pts_us)
			continue
		}
		picture_decode(i, p, old)
		if scaled {
			image.scale_restart(&scaler)
			for row in 0 ..< height {
				image.scale_row(&scaler, row, small[row * width:][:width])
			}
			out_picture(small, width, width, height, quality, p.pts_us)
		} else {
			out_picture(g_pixels[y * pitch + x:], pitch, width, height, quality, p.pts_us)
		}
	}
	out_end(ending_us(&ending, i))
}

// The picture that is nearest to a time.
frame :: proc "contextless" () {
	i := &g_in
	at := time_us(1)
	out, _ := tool.option("o")
	jpeg := fmt.ends_fold(out.text, ".jpg") || fmt.ends_fold(out.text, ".jpeg")
	if !jpeg && !fmt.ends_fold(out.text, ".png") {
		tool.fail(out.text, ": the name has to end in .png, .jpg or .jpeg")
	}
	input_open(i, g_words[0])
	picture_need(i)
	i.sound = -1
	mkv.seek(&i.demuxer, at)
	best: mkv.Packet
	for p in input_next(i) {
		if best.size == 0 || distance(p.pts_us, at) < distance(best.pts_us, at) {
			best = p
		}
		if p.pts_us >= at {
			break
		}
	}
	if best.size == 0 {
		tool.fail(g_words[0].text, ": there is no picture in it")
	}
	t := &i.demuxer.tracks[i.picture]
	count := t.width * t.height
	pixels_open(t.width, t.height)
	picture_decode(i, best, {t.width, t.height})
	picture := image.Picture{width = t.width, height = t.height, rows = t.height, depth = 8, color = 2, pixels = ipc.memory_new(count * 3)}
	for pixel, n in g_pixels[:count] {
		picture.pixels[n * 3], picture.pixels[n * 3 + 1], picture.pixels[n * 3 + 2] = u8(pixel >> 16), u8(pixel >> 8), u8(pixel)
	}
	if error := image.save(out.files, "", &picture, image.shape_whole(&picture), STILL_QUALITY if jpeg else 0); error != .None {
		tool.fail(out.text, ": ", ipc.fs_error_text(error))
	}
}

distance :: proc "contextless" (a, b: u64) -> u64 {
	return a - b if a > b else b - a
}

// -- Words --

number :: proc "contextless" (index: int) -> int {
	value, ok := fmt.parse_u64(g_words[index].text)
	if !ok || value > image.SIDE_MOST {
		tool.fail(g_words[index].text, " is not a number that fits here")
	}
	return int(value)
}

// Written in milliseconds.
time_us :: proc "contextless" (index: int) -> u64 {
	value, ok := fmt.parse_u64(g_words[index].text)
	if !ok || value > MS_MOST {
		tool.fail(g_words[index].text, " is not a time in milliseconds")
	}
	return value * 1000
}

ms_of :: proc "contextless" (us: u64) -> u64 {
	return (us + 500) / 1000
}

// A number with up to three decimals, in thousandths.
decimal :: proc "contextless" (text: string) -> u64 {
	whole, digits := fmt.read_u64(text)
	rest := text[digits:]
	part, places := u64(0), 0
	if len(rest) > 1 && rest[0] == '.' {
		part, places = fmt.read_u64(rest[1:])
		rest = rest[1 + places:]
	}
	if digits == 0 || rest != "" || places > 3 || whole > 1 << 20 {
		tool.fail(text, " is not a number like 1.5")
	}
	for _ in places ..< 3 {
		part *= 10
	}
	return whole * 1000 + part
}

quality_option :: proc "contextless" () -> int {
	word, given := tool.option("quality")
	if !given {
		return QUALITY
	}
	value, ok := fmt.parse_u64(word.text)
	if !ok || value < 1 || value > 100 {
		tool.fail("the quality goes from 1 to 100")
	}
	return int(value)
}