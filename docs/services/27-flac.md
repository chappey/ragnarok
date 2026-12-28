## 27 FLAC & Resampling: `userspace/lib/media/flac`

- **27.1 Coverage:** Full file-level RFC 9639 support: 4–32 bit samples, 1–8 channels, arbitrary sample rates, fixed/variable block sizes, all subframe/residual types, and frame header/footer CRCs. Reads `STREAMINFO`, `SEEKTABLE`, and first Vorbis `TITLE`/`ARTIST`/`ALBUM` tags. Integer arithmetic throughout.
- **27.2 Defensive decoding:** Caller owns all memory and provides a `Read` callback, which is given their `user_ptr`, and room for the largest blocks there can be. Validates sample bit widths, block counts, and zero-run bounds (RFC 9639, 11).
- **27.3 Resynchronization:** Corrupt frames are skipped whole; `next` bounds resync scans and frame reads at 16 MiB so a hostile file cannot hang playback.
- **27.4 Seeking:** Validates seektable points by verifying the frame sample number at that offset, falling back to binary search over frame headers. `seek` decodes only up to where that search says the sample has to be, and returns `Damaged` if it is not there, so false numbers cannot make it walk a whole file (RFC 9639, 9.1.5, 11).
- **27.5 Resampler:** Windowed-sinc (Blackman-Harris, up to 512 taps) to 48 kHz; 48 kHz input passes through bit-exact. Stopband rejection ~110 dB up to 0.8 Nyquist. A rate that shares little with 48000 (such as 44056) uses the nearest of at most 1024 rows of weights, so there the error is only 62-67 dB below the signal in the upper half of the band; above 384 kHz the sine is cut short.
- **27.6 Downmix:** Mixes up to 8 channels to 24-bit stereo (surround channels at 0.71, LFE omitted, scaled to prevent clipping).
- **27.7 Left out:** Ogg-FLAC, whole-file MD5 check, embedded artwork, cue sheets, mid-stream rate/channel changes (RFC 9639, 9), and seeking in variable-block files from before July 2007, which do not say that they are such (RFC 9639, B.1): they play, but most seeks in them return `Damaged`, and `play` then goes on from the start of the track.
- **27.8 Packets:** For a FLAC track in another kind of file (RFC 9639, 10.2), `open_header` reads the metadata from memory, and `decode_packet` decodes one frame, again from memory. A packet is checked like a frame of a file. If it is damaged, only that packet is lost. The file around it does the seeking.
- **27.9 Writing:** `frame_write` makes a frame of up to 4096 samples of 16-bit stereo, and `head_write` what a file begins with. It takes the best of the five fixed predictors, up to 32 parts with their own Rice parameter, and the best of the four ways to store two sides (RFC 9639, 4.2 and 9.2). There are no linear predictors and no MD5 sum. A song of `tracker` was 4.4 % larger than what `ffmpeg` made of it, which gave back the same samples.

```
Read  :: #type proc(user_ptr: rawptr, offset: u64, into: []u8) -> int
Error :: enum u8 {None, Not_Flac, Cut_Off, Damaged}
open  :: proc(d: ^Decoder, read: Read, user_ptr: rawptr, size: u64, samples: ^[SAMPLES_MOST]i64) -> Error
error_text :: proc(error: Error) -> string
next :: proc(d: ^Decoder) -> (count: int, status: Status)
seek :: proc(d: ^Decoder, sample: u64) -> (at, count: int, status: Status)
open_header   :: proc(d: ^Decoder, header: []u8, samples: ^[SAMPLES_MOST]i64) -> Error
decode_packet :: proc(d: ^Decoder, packet: []u8) -> (count: int, ok: bool)
channel_samples :: proc(d: ^Decoder, channel: int) -> []i64
stereo          :: proc(samples: []i64, stride, at, channels, depth: int, to: [][2]i32)
resample_begin  :: proc(r: ^Resampler, rate: int)
resample        :: proc(r: ^Resampler, from, to: [][2]i32) -> (used, made: int)
resample_rest   :: proc(r: ^Resampler) -> int
```
