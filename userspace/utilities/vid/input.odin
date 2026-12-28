package vid

import "lib:draw/image"
import "lib:ipc"
import "lib:media/flac"
import "lib:media/mkv"
import "lib:system/utility"

PACKET_BYTES :: 8 << 20 // our choice: the largest packet, of a picture or of sound
PIXELS_MOST  :: 4096 * 2304 // our choice: 36 MiB, as in play

Input :: struct {
	files:          ^ipc.Files,
	name:           string,
	size:           u64,
	demuxer:        mkv.Demuxer,
	picture, sound: int, // tracks, or -1
}

g_packet: []u8 // the last one that was read
g_pixels: []u32 // of the last picture, as 0x00RRGGBB
g_picture_decoder: ^image.Jpeg_Decoder

file_open :: proc "contextless" (i: ^Input, word: utility.Word) {
	i.files, i.name = word.files, word.text
	if error := ipc.fs_call(i.files, .Open); error != .None {
		utility.fail(i.name, ": ", ipc.fs_error_text(error))
	}
	if i.files.channel.is_directory {
		utility.fail(i.name, ": it is a folder")
	}
	i.size = i.files.channel.size
}

input_open :: proc "contextless" (i: ^Input, word: utility.Word) {
	file_open(i, word)
	if error := mkv.open(&i.demuxer, input_read, i, i.size); error != .None {
		utility.fail(i.name, ": ", mkv.error_text(error))
	}
	i.picture, i.sound = mkv.track_first(&i.demuxer, .Video), mkv.track_first(&i.demuxer, .Audio)
	if i.picture < 0 && i.sound < 0 {
		utility.fail(i.name, ": there is no picture and no sound of a kind that it knows")
	}
}

picture_need :: proc "contextless" (i: ^Input) {
	if i.picture < 0 {
		utility.fail(i.name, ": there is no picture in it")
	}
}

input_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int {
	i := (^Input)(user_ptr)
	data, error := ipc.fs_read(i.files, offset, min(len(into), ipc.FILE_BYTES))
	if error != .None {
		utility.fail(i.name, ": ", ipc.fs_error_text(error))
	}
	return copy(into, data)
}

// The next packet of the two tracks. Nothing is made of a damaged file, as nobody would see it in what comes out.
input_next :: proc "contextless" (i: ^Input) -> (p: mkv.Packet, ok: bool) {
	for {
		status: mkv.Status
		p, status = mkv.next_packet(&i.demuxer)
		switch status {
		case .Ok:
			if p.track == i.picture || p.track == i.sound {
				return p, true
			}
		case .Again:
		case .End:     return {}, false
		case .Damaged: utility.fail(i.name, ": a part of the file is damaged")
		}
	}
}

// Reads some of the file. It stays until the next call.
bytes_load :: proc "contextless" (i: ^Input, offset, size: u64) -> []u8 {
	if g_packet == nil {
		g_packet = ipc.memory_new(PACKET_BYTES)[:PACKET_BYTES]
	}
	if size > PACKET_BYTES {
		utility.fail(i.name, ": a picture or a piece of sound is too large")
	}
	for count := 0; count < int(size); {
		got := input_read(i, offset + u64(count), g_packet[count:size])
		if got == 0 {
			utility.fail(i.name, ": the file ends too early")
		}
		count += got
	}
	return g_packet[:size]
}

pixels_open :: proc "contextless" (width, height: int) {
	if width * height > PIXELS_MOST {
		utility.fail("the picture is too large")
	}
	g_pixels = ([^]u32)(ipc.memory_new(width * height * size_of(u32)))[:width * height]
	g_picture_decoder = (^image.Jpeg_Decoder)(ipc.memory_new(size_of(image.Jpeg_Decoder)))
}

picture_decode :: proc "contextless" (i: ^Input, p: mkv.Packet, size: [2]int) {
	width, height, error := image.jpeg_decode_bgra(g_picture_decoder, bytes_load(i, p.file_offset, p.size), g_pixels, size.x)
	if error != .None {
		utility.fail(i.name, ": a picture is damaged, or of a kind that it does not know")
	}
	if width != size.x || height != size.y {
		utility.fail(i.name, ": its pictures do not all have the size that it says")
	}
}

// A row of the last picture, for image.Scaler.
pixels_row :: proc "contextless" (_: rawptr, y: int, into: []u32) {
	for pixel, x in g_pixels[y * len(into):][:len(into)] {
		into[x] = pixel | 0xFF000000
	}
}

// -- Where a file ends --

// Only the packets say when the last of them begins, and only their contents for how long it lasts.
Ending :: struct {
	picture_us, gap_us: u64, // the last picture, and how long the one before stayed
	pictures:           int,
	sound:              mkv.Packet,
}

ending_add :: proc "contextless" (e: ^Ending, i: ^Input, p: mkv.Packet) {
	if p.track == i.sound {
		e.sound = p
		return
	}
	if e.pictures > 0 && p.pts_us > e.picture_us {
		e.gap_us = p.pts_us - e.picture_us
	}
	e.picture_us = max(e.picture_us, p.pts_us)
	e.pictures += 1
}

ending_us :: proc "contextless" (e: ^Ending, i: ^Input) -> (end: u64) {
	if e.pictures > 0 {
		stays, known := i.demuxer.tracks[i.picture].frame_ns / 1000, min(i.demuxer.duration_ns / 1000, MS_MOST * 1000)
		switch {
		case stays > 0:
		case known > e.picture_us: stays = known - e.picture_us
		case:                      stays = e.gap_us if e.gap_us > 0 else 1_000_000 / 24
		}
		end = e.picture_us + stays
	}
	if e.sound.size > 0 {
		t := &i.demuxer.tracks[i.sound]
		samples := int(e.sound.size) * 8 / max(t.channels * t.depth, 1)
		if t.codec == .Flac {
			samples = 0
			if flac.open_header(&g_flac, bytes_load(i, t.private_at, t.private_size), samples_get()) == .None {
				samples, _ = flac.decode_packet(&g_flac, bytes_load(i, e.sound.file_offset, e.sound.size))
			}
		}
		end = max(end, e.sound.pts_us + u64(samples) * 1_000_000 / u64(t.rate))
	}
	return max(end, min(i.demuxer.duration_ns / 1000, MS_MOST * 1000)) // a still end can be longer
}