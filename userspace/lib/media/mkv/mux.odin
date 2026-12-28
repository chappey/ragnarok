#+vet !unused-procedures
package mkv

import "base:intrinsics"

/*
Writes Matroska files from front to back. But how long all is, and where the cues are, stands in front. So there are
three ways:

  measured  All calls are made twice. In the first pass mux_begin has no `write`, and mux_measure takes the place of
            mux_packet, so nobody has to read the packets yet. The second writes a file with all sizes, the duration
            and cues. For whoever knows the packets beforehand: a copy of a file, or a recording that is in memory.
  patched   Only the second pass, with a `patch` that can write over what is already in the file. The front keeps room,
            and mux_end fills it in, so the file has all that a measured one has. For a recording to a disk.
  as it comes  Only the second pass, without a `patch`. The segment has an unknown size (RFC 8794, 6.2), and there is
            no duration and no cue. For whoever cannot go back. `open` finds both out by going from cluster to
            cluster. A patched file that never came to mux_end is like this too.

Clusters always say how long they are, as one is kept in memory of the caller until it is whole. RFC 9559
*/

MUX_BYTES_LEAST :: 256 << 10 // our choice: for all tracks, all cues, or a cluster
@(private)
CLUSTER_MS :: 1000 // our choice: from then on the next keyframe starts another one, so a search ends close by
@(private)
CLUSTER_MS_MOST :: 5000 // RFC 9559, 25.1
@(private)
CLUSTER_BYTES_MOST :: 5_000_000 // RFC 9559, 25.1
@(private)
CLUSTER_HEAD :: 4 + 4 + 2 + 8 // its name and size, and its time
@(private)
MUX_PACKET_MOST :: 1 << 27 // our choice: a cluster has 4 bytes for its size

// Takes the next bytes of the file, valid until it returns. False ends the writing.
Write :: #type proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool

// Writes over bytes that `write` took before, `offset` from the start of the file. It is only called in mux_end, and no
// `write` comes after it: whoever collects bytes into chunks sends the last one off first. The bytes are few, and all in
// the first 4 KiB. False ends the writing.
Patch :: #type proc "contextless" (user_ptr: rawptr, offset: u64, bytes: []u8) -> bool

Mux_Error :: enum u8 {
	None,
	Write_Failed,
	Too_Little_Memory,
	Bad_Track, // of a kind that `open` does not know either, or one too many
	Bad_Packet, // for no track, empty or too large
	Bad_Time,
	No_Packets,
	Not_As_Measured, // the second pass had other packets than the first
}

mux_error_text :: proc "contextless" (error: Mux_Error) -> string {
	@(static, rodata) texts := [Mux_Error]string {
		.None              = "",
		.Write_Failed      = "The file could not be written",
		.Too_Little_Memory = "There is too little memory for the file",
		.Bad_Track         = "The file cannot hold this kind of picture or sound",
		.Bad_Packet        = "A picture or a piece of sound is empty or too large",
		.Bad_Time          = "The file would be too long",
		.No_Packets        = "There is nothing to write",
		.Not_As_Measured   = "The source changed while it was read",
	}
	return texts[error]
}

@(private)
Mux_Track :: struct {
	using track:   Track,
	private_bytes: []u8,
}

@(private)
Mux_Cue :: struct {
	time_ms:        u64,
	cluster, block: u64, // from the start of the segment, and of what is in the cluster
}

// How far a pass came. What the first one ended with is what the second needs in front.
@(private)
Extent :: struct {
	cues_at, end: u64, // from the start of the segment
	end_ms:       u64,
	cue_count:    int,
}

// Some 50 KiB: a global, or memory of its own.
Muxer :: struct {
	error:         Mux_Error, // the first. All calls after it do nothing
	// The rest is ours.
	write:         Write, // nil: this pass only measures
	patch:         Patch, // nil: nobody can go back, or nobody has to
	user_ptr:      rawptr,
	buffer:        []u8,
	fill:          int, // of it
	at:            u64, // in the file, of what is in the buffer
	segment:       u64, // where what is in it starts
	tracks:        [TRACKS_MOST]Mux_Track,
	track_count:   int,
	lead:          int, // the track that cues are for: that of the picture if there is one
	is_measured:   bool,
	measured, now: Extent,
	in_cluster:    bool,
	is_cued:       bool, // the cluster
	cluster_ms:    u64,
	cues:          Spread,
	cue:           [CUES_MOST]Mux_Cue,
}

// `buffer` has at least MUX_BYTES_LEAST; with 1 or 2 MiB, one second of video is one cluster. `m` needs no zeroes.
mux_open :: proc "contextless" (m: ^Muxer, buffer: []u8) {
	m.error = .None if len(buffer) >= MUX_BYTES_LEAST else .Too_Little_Memory
	m.buffer = buffer
	m.track_count, m.lead, m.is_measured = 0, 0, false
}

/*
Adds a track before the first pass. `t` is one that `open` found in another file, or has its codec and what belongs to
that; the number is ours. `private` is what the file has at `private_at`, all that is in front of the frames for FLAC,
and has to stay until the last pass has begun. Returns what mux_packet calls the track.
*/
mux_track_add :: proc "contextless" (m: ^Muxer, t: Track, private: []u8 = nil) -> (index: int, error: Mux_Error) {
	if m.error != .None {
		return -1, m.error
	}
	fits := m.track_count < TRACKS_MOST
	switch t.codec {
	case .Mjpeg:   fits &&= t.width > 0 && t.height > 0
	case .Flac:    fits &&= t.rate > 0 && t.channels > 0 && len(private) > 0
	case .Pcm:     fits &&= t.rate > 0 && t.channels > 0 && t.depth > 0 && t.depth % 8 == 0
	case .Unknown: fits = false
	}
	if !fits {
		m.error = .Bad_Track
		return -1, m.error
	}
	room := len(m.buffer) - 4096 // for all else that is said of them
	for other in m.tracks[:m.track_count] {
		room -= len(other.private_bytes)
	}
	if len(private) > room {
		m.error = .Too_Little_Memory
		return -1, m.error
	}
	index = m.track_count
	m.tracks[index] = {track = t, private_bytes = private}
	m.tracks[index].kind = .Video if t.codec == .Mjpeg else .Audio
	m.track_count += 1
	if m.tracks[index].kind == .Video && m.tracks[m.lead].kind != .Video {
		m.lead = index
	}
	return
}

// Begins a pass: one that measures without a `write`, or else one that writes. `patch` gets the same `user_ptr`, and is
// not needed after a pass that measured.
mux_begin :: proc "contextless" (m: ^Muxer, write: Write = nil, user_ptr: rawptr = nil, patch: Patch = nil) {
	m.write, m.user_ptr = write, user_ptr
	if m.error != .None {
		return
	}
	if m.track_count == 0 {
		m.error = .Bad_Track
		return
	}
	if write == nil {
		m.is_measured = false
	}
	m.patch = patch if write != nil && !m.is_measured else nil
	m.at, m.fill, m.in_cluster = 0, 0, false
	m.now, m.cues = {}, {}
	front_put(m)
	tracks_put(m)
	buffer_flush(m)
}

/*
Adds a packet that is due then. Packets of all tracks come in the order of their times, more or less: sound is best in
front of the picture at which it begins. `track` is what mux_track_add returned.
*/
mux_packet :: proc "contextless" (m: ^Muxer, track: int, time_ms: u64, bytes: []u8, keyframe := true) -> Mux_Error {
	packet_put(m, track, time_ms, len(bytes), bytes, keyframe)
	return m.error
}

// The same in a pass that measures, which only needs to know the size.
mux_measure :: proc "contextless" (m: ^Muxer, track: int, time_ms: u64, size: int, keyframe := true) -> Mux_Error {
	if m.write != nil && m.error == .None {
		m.error = .Not_As_Measured
	}
	packet_put(m, track, time_ms, size, nil, keyframe)
	return m.error
}

// Ends a pass. `end_ms` is when the last packet is over, which only its codec knows; it is the duration of a file that
// was measured or is patched. After the pass that writes, the file is whole if there is no error.
mux_end :: proc "contextless" (m: ^Muxer, end_ms: u64) -> Mux_Error {
	if m.error != .None {
		return m.error
	}
	if m.now.end_ms == 0 {
		m.error = .No_Packets
		return m.error
	}
	cluster_flush(m)
	m.now.end_ms = max(m.now.end_ms, min(end_ms, TIME_MOST / 1_000_000))
	m.now.cues_at, m.now.cue_count = m.at - m.segment, m.cues.count
	if m.write == nil || m.is_measured || m.patch != nil {
		cues_put(m)
	}
	m.now.end = m.at - m.segment
	if m.write == nil {
		m.measured, m.is_measured = m.now, m.error == .None
	} else if m.is_measured && m.error == .None && m.now != m.measured {
		m.error = .Not_As_Measured
	} else if m.patch != nil && m.error == .None {
		// The same front again, now with all that was not known.
		m.measured, m.is_measured = m.now, true
		front_put(m)
		if !m.patch(m.user_ptr, 0, m.buffer[:m.fill]) {
			m.error = .Write_Failed
		}
		m.fill, m.is_measured = 0, false
	}
	return m.error
}

@(private)
buffer_flush :: proc "contextless" (m: ^Muxer) {
	bytes_send(m, m.buffer[:m.fill], m.fill)
	m.fill = 0
}

@(private)
bytes_send :: proc "contextless" (m: ^Muxer, bytes: []u8, size: int) {
	if m.write != nil && m.error == .None && !m.write(m.user_ptr, bytes) {
		m.error = .Write_Failed
	}
	m.at += u64(size)
}

// The names of elements that only writing needs. RFC 8794, 11.2, 11.3.2, and RFC 9559, 5.1
@(private)
EBML_VERSION         :: 0x4286
@(private)
DOC_TYPE_VERSION     :: 0x4287
@(private)
DOC_TYPE_READ        :: 0x4285
@(private)
VOID                 :: 0xEC
@(private)
MUXING_APP           :: 0x4D80
@(private)
WRITING_APP          :: 0x5741
@(private)
TRACK_UID            :: 0x73C5
@(private)
FLAG_LACING          :: 0x9C
@(private)
LANGUAGE             :: 0x22B59C
@(private)
CUE_RELATIVE         :: 0xF0

// All in front of the tracks. It takes the same room before and after it was measured.
@(private)
front_put :: proc "contextless" (m: ^Muxer) {
	head := master_begin(m, EBML)
	uint_put(m, EBML_VERSION, 1)
	uint_put(m, READ_VERSION, 1)
	uint_put(m, ID_LENGTH, 4)
	uint_put(m, SIZE_LENGTH, 8)
	bytes_put(m, DOC_TYPE, "matroska")
	uint_put(m, DOC_TYPE_VERSION, 4) // for CueRelativePosition. RFC 9559, 7
	uint_put(m, DOC_TYPE_READ, 2)
	master_end(m, head)

	has_room := m.write == nil || m.is_measured || m.patch != nil
	id_put(m, SEGMENT)
	number_put(m, m.measured.end if m.is_measured else 1 << 56 - 1, 8) // with all bits set it is unknown
	m.segment = u64(m.fill)

	places: [2]int // in the buffer, of the positions in SeekHead
	if has_room {
		seek_head := master_begin(m, SEEK_HEAD)
		for id, i in ([3]u32{INFO, TRACKS, CUES}) {
			if id == CUES && (!m.is_measured || m.measured.cue_count == 0) {
				void_put(m, (2 + 1) + (2 + 1 + 4) + (2 + 1 + 8))
				break
			}
			seek := master_begin(m, SEEK, 1)
			id_put(m, SEEK_ID)
			number_put(m, 4, 1)
			id_put(m, id)
			if i < len(places) {
				places[i] = m.fill
			}
			uint_put(m, SEEK_POSITION, m.measured.cues_at, 8)
			master_end(m, seek, 1)
		}
		master_end(m, seek_head)
		place_put(m, places[0])
	}
	info := master_begin(m, INFO)
	uint_put(m, TIMESTAMP_SCALE, 1_000_000)
	if m.is_measured {
		uint_put(m, DURATION, transmute(u64)f64(m.measured.end_ms), 8)
	} else if has_room {
		void_put(m, 2 + 1 + 8)
	}
	bytes_put(m, MUXING_APP, "Ragnarok lib:media/mkv 1")
	bytes_put(m, WRITING_APP, "Ragnarok lib:media/mkv 1")
	master_end(m, info)

	if has_room {
		place_put(m, places[1])
	}

	// The next element is the one that this SeekPosition says.
	place_put :: proc "contextless" (m: ^Muxer, place: int) {
		end := m.fill
		m.fill = place
		uint_put(m, SEEK_POSITION, u64(end) - m.segment, 8)
		m.fill = end
	}
}

@(private)
tracks_put :: proc "contextless" (m: ^Muxer) {
	tracks := master_begin(m, TRACKS)
	for &t, i in m.tracks[:m.track_count] {
		track_put(m, &t, u64(i) + 1)
	}
	master_end(m, tracks)
}

@(private)
track_put :: proc "contextless" (m: ^Muxer, t: ^Mux_Track, number: u64) {
	entry := master_begin(m, TRACK_ENTRY)
	uint_put(m, TRACK_NUMBER, number)
	uint_put(m, TRACK_UID, number)
	uint_put(m, TRACK_TYPE, 1 if t.kind == .Video else 2)
	uint_put(m, FLAG_LACING, 0)
	if t.frame_ns > 0 {
		uint_put(m, DEFAULT_DURATION, t.frame_ns)
	}
	bytes_put(m, LANGUAGE, "und")
	bytes_put(m, CODEC_ID, "V_MJPEG" if t.codec == .Mjpeg else "A_FLAC" if t.codec == .Flac else "A_PCM/INT/LIT")
	if len(t.private_bytes) > 0 {
		bytes_put(m, CODEC_PRIVATE, string(t.private_bytes))
	}
	if t.kind == .Video {
		video := master_begin(m, VIDEO)
		uint_put(m, PIXEL_WIDTH, u64(t.width))
		uint_put(m, PIXEL_HEIGHT, u64(t.height))
		if t.shown_w > 0 && t.shown_h > 0 && (t.shown_w != u64(t.width) || t.shown_h != u64(t.height)) {
			uint_put(m, DISPLAY_WIDTH, t.shown_w)
			uint_put(m, DISPLAY_HEIGHT, t.shown_h)
		}
		master_end(m, video)
	} else {
		audio := master_begin(m, AUDIO)
		uint_put(m, SAMPLING_FREQUENCY, transmute(u64)f64(t.rate), 8)
		uint_put(m, CHANNELS, u64(t.channels))
		if t.depth > 0 {
			uint_put(m, BIT_DEPTH, u64(t.depth))
		}
		master_end(m, audio)
	}
	master_end(m, entry)
}

// `bytes` is nil in a pass that measures.
@(private)
packet_put :: proc "contextless" (m: ^Muxer, track: int, time_ms: u64, size: int, bytes: []u8, keyframe: bool) {
	if m.error != .None {
		return
	}
	if track < 0 || track >= m.track_count || size <= 0 || size > MUX_PACKET_MOST {
		m.error = .Bad_Packet
		return
	}
	if time_ms >= TIME_MOST / 1_000_000 {
		m.error = .Bad_Time
		return
	}
	width := number_width_for(u64(size) + 4)
	total := 1 + width + 4 + size
	is_lead := track == m.lead && keyframe
	if m.in_cluster {
		past := i64(time_ms) - i64(m.cluster_ms)
		if past >= CLUSTER_MS_MOST || past < i64(min(i16)) || past >= CLUSTER_MS && is_lead ||
		   m.fill + total > min(len(m.buffer), CLUSTER_BYTES_MOST) {
			cluster_flush(m)
		}
	}
	#assert(CLUSTER_MS_MOST <= int(max(i16))) // RFC 9559, 11.2
	if !m.in_cluster {
		m.in_cluster, m.is_cued, m.cluster_ms = true, false, time_ms
		id_put(m, CLUSTER)
		m.fill += 4
		uint_put(m, TIMESTAMP, time_ms, 8)
	}
	m.now.end_ms = max(m.now.end_ms, time_ms + 1)
	if is_lead && !m.is_cued {
		m.is_cued = true
		if place, ok := spread_next(&m.cues, m.cue[:]); ok {
			m.cue[place] = {time_ms, m.at - m.segment, u64(m.fill - 8)}
		}
	}
	id_put(m, SIMPLE_BLOCK) // RFC 9559, 10.2
	number_put(m, u64(size) + 4, width)
	number_put(m, u64(track) + 1, 1)
	#assert(TRACKS_MOST < 127)
	ticks := u16(i16(i64(time_ms) - i64(m.cluster_ms)))
	flags := u8(0x80 if keyframe else 0)
	m.fill += copy(m.buffer[m.fill:], []u8{u8(ticks >> 8), u8(ticks), flags})
	if m.fill + size <= len(m.buffer) {
		copy(m.buffer[m.fill:], bytes)
		m.fill += size
		return
	}
	// Larger than the whole buffer, so it is alone in its cluster and goes past it.
	cluster_size_put(m, m.fill + size)
	buffer_flush(m)
	bytes_send(m, bytes, size)
	m.in_cluster = false
}

@(private)
cluster_flush :: proc "contextless" (m: ^Muxer) {
	if m.in_cluster {
		cluster_size_put(m, m.fill)
		buffer_flush(m)
		m.in_cluster = false
	}
}

@(private)
cluster_size_put :: proc "contextless" (m: ^Muxer, size: int) {
	end := m.fill
	m.fill = 4
	number_put(m, u64(size - 8), 4)
	m.fill = end
}

// RFC 9559, 5.1.5, 22.1
@(private)
cues_put :: proc "contextless" (m: ^Muxer) {
	if m.cues.count == 0 {
		return
	}
	#assert(8 + CUES_MOST * 48 <= MUX_BYTES_LEAST)
	cues := master_begin(m, CUES)
	for c in m.cue[:m.cues.count] {
		point := master_begin(m, CUE_POINT, 1)
		uint_put(m, CUE_TIME, c.time_ms)
		positions := master_begin(m, CUE_TRACK_POSITIONS, 1)
		uint_put(m, CUE_TRACK, u64(m.lead) + 1)
		uint_put(m, CUE_CLUSTER_POSITION, c.cluster)
		if c.block > CLUSTER_HEAD - 8 { // not the first one
			uint_put(m, CUE_RELATIVE, c.block)
		}
		master_end(m, positions, 1)
		master_end(m, point, 1)
	}
	master_end(m, cues)
	buffer_flush(m)
}

// -- Elements, into the buffer. Whoever puts them has made sure that there is room --

// How many bytes a size takes. One less has all bits set for the largest, which would mean that it is unknown.
// RFC 8794, 6.3
@(private)
number_width_for :: proc "contextless" (value: u64) -> int {
	width := 1
	for value >= 1 << uint(7 * width) - 1 {
		width += 1
	}
	return width
}

// A number with its marker. RFC 8794, 4
@(private)
number_put :: proc "contextless" (m: ^Muxer, value: u64, width: int) {
	big_put(m, value | 1 << uint(7 * width), width)
}

@(private)
big_put :: proc "contextless" (m: ^Muxer, value: u64, width: int) {
	for &b, i in m.buffer[m.fill:][:width] {
		b = u8(value >> uint(8 * (width - 1 - i)))
	}
	m.fill += width
}

@(private)
bytes_of :: proc "contextless" (value: u64) -> int {
	return max(8 - int(intrinsics.count_leading_zeros(value)) / 8, 1)
}

// It has its marker already.
@(private)
id_put :: proc "contextless" (m: ^Muxer, id: u32) {
	big_put(m, u64(id), bytes_of(u64(id)))
}

// With a `width`, as wide as that whatever the value is. RFC 8794, 7.2, and 7.3 for the bits of a float
@(private)
uint_put :: proc "contextless" (m: ^Muxer, id: u32, value: u64, width := 0) {
	wide := width if width > 0 else bytes_of(value)
	id_put(m, id)
	number_put(m, u64(wide), 1)
	big_put(m, value, wide)
}

@(private)
bytes_put :: proc "contextless" (m: ^Muxer, id: u32, bytes: string) {
	id_put(m, id)
	number_put(m, u64(len(bytes)), number_width_for(u64(len(bytes))))
	m.fill += copy(m.buffer[m.fill:], bytes)
}

// Keeps room for another element of `size` bytes, its name and size included: 2 to 128. RFC 8794, 11.3.2
@(private)
void_put :: proc "contextless" (m: ^Muxer, size: int) {
	id_put(m, VOID)
	number_put(m, u64(size) - 2, 1)
	intrinsics.mem_zero(raw_data(m.buffer[m.fill:]), size - 2)
	m.fill += size - 2
}

// An element with others in it: what comes until master_end, which has to be told the same width of its size.
@(private)
master_begin :: proc "contextless" (m: ^Muxer, id: u32, width := 4) -> (inside: int) {
	id_put(m, id)
	m.fill += width
	return m.fill
}

@(private)
master_end :: proc "contextless" (m: ^Muxer, inside: int, width := 4) {
	end := m.fill
	m.fill = inside - width
	number_put(m, u64(end - inside), width)
	m.fill = end
}
