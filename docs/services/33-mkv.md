## 33 Matroska: `userspace/lib/media/mkv`

- **33.1 Coverage:** Files of the `DocType` `matroska` or `webm` (RFC 8794, RFC 9559): `Info`, `Tracks`, `Cues`, `SeekHead`, and clusters of `SimpleBlock` and `BlockGroup` with all three kinds of lacing and with unknown sizes. Knows the codecs `V_MJPEG`, `A_FLAC`, and `A_PCM/INT/LIT`; tracks of any other are listed as `Unknown`, and their packets are passed over.
- **33.2 Packets:** `next_packet` says where a packet is, how long it is, and when it is due, without reading it. Passing over a picture therefore costs one read of 4 KiB, however large it is.
- **33.3 Defensive reading:** Caller owns all memory and provides the same `Read` callback as for `lib:media/flac` (27.2). Checks the width of each number, that each element ends inside of the one around it, and how many elements one call looks at: `next_packet` returns `Again` rather than keep the caller waiting. Calls nest only as deep as the format does.
- **33.4 Damage:** `Damaged` is told once, and the next call goes on behind the block, or behind the cluster if nobody can tell where the block ends. A file that was cut off plays up to there.
- **33.5 Seeking:** `seek` goes to the cluster that the time is in, by the cues of the video track, or without cues from one cluster to the next. Packets then come from its start, so the caller passes over those before the time. At most 2048 cues are kept, evenly spread.
- **33.6 Left out:** Packed or encrypted tracks (`ContentEncodings`), linked segments, chapters, tags, attachments, subtitles, `CodecDelay`, `TrackTimestampScale`, cropping, and seeking by time in a file with neither cues nor sizes of clusters: that begins anew, and has no duration.
- **33.7 Muxer:** Tracks of the same three codecs, whole packets as they are, times in milliseconds, and any time between two pictures. So copying a part of a file loses nothing but fractions of a millisecond, and those do not add up. A cluster ends at the first keyframe after a second, or if the caller's buffer is full, and has a cue for its first keyframe.
- **33.8 Measured:** A new file is written from front to back (3.3), but its length, its duration and the place of the cues stand in front. For whoever knows all packets beforehand, all calls are made twice: a pass without a `write` measures, with the sizes of the packets only, and the next one writes the same with all of that known. This suits copies, and recordings that are still in memory, and costs one more walk over the list of packets. A second pass that differs ends with `Not_As_Measured`.
- **33.9 Patched:** A recording that goes straight to a disk has one pass and a `patch`. The front keeps room, and `mux_end` writes the cues behind the last cluster and then the front once more, now with the length, the duration and the place of the cues. The file is byte for byte the one that two passes make. All calls of `write` come before the only one of `patch`, so a caller that collects chunks sends off the last one first.
- **33.10 As it comes:** Without the first pass and without a `patch` the segment has an unknown size (RFC 8794, 6.2), no duration and no cues, but every cluster still says its size. A patched file that never came to `mux_end` is the same. `open` then goes from cluster to cluster to find both, one or two reads of 4 KiB for each second, and gives up after some hours of video. Other players may not show how long it is; copying it in two passes afterwards makes a file like any other.
- **33.11 Not written:** Lacing, checksums, chapters and tags, `BlockDuration`, and times finer than a millisecond.
- **33.12 Cutting:** `cut_begin` and `cut_next` copy a part of a file as it is, one packet a call, so a program with a window can look at its keys in between. The picture that is there at the start stays, however long ago it came. Sound begins with the first whole packet, so up to one packet in front of it is silent.

```
Read  :: #type proc(user_ptr: rawptr, offset: u64, into: []u8) -> int
Error :: enum u8 {None, Not_Matroska, Too_New, Cut_Off, Damaged, No_Tracks}
Packet :: struct {track: int, kind: Kind, pts_us, file_offset, size: u64, keyframe: bool}
open        :: proc(d: ^Demuxer, read: Read, user_ptr: rawptr, size: u64) -> Error
error_text  :: proc(error: Error) -> string
track_first :: proc(d: ^Demuxer, kind: Kind) -> int
next_packet :: proc(d: ^Demuxer) -> (pkt: Packet, status: Status)
seek        :: proc(d: ^Demuxer, target_us: u64) -> bool

Write :: #type proc(user_ptr: rawptr, bytes: []u8) -> bool
Patch :: #type proc(user_ptr: rawptr, offset: u64, bytes: []u8) -> bool
Mux_Error :: enum u8 {None, Write_Failed, Too_Little_Memory, Bad_Track, Bad_Packet, Bad_Time, No_Packets, Not_As_Measured}
mux_open      :: proc(m: ^Muxer, buffer: []u8)
mux_track_add :: proc(m: ^Muxer, t: Track, private: []u8) -> (index: int, error: Mux_Error)
mux_begin     :: proc(m: ^Muxer, write: Write, user_ptr: rawptr, patch: Patch)
mux_measure   :: proc(m: ^Muxer, track: int, time_ms: u64, size: int, keyframe: bool) -> Mux_Error
mux_packet    :: proc(m: ^Muxer, track: int, time_ms: u64, bytes: []u8, keyframe: bool) -> Mux_Error
mux_end       :: proc(m: ^Muxer, end_ms: u64) -> Mux_Error
```
