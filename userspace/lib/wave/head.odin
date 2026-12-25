#+vet !unused-procedures
package wave

import "base:intrinsics"

HEAD_BYTES :: 44

// What stands in front of 16-bit samples in a file: the RIFF with "fmt " and the start of "data". `frames` samples of each
// channel follow it. More than 4 GiB cannot be said.
head_make :: proc "contextless" (into: ^[HEAD_BYTES]u8, rate, channels, frames: int) {
	bytes := frames * channels * 2
	copy(into[0:], "RIFF")
	copy(into[8:], "WAVEfmt ")
	copy(into[36:], "data")
	four :: proc "contextless" (into: ^[HEAD_BYTES]u8, at, value: int) {
		intrinsics.unaligned_store((^u32le)(&into[at]), u32le(value))
	}
	four(into, 4, bytes + HEAD_BYTES - 8)
	four(into, 16, 16) // of "fmt "
	four(into, 20, 1 | channels << 16) // PCM
	four(into, 24, rate)
	four(into, 28, rate * channels * 2)
	four(into, 32, channels * 2 | 16 << 16)
	four(into, 40, bytes)
}