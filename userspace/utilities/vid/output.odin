package vid

import "lib:draw/image"
import "lib:dsa"
import "lib:ipc"
import "lib:media/mkv"
import "lib:strings"
import "lib:system/utility"

MUX_BYTES :: 2 << 20 // our choice

g_out: struct {
	muxer:          mkv.Muxer,
	name:           string,
	picture, sound: int, // what the muxer calls them
	encoder:        ^image.Jpeg_Encoder,
	encoded:        []u8,
}

out_name :: proc "contextless" () -> utility.Word {
	out, _ := utility.option("o")
	if !strings.ends_fold(out.text, ".mkv") {
		utility.fail(out.text, ": the name has to end in .mkv")
	}
	return out
}

out_open :: proc "contextless" () {
	g_out.name = out_name().text
	mkv.mux_open(&g_out.muxer, ipc.memory_new(MUX_BYTES)[:MUX_BYTES])
}

out_track :: proc "contextless" (t: mkv.Track, private: []u8 = nil) -> int {
	index, error := mkv.mux_track_add(&g_out.muxer, t, private)
	out_check(error)
	return index
}

out_begin :: proc "contextless" () {
	out, _ := utility.option("o")
	utility.save_begin(out.files, "", out.text)
	mkv.mux_begin(&g_out.muxer, out_write, patch = out_patch)
}

// Both end the program if they fail.
out_write :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
	utility.save_put(bytes)
	return true
}

out_patch :: proc "contextless" (_: rawptr, offset: u64, bytes: []u8) -> bool {
	utility.save_patch(offset, bytes)
	return true
}

out_packet :: proc "contextless" (track: int, us: u64, bytes: []u8) {
	out_check(mkv.mux_packet(&g_out.muxer, track, ms_of(us), bytes))
}

out_end :: proc "contextless" (us: u64) {
	out_check(mkv.mux_end(&g_out.muxer, ms_of(us)))
	utility.save_keep()
}

out_check :: proc "contextless" (error: mkv.Mux_Error) {
	if error != .None {
		utility.fail(g_out.name, ": ", mkv.mux_error_text(error))
	}
}

out_picture :: proc "contextless" (pixels: []u32, pitch, width, height, quality: int, us: u64) {
	o := &g_out
	if o.encoder == nil {
		o.encoder = (^image.Jpeg_Encoder)(ipc.memory_new(size_of(image.Jpeg_Encoder)))
		o.encoded = ipc.memory_new(PACKET_BYTES)[:PACKET_BYTES]
	}
	size, ok := image.jpeg_encode_bgra(o.encoder, pixels, pitch, width, height, quality, o.encoded)
	if !ok {
		utility.fail(o.name, ": a picture became too large")
	}
	out_packet(o.picture, us, o.encoded[:size])
}

// -- What stays as it is --

tracks_copy :: proc "contextless" (i: ^Input) {
	if i.picture >= 0 {
		g_out.picture = out_track(i.demuxer.tracks[i.picture])
	}
	if i.sound >= 0 {
		@(static) header: mkv.Flac_Header
		t := i.demuxer.tracks[i.sound]
		if t.codec == .Flac {
			flac_header_read(i, &header)
		}
		g_out.sound = out_track(t, header[:] if t.codec == .Flac else nil)
	}
}

packet_copy :: proc "contextless" (i: ^Input, p: mkv.Packet, us: u64) {
	out_packet(g_out.picture if p.track == i.picture else g_out.sound, us, bytes_load(i, p.file_offset, p.size))
}

flac_header_read :: proc "contextless" (i: ^Input, header: ^mkv.Flac_Header) {
	t := &i.demuxer.tracks[i.sound]
	if t.private_size >= size_of(mkv.Flac_Header) {
		copy(header[:], bytes_load(i, t.private_at, size_of(mkv.Flac_Header)))
	}
	if !mkv.flac_header_check(header) {
		utility.fail(i.name, ": the sound is damaged")
	}
}
// -- Pictures of a folder --

FRAMES_MOST :: 1 << 14 // our choice
NAMES_BYTES :: 1 << 20 // our choice

frames :: proc "contextless" () {
	folder := g_words[0]
	word, _ := utility.option("fps")
	fps := decimal(word.text)
	if fps < 100 || fps > 240_000 {
		utility.fail("there are 0.1 to 240 pictures a second")
	}
	quality := quality_option()
	names := names_read(folder)
	sound, has_sound := utility.option("audio")
	if has_sound {
		voice_open(sound)
	}
	size: [2]int
	pixels: []u32
	for name, n in names {
		picture, error := image.load(folder.files, 0xFFFFFF, path = name)
		if error != nil {
			utility.fail(name, ": ", image.load_error_text(error))
		}
		if n == 0 {
			size = {picture.width, picture.height}
			if size.x * size.y > PIXELS_MOST {
				utility.fail(name, ": the picture is too large")
			}
			pixels = ([^]u32)(ipc.memory_new(size.x * size.y * size_of(u32)))[:size.x * size.y]
			out_open()
			g_out.picture = out_track({codec = .Mjpeg, width = size.x, height = size.y, frame_ns = 1_000_000_000_000 / fps})
			if has_sound {
				voice_begin()
			}
			out_begin()
		}
		if picture.width != size.x || picture.height != size.y {
			utility.fail(name, ": its size is not that of the first picture")
		}
		us := u64(n) * 1_000_000_000 / fps
		if has_sound {
			voice_put(us)
		}
		if picture.is_jpeg { // as it is
			i := &g_in
			i.files, i.name = folder.files, name
			if open := ipc.fs_call(i.files, .Open, name); open != .None {
				utility.fail(name, ": ", ipc.fs_error_text(open))
			}
			out_packet(g_out.picture, us, bytes_load(i, 0, i.files.channel.size))
		} else {
			for &pixel, at in pixels {
				pixel = u32(picture.pixels[at * 3]) << 16 | u32(picture.pixels[at * 3 + 1]) << 8 | u32(picture.pixels[at * 3 + 2])
			}
			out_picture(pixels, size.x, size.x, size.y, quality, us)
		}
		image.drop(&picture)
	}
	end := u64(len(names)) * 1_000_000_000 / fps
	if has_sound {
		voice_put(end, last = true)
	}
	out_end(end)
}

// All PNG and JPEG files in it, in the order of their names.
names_read :: proc "contextless" (folder: utility.Word) -> []string {
	names := ([^]string)(ipc.memory_new(FRAMES_MOST * size_of(string)))[:FRAMES_MOST]
	text := ipc.memory_new(NAMES_BYTES)[:NAMES_BYTES]
	count, used := 0, 0
	f := folder.files
	if error := ipc.fs_call(f, .Open); error != .None {
		utility.fail(folder.text, ": ", ipc.fs_error_text(error))
	}
	if !f.channel.is_directory {
		utility.fail(folder.text, ": it is not a folder")
	}
	for {
		error := ipc.fs_call(f, .Next)
		if error == .Not_Found {
			break
		}
		if error != .None {
			utility.fail(folder.text, ": ", ipc.fs_error_text(error))
		}
		name := string(f.channel.name[:min(f.channel.name_count, ipc.NAME_BYTES_MOST)])
		if f.channel.is_directory || (!strings.ends_fold(name, ".png") && !strings.ends_fold(name, ".jpg") && !strings.ends_fold(name, ".jpeg")) {
			continue
		}
		if count == FRAMES_MOST || used + len(name) > NAMES_BYTES {
			utility.fail(folder.text, ": there are too many pictures")
		}
		names[count] = string(text[used:][:copy(text[used:], name)])
		used += len(name)
		count += 1
	}
	if count == 0 {
		utility.fail(folder.text, ": there are no PNG or JPEG files in it")
	}
	dsa.sort(names[:count], proc "contextless" (a, b: ^string) -> bool {
		return strings.before_natural(a^, b^)
	})
	return names[:count]
}