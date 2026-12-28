#+vet !unused-procedures
package wave

import "base:intrinsics"
import "lib:ipc"
import "lib:media/flac"

/*
WAV files with PCM of up to 32 bits: a RIFF of chunks, each with a name, a size and its bytes. Nothing in it
is trusted. "Multiple Channel Audio Data and WAVE Files", Microsoft, for WAVEFORMATEXTENSIBLE; the rest is in
"Multimedia Programming Interface and Data Specifications 1.0"
*/

@(private)
CHUNKS_MOST :: 1024 // our choice: looked at before the sound

BLOCK :: 8192 // our choice: samples of each channel at once
#assert(BLOCK * flac.CHANNELS_MOST <= flac.SAMPLES_MOST)

Wave :: struct {
	rate, channels: int,
	depth:          int, // the bits that each sample takes
	place, total:   u64, // where the sound begins in the file, and samples of each channel
	read:           Read,
	user_ptr:       rawptr,
	samples:        []i64, // by the caller: BLOCK for each channel, one after another
	at:             u64, // the sample that `next` begins with
}

// Copies the file from `offset` on, and returns how much of it there was.
Read :: #type proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int

open :: proc "contextless" (w: ^Wave, read: Read, user_ptr: rawptr, size: u64, samples: ^[flac.SAMPLES_MOST]i64) -> (wrong: string) {
	w^ = {read = read, user_ptr = user_ptr, samples = samples[:]}
	head: [40]u8
	if read(user_ptr, 0, head[:12]) < 12 || string(head[8:12]) != "WAVE" {
		return "This is not a WAV file"
	}
	at := u64(12)
	for _ in 0 ..< CHUNKS_MOST {
		if read(user_ptr, at, head[:8]) < 8 {
			break
		}
		name, bytes := (^[4]u8)(&head[0])^, u64(intrinsics.unaligned_load((^u32le)(&head[4])))
		at += 8
		switch string(name[:]) {
		case "fmt ":
			if there := read(user_ptr, at, head[:min(bytes, len(head))]); !format_read(w, head[:there]) {
				return "Only PCM of 8 to 32 bits, with up to eight channels"
			}
		case "data":
			if w.channels == 0 {
				return "The start of the file is damaged"
			}
			w.place = at
			w.total = min(bytes, size - min(at, size)) / u64(w.channels * w.depth / 8)
			return "" if w.total > 0 else "There is no sound in the file"
		}
		at += bytes + bytes & 1
	}
	return "There is no sound in the file"
}

// The chunk "fmt ": WAVEFORMATEX, or with 40 bytes WAVEFORMATEXTENSIBLE, whose SubFormat begins with the tag.
@(private)
format_read :: proc "contextless" (w: ^Wave, f: []u8) -> bool {
	PCM, EXTENSIBLE :: 1, 0xFFFE
	word :: proc "contextless" (f: []u8, at: int) -> int {
		return int(f[at]) | int(f[at + 1]) << 8
	}
	if len(f) < 16 {
		return false
	}
	tag := word(f, 0)
	if tag == EXTENSIBLE && len(f) == 40 {
		tag = word(f, 24)
	}
	channels, frame, bits := word(f, 2), word(f, 12), word(f, 14)
	rate := int(intrinsics.unaligned_load((^u32le)(&f[4])))
	if tag != PCM || channels < 1 || channels > flac.CHANNELS_MOST || rate < 1 || rate >= 1 << 20 {
		return false
	}
	// What a sample takes are whole bytes, of which it has the upper bits if it needs fewer.
	bytes := frame / channels
	if bytes < 1 || bytes > 4 || frame % channels != 0 || bits < 1 || bits > bytes * 8 {
		return false
	}
	w.rate, w.channels, w.depth = rate, channels, bytes * 8
	return true
}

// Unpacks the next samples, and returns how many; 0 at the end.
next :: proc "contextless" (w: ^Wave) -> int {
	@(static) data: [ipc.FILE_BYTES]u8
	bytes := w.depth / 8
	frame := bytes * w.channels
	count := int(min(u64(min(BLOCK, len(data) / frame)), w.total - w.at))
	if count == 0 {
		return 0
	}
	count = w.read(w.user_ptr, w.place + w.at * u64(frame), data[:count * frame]) / frame
	unpack(data[:], w.channels, w.depth, count, w.samples)
	w.at += u64(count)
	return count
}

// Takes PCM apart: of each channel `count` samples, the low byte first, at most BLOCK of them.
unpack :: proc "contextless" (data: []u8, channels, depth, count: int, samples: []i64) {
	bytes := depth / 8
	frame := bytes * channels
	for channel in 0 ..< channels {
		to := samples[channel * BLOCK:][:count]
		for &sample, i in to {
			value := u32(0) // with the sample at its top
			for byte in data[i * frame + channel * bytes:][:bytes] {
				value = value >> 8 | u32(byte) << 24
			}
			if bytes == 1 { // those begin at 0 and not in the middle
				value ~= 1 << 31
			}
			sample = i64(i32(value) >> uint(32 - depth))
		}
	}
}
