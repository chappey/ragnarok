#+vet !unused-procedures
/*
Matroska: which packets of picture and sound are where in a file, and when each is due. The caller owns all
memory and reads the file, of which nothing is trusted. RFC 8794, RFC 9559, Services 33

  mkv.odin   what is in front of the packets, going through them, and finding a time
  ebml.odin  the elements that all of it is made of
  mux.odin   writing such a file
  cut.odin   a part of one as a file of its own
*/
// [doc:services/33#33]
package mkv

TRACKS_MOST :: 8 // our choice. More are left out
CUES_MOST   :: 2048 // our choice: places to seek to. Of more, every other is dropped, and so on
FRAMES_MOST :: 256 // in one block. RFC 9559, 10.3
@(private)
STEPS_OPEN :: 1 << 20 // our choice: elements that `open` looks at, with one for each cue
@(private)
STEPS_PACKET :: 1 << 13 // our choice: elements between two packets
@(private)
STEPS_SEEK :: 1 << 13 // our choice: elements that a search without cues looks at
@(private)
STEPS_MEASURE :: 1 << 17 // our choice: elements looked at in a file that does not say how long it is: some hours of it
@(private)
TIME_MOST :: 1 << 62 // our choice: nanoseconds, some 146 years, and bytes of a file
@(private)
TICK_MOST :: 1 << 40 // our choice: nanoseconds, some 18 minutes
@(private)
SIDE_MOST :: 1 << 24 // our choice: more than any pixels, channels or bits there are

// How much there is of the file from there on, up to the length of `into`.
Read :: #type proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int

Kind :: enum u8 {
	Other,
	Video,
	Audio,
}

Codec :: enum u8 {
	Unknown, // its packets are passed over
	Mjpeg,
	Flac,
	Pcm, // whole numbers with the low byte first, as in a WAV file
}

Track :: struct {
	number:                u64, // what the blocks call it
	kind:                  Kind,
	codec:                 Codec,
	width, height:         int, // in pixels
	shown_w, shown_h:      u64, // only their ratio counts
	frame_ns:              u64, // from one frame to the next, or 0
	rate, channels, depth: int,
	private_at:            u64, // where in the file the codec has what it needs first, if private_size > 0
	private_size:          u64,
}

Packet :: struct {
	track:       int, // of Demuxer.tracks
	kind:        Kind,
	pts_us:      u64,
	file_offset: u64,
	size:        u64,
	keyframe:    bool,
}

Cue :: struct {
	time_ns:        u64,
	cluster_offset: u64, // in the file
}

Demuxer :: struct {
	tracks:                     [TRACKS_MOST]Track,
	track_count:                int,
	duration_ns:                u64, // 0 if the file does not say
	// The rest is ours.
	cues:                       [CUES_MOST]Cue,
	cue_count:                  int,
	read:                       Read,
	user_ptr:                   rawptr,
	size:                       u64,
	scale:                      u64, // nanoseconds in a tick
	steps:                      int, // elements that may still be looked at
	segment, segment_end:       u64,
	first:                      u64, // cluster
	at:                         u64, // the next element
	in_cluster:                 bool,
	cluster_end:                u64,
	ticks:                      u64, // the time of the cluster
	timed:                      bool, // it is known
	block:                      Packet, // of its frames, the one that is next
	block_ns:                   u64,
	frame_sizes:                [FRAMES_MOST]u64,
	frame, frame_count:         int,
	window_at:                  u64,
	window_count:               int,
	window:                     [WINDOW_BYTES]u8,
}

Error :: enum u8 {
	None,
	Not_Matroska,
	Too_New,
	Cut_Off,
	Damaged,
	No_Tracks,
}

error_text :: proc "contextless" (error: Error) -> string {
	@(static, rodata) texts := [Error]string {
		.None         = "",
		.Not_Matroska = "This is not a Matroska file",
		.Too_New      = "This Matroska file needs a newer program",
		.Cut_Off      = "The file is cut off",
		.Damaged      = "The file is damaged",
		.No_Tracks    = "There is nothing to play in the file",
	}
	return texts[error]
}

Status :: enum u8 {
	Ok,
	Again, // much was passed over. The next call goes on
	Damaged, // some was left out. The next call goes on behind it
	End,
}

// Reads what is in front of the packets, and the cues, wherever they are.
open :: proc "contextless" (d: ^Demuxer, read: Read, user_ptr: rawptr, size: u64) -> Error {
	// Field by field, as the tables are large.
	d.read, d.user_ptr, d.size = read, user_ptr, min(size, TIME_MOST)
	d.window_at, d.window_count = 0, 0
	d.track_count, d.cue_count, d.duration_ns = 0, 0, 0
	d.scale = 1_000_000 // RFC 9559, 5.1.2.9
	d.frame, d.frame_count, d.in_cluster = 0, 0, false
	d.steps = STEPS_OPEN

	head, error := element_read(d, 0, d.size)
	if error != .None || head.id != EBML {
		return .Not_Matroska
	}
	header_read(d, head) or_return
	top := Walk{at = head.end, end = d.size}
	segment: Element
	for segment.id != SEGMENT {
		ok: bool
		if segment, ok = element_next(d, &top); !ok {
			return top.error if top.error != .None else .Cut_Off
		}
	}
	d.segment, d.segment_end = segment.at, min(segment.end, d.size)

	// These can also be behind the packets, and then something in front of them says where. RFC 9559, 6.3
	names := [3]u32{INFO, TRACKS, CUES}
	places: [3]u64
	d.first = d.segment_end
	w := Walk{at = d.segment, end = d.segment_end}
	for e in element_next(d, &w) {
		if e.id == CLUSTER {
			d.first = e.start
			break
		}
		if e.id == SEEK_HEAD {
			places_read(d, e, names, &places) or_return
		}
		for name, i in names {
			if e.id == name {
				places[i] = e.start
			}
		}
	}
	if w.error != .None {
		return w.error
	}
	for place, i in places {
		if place == 0 {
			continue
		}
		e, wrong := element_read(d, place, d.segment_end)
		if wrong != .None || e.id != names[i] {
			continue // no tracks is an error below, and all else can be missing
		}
		switch e.id {
		case INFO:   info_read(d, e) or_return
		case TRACKS: tracks_read(d, e) or_return
		case CUES:   cues_read(d, e)
		}
	}
	if track_first(d, .Other) < 0 {
		return .No_Tracks
	}
	if d.duration_ns == 0 && d.cue_count == 0 {
		clusters_measure(d)
	}
	d.at, d.in_cluster, d.frame, d.frame_count = d.first, false, 0, 0
	return .None
}

/*
Finds the duration and the cues of a file that has neither, as one that was written while it was recorded, by going
from cluster to cluster up to the first keyframe in each, and through all of the last one. If a cluster does not say
where it ends, or if there are too many, the file stays as it is.
*/
@(private)
clusters_measure :: proc "contextless" (d: ^Demuxer) {
	lead := track_lead(d)
	spread: Spread
	left := STEPS_MEASURE
	last: Element
	end_us := u64(0)
	segment_end := d.segment_end
	defer d.segment_end = segment_end

	w := Walk{at = d.first, end = segment_end}
	for left > 0 && w.at < segment_end {
		d.steps = left
		e, ok := element_next(d, &w)
		left = d.steps - 1
		if !ok {
			break // the file was cut off there
		}
		if e.id != CLUSTER {
			continue
		}
		if e.end == UNKNOWN {
			left = 0
			break
		}
		last = e
		d.segment_end = e.end // so that the packets end there too
		cluster_enter(d, e)
		for d.frame, d.frame_count = 0, 0; left > 0; {
			p, status := next_packet(d)
			left -= STEPS_PACKET - d.steps + 1
			if status == .End {
				break
			}
			if status == .Ok && p.track == lead && p.keyframe {
				cue := Cue{p.pts_us * 1000, e.start}
				if spread.count > 0 && cue.time_ns <= d.cues[spread.count - 1].time_ns {
					break // as in cues_read
				}
				if at, room := spread_next(&spread, d.cues[:]); room {
					d.cues[at] = cue
				}
				break
			}
		}
	}
	if last.id == CLUSTER {
		d.segment_end = last.end
		cluster_enter(d, last)
		for d.frame, d.frame_count = 0, 0; left > 0; {
			p, status := next_packet(d)
			left -= STEPS_PACKET - d.steps + 1
			if status == .End {
				break
			}
			if status == .Ok {
				end_us = max(end_us, p.pts_us + packet_us(&d.tracks[p.track], p.size))
			}
		}
	}
	if left > 0 {
		d.duration_ns = min(end_us, TIME_MOST / 1000) * 1000
		d.cue_count = spread.count
	}
}

// How long a packet takes, or 0 if only its codec knows.
@(private)
packet_us :: proc "contextless" (t: ^Track, size: u64) -> u64 {
	if t.codec == .Pcm && t.depth >= 8 {
		return min(size, 1 << 40) / u64(t.channels * t.depth / 8) * 1_000_000 / u64(t.rate)
	}
	return t.frame_ns / 1000
}

// The track that cues are for: that of the picture if there is one.
@(private)
track_lead :: proc "contextless" (d: ^Demuxer) -> int {
	lead := track_first(d, .Video)
	return lead if lead >= 0 else track_first(d, .Other)
}

// The first track of that kind with a codec that we know, or of any kind for .Other. -1 if there is none.
track_first :: proc "contextless" (d: ^Demuxer, kind: Kind) -> int {
	for t, i in d.tracks[:d.track_count] {
		if t.codec != .Unknown && (kind == .Other || t.kind == kind) {
			return i
		}
	}
	return -1
}

// RFC 8794, 11.2, with what RFC 9559, 4.3 allows
@(private)
header_read :: proc "contextless" (d: ^Demuxer, head: Element) -> Error {
	known := false
	w := inside(head)
	for e in element_next(d, &w) {
		switch e.id {
		case DOC_TYPE: known = text_is(d, e, "matroska") || text_is(d, e, "webm")
		case READ_VERSION, ID_LENGTH, SIZE_LENGTH:
			most := u64(1 if e.id == READ_VERSION else 4 if e.id == ID_LENGTH else 8)
			if value := uint_of(d, e) or_return; value > most {
				return .Too_New
			}
		}
	}
	if w.error != .None {
		return w.error
	}
	return .None if known else .Not_Matroska
}

// Where the elements of those names are. RFC 9559, 5.1.1, 16
@(private)
places_read :: proc "contextless" (d: ^Demuxer, head: Element, names: [3]u32, places: ^[3]u64) -> Error {
	w := inside(head)
	for seek in element_next(d, &w) {
		if seek.id != SEEK {
			continue
		}
		id, position: u64
		inner := inside(seek)
		for e in element_next(d, &inner) {
			switch e.id {
			case SEEK_ID:       id = uint_of(d, e) or_return
			case SEEK_POSITION: position = uint_of(d, e) or_return
			}
		}
		if inner.error != .None {
			return inner.error
		}
		for name, i in names {
			if id == u64(name) && places[i] == 0 && position < d.segment_end - d.segment {
				places[i] = d.segment + position
			}
		}
	}
	return w.error
}

// RFC 9559, 5.1.2
@(private)
info_read :: proc "contextless" (d: ^Demuxer, head: Element) -> Error {
	ticks: f64
	w := inside(head)
	for e in element_next(d, &w) {
		switch e.id {
		case TIMESTAMP_SCALE: d.scale = uint_of(d, e) or_return
		case DURATION:        ticks = float_of(d, e) or_return
		}
	}
	if d.scale == 0 || d.scale > TICK_MOST {
		return .Damaged
	}
	if ns := ticks * f64(d.scale); ns >= 1 && ns < TIME_MOST { // and so it is a number
		d.duration_ns = u64(ns)
	}
	return w.error
}

// RFC 9559, 5.1.4
@(private)
tracks_read :: proc "contextless" (d: ^Demuxer, head: Element) -> Error {
	w := inside(head)
	for e in element_next(d, &w) {
		if e.id == TRACK_ENTRY && d.track_count < TRACKS_MOST {
			d.tracks[d.track_count] = track_read(d, e) or_return
			d.track_count += 1
		}
	}
	return w.error
}

@(private)
track_read :: proc "contextless" (d: ^Demuxer, head: Element) -> (t: Track, error: Error) {
	t.rate, t.channels = 8000, 1 // RFC 9559, 5.1.4.1.29.1, 5.1.4.1.29.3
	encoded := false
	w := inside(head)
	for e in element_next(d, &w) {
		switch e.id {
		case TRACK_NUMBER: t.number = uint_of(d, e) or_return
		case TRACK_TYPE:
			switch uint_of(d, e) or_return {
			case 1: t.kind = .Video
			case 2: t.kind = .Audio
			}
		case DEFAULT_DURATION:
			t.frame_ns = uint_of(d, e) or_return
			if t.frame_ns > TICK_MOST {
				t.frame_ns = 0
			}
		case CODEC_ID:
			t.codec = .Mjpeg if text_is(d, e, "V_MJPEG") else
				.Flac if text_is(d, e, "A_FLAC") else
				.Pcm if text_is(d, e, "A_PCM/INT/LIT") else .Unknown
		case CODEC_PRIVATE:     t.private_at, t.private_size = e.at, e.end - e.at
		case CONTENT_ENCODINGS: encoded = true // packed or encrypted
		case VIDEO:             video_read(d, e, &t) or_return
		case AUDIO:             audio_read(d, e, &t) or_return
		}
	}
	fits := false
	switch t.codec {
	case .Mjpeg:
		fits = t.kind == .Video && t.width > 0 && t.height > 0
	case .Flac, .Pcm:
		fits = t.kind == .Audio && t.rate > 0 && t.channels > 0
	case .Unknown:
	}
	if !fits || encoded || t.number == 0 {
		t.codec = .Unknown
	}
	return t, w.error
}

// RFC 9559, 5.1.4.1.28
@(private)
video_read :: proc "contextless" (d: ^Demuxer, head: Element, t: ^Track) -> Error {
	w := inside(head)
	for e in element_next(d, &w) {
		switch e.id {
		case PIXEL_WIDTH:    t.width = int(min(uint_of(d, e) or_return, SIDE_MOST))
		case PIXEL_HEIGHT:   t.height = int(min(uint_of(d, e) or_return, SIDE_MOST))
		case DISPLAY_WIDTH:  t.shown_w = uint_of(d, e) or_return
		case DISPLAY_HEIGHT: t.shown_h = uint_of(d, e) or_return
		}
	}
	if t.shown_w == 0 || t.shown_h == 0 || t.shown_w > SIDE_MOST || t.shown_h > SIDE_MOST {
		t.shown_w, t.shown_h = u64(t.width), u64(t.height)
	}
	return w.error
}

// RFC 9559, 5.1.4.1.29
@(private)
audio_read :: proc "contextless" (d: ^Demuxer, head: Element, t: ^Track) -> Error {
	w := inside(head)
	for e in element_next(d, &w) {
		switch e.id {
		case SAMPLING_FREQUENCY:
			rate := float_of(d, e) or_return
			t.rate = int(rate) if rate >= 1 && rate < 1 << 20 else 0
		case CHANNELS:  t.channels = int(min(uint_of(d, e) or_return, SIDE_MOST))
		case BIT_DEPTH: t.depth = int(min(uint_of(d, e) or_return, SIDE_MOST))
		}
	}
	return w.error
}

// The places of one track. They are only a help, so whatever is wrong
// with them ends them. RFC 9559, 5.1.5, 22
@(private)
cues_read :: proc "contextless" (d: ^Demuxer, head: Element) {
	wanted := track_lead(d)
	if wanted < 0 {
		return
	}
	spread: Spread
	w := inside(head)
	for point in element_next(d, &w) {
		if point.id != CUE_POINT {
			continue
		}
		ticks, place := max(u64), max(u64)
		inner := inside(point)
		for e in element_next(d, &inner) {
			if e.id == CUE_TIME {
				ticks = uint_of(d, e) or_else max(u64)
			}
			if e.id != CUE_TRACK_POSITIONS {
				continue
			}
			track, cluster := u64(0), max(u64)
			positions := inside(e)
			for p in element_next(d, &positions) {
				switch p.id {
				case CUE_TRACK:            track = uint_of(d, p) or_else 0
				case CUE_CLUSTER_POSITION: cluster = uint_of(d, p) or_else max(u64)
				}
			}
			if track == d.tracks[wanted].number {
				place = cluster
			}
		}
		if ticks > TIME_MOST / d.scale || place >= d.segment_end - d.segment {
			continue
		}
		cue := Cue{ticks * d.scale, d.segment + place}
		if d.cue_count > 0 && cue.time_ns <= d.cues[d.cue_count - 1].time_ns {
			continue // they have to be in order for the search
		}
		if at, ok := spread_next(&spread, d.cues[:]); ok {
			d.cues[at] = cue
		}
		d.cue_count = spread.count
	}
}

// Which of a row of items are in a table that is too small for all. Zero is none so far.
@(private)
Spread :: struct {
	count:   int, // in the table
	seen:    int,
	doubled: uint, // how often the table was full. Every `1 << doubled`th item is in it
}

// Where in the table the next item goes, or false if it is left out.
@(private)
spread_next :: proc "contextless" (s: ^Spread, table: []$T) -> (at: int, ok: bool) {
	s.seen += 1
	if (s.seen - 1) & (1 << s.doubled - 1) != 0 {
		return
	}
	#assert(CUES_MOST % 2 == 0)
	if s.count == len(table) {
		s.count /= 2
		for i in 0 ..< s.count {
			table[i] = table[2 * i]
		}
		s.doubled += 1
	}
	s.count += 1
	return s.count - 1, true
}

// Says what the next packet is, and where, without reading it.
next_packet :: proc "contextless" (d: ^Demuxer) -> (pkt: Packet, status: Status) {
	d.steps = STEPS_PACKET
	for d.frame == d.frame_count {
		if d.in_cluster && d.at >= d.cluster_end {
			d.in_cluster = false
		}
		if d.at >= d.segment_end {
			return pkt, .End
		}
		if d.steps < STEPS_PACKET / 2 { // the rest is for what is in one group
			return pkt, .Again
		}
		end := d.cluster_end if d.in_cluster else d.segment_end
		e, error := element_read(d, d.at, end)
		if error != .None { // so nobody knows where the next one is
			d.at = end
			return pkt, .Damaged
		}
		d.at = e.end
		switch e.id {
		case CLUSTER:
			cluster_enter(d, e)
		case SEEK_HEAD, INFO, TRACKS, CUES, CHAPTERS, TAGS, ATTACHMENTS:
			d.in_cluster = false // how one ends that did not say where. RFC 9559, 4.5
		case TIMESTAMP:
			d.ticks, error = uint_of(d, e)
			d.timed = error == .None && d.ticks <= TIME_MOST / d.scale
		case SIMPLE_BLOCK: error = block_take(d, e, simple = true)
		case BLOCK_GROUP:  error = group_take(d, e)
		}
		if error != .None {
			return pkt, .Damaged
		}
	}
	pkt = d.block
	size := d.frame_sizes[d.frame]
	pkt.size = size
	pkt.pts_us = (d.block_ns + u64(d.frame) * d.tracks[pkt.track].frame_ns) / 1000 // RFC 9559, 10.3.5
	d.block.file_offset += size
	d.frame += 1
	return pkt, .Ok
}

@(private)
cluster_enter :: proc "contextless" (d: ^Demuxer, e: Element) {
	d.at, d.cluster_end = e.at, min(e.end, d.segment_end)
	d.in_cluster, d.timed = true, false
}

// A block with more about it: it is a keyframe if it refers to no other. RFC 9559, 5.1.3.5
@(private)
group_take :: proc "contextless" (d: ^Demuxer, group: Element) -> Error {
	block: Element
	refers := false
	w := inside(group)
	for e in element_next(d, &w) {
		switch e.id {
		case BLOCK:           block = e
		case REFERENCE_BLOCK: refers = true
		}
	}
	if w.error != .None || block.id == 0 {
		return .Damaged
	}
	block_take(d, block, simple = false) or_return
	d.block.keyframe = !refers
	return .None
}

// Finds the frames in a block. RFC 9559, 10
@(private)
block_take :: proc "contextless" (d: ^Demuxer, e: Element, simple: bool) -> Error {
	at := e.at
	head := bytes_at(d, at, 8 + 3)
	head = head[:min(u64(len(head)), e.end - at)]
	number, width, _ := number_read(head)
	if width == 0 || len(head) < width + 3 || !d.timed {
		return .Damaged
	}
	track := -1
	for t, i in d.tracks[:d.track_count] {
		if t.number == number && t.codec != .Unknown {
			track = i
			break
		}
	}
	if track < 0 {
		return .None
	}
	ticks := i64(d.ticks) + i64(i16(u16(head[width]) << 8 | u16(head[width + 1]))) // RFC 9559, 11.2
	flags := head[width + 2]
	at += u64(width + 3)
	count := 1
	if flags & 0x06 != 0 {
		count = int(byte_at(d, &at, e.end) or_return) + 1
	}
	#assert(FRAMES_MOST == int(max(u8)) + 1)
	last := count - 1 // its size is what is left
	sum := u64(0)
	switch flags & 0x06 {
	case 0x02: // Xiph. RFC 9559, 10.3.2
		for &size in d.frame_sizes[:last] {
			size = 0
			for part := u8(255); part == 255; size += u64(part) {
				part = byte_at(d, &at, e.end) or_return
			}
			sum += size
		}
	case 0x06: // EBML: the first size, and how much each differs from that before. RFC 9559, 10.3.3
		size := i64(0)
		for i in 0 ..< last {
			from := bytes_at(d, at, 8)
			from = from[:min(u64(len(from)), e.end - at)]
			value, used, _ := number_read(from)
			if used == 0 {
				return .Damaged
			}
			at += u64(used)
			size += i64(value) - (0 if i == 0 else 1 << uint(7 * used - 1) - 1)
			if size < 0 || u64(size) > e.end - at {
				return .Damaged
			}
			d.frame_sizes[i] = u64(size)
			sum += u64(size)
		}
	case 0x04: // all of one size. RFC 9559, 10.3.4
		if (e.end - at) % u64(count) != 0 {
			return .Damaged
		}
		for &size in d.frame_sizes[:last] {
			size = (e.end - at) / u64(count)
			sum += size
		}
	}
	if sum > e.end - at {
		return .Damaged
	}
	d.frame_sizes[last] = e.end - at - sum
	d.block = {track = track, kind = d.tracks[track].kind, file_offset = at}
	d.block.keyframe = simple && flags & 0x80 != 0
	d.block_ns = u64(max(ticks, 0)) * d.scale
	d.frame, d.frame_count = 0, count
	return .None
}

@(private)
byte_at :: proc "contextless" (d: ^Demuxer, at: ^u64, end: u64) -> (b: u8, error: Error) {
	from := bytes_at(d, at^, 1)
	if at^ >= end || len(from) == 0 {
		return 0, .Damaged
	}
	at^ += 1
	return from[0], .None
}

// Goes on at the start of the cluster that the time is in, so the first packets are from before it. False
// if there is no cluster: then it goes on where they should begin.
seek :: proc "contextless" (d: ^Demuxer, target_us: u64) -> bool {
	target := min(target_us, TIME_MOST / 1000) * 1000
	d.frame, d.frame_count = 0, 0
	d.steps = STEPS_SEEK
	low, high := 0, d.cue_count // how many are not behind it
	for low < high {
		middle := (low + high) / 2
		if d.cues[middle].time_ns <= target {
			low = middle + 1
		} else {
			high = middle
		}
	}
	if low > 0 && cluster_seek(d, d.cues[low - 1].cluster_offset) {
		return true
	}
	place := d.first
	if d.cue_count == 0 { // from one to the next, which only takes the start of each
		w := Walk{at = d.first, end = d.segment_end}
		for e in element_next(d, &w) {
			if e.id != CLUSTER {
				continue
			}
			ticks := cluster_ticks(d, e)
			if ticks > target / d.scale || e.end == UNKNOWN {
				break
			}
			place = e.start
		}
	}
	return cluster_seek(d, place)
}

@(private)
cluster_seek :: proc "contextless" (d: ^Demuxer, place: u64) -> bool {
	d.steps = max(d.steps, 1)
	e, error := element_read(d, place, d.segment_end)
	if error != .None || e.id != CLUSTER {
		d.at, d.in_cluster = d.first, false
		return false
	}
	cluster_enter(d, e)
	return true
}

// The time of a cluster, which should be the first in it, or 0. RFC 9559, 5.1.3.1
@(private)
cluster_ticks :: proc "contextless" (d: ^Demuxer, cluster: Element) -> u64 {
	w := inside(cluster)
	for e in element_next(d, &w) {
		switch e.id {
		case TIMESTAMP:                 return uint_of(d, e) or_else 0
		case SIMPLE_BLOCK, BLOCK_GROUP: return 0
		}
	}
	return 0
}
