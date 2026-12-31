#+vet !unused-procedures
package mkv

/*
A part of a file as a file of its own, with all packets as they are. cut_begin, and cut_next until it says that
there is no more: each call copies one packet, so whoever has a window can go on in between.

The picture that is there at the start stays, however long ago it came. Sound can only begin with a packet, so it may
start up to one packet later, and that much is silent. Pictures that need others before them, which no codec here
does, would not come out right.
*/

Cut :: struct {
	at_us:     u64, // how far it is, of from_us to to_us
	from_us:   u64,
	to_us:     u64, // at most the end of the file
	error:     Cut_Error,
	// The rest is ours.
	source:    Error,
	demuxer:   Demuxer,
	muxer:     Muxer,
	tracks:    [Kind]int, // of the file, or -1
	new:       [Kind]int, // the same in the new one
	is_past:   [Kind]bool,
	shown:     Packet, // the last picture that is not later than the start
	is_used:   bool,
	header:    Flac_Header,
	packet:    []u8,
}

Cut_Error :: enum u8 {
	None,
	Source, // cannot be read as Matroska
	Damaged,
	Too_Large, // a packet
	Nothing, // is in that part
	Target, // cannot be written
}

cut_error_text :: proc "contextless" (c: ^Cut) -> string {
	switch c.error {
	case .None:      return ""
	case .Source:    return error_text(c.source)
	case .Damaged:   return "a part of the file is damaged"
	case .Too_Large: return "a picture or a piece of sound is too large"
	case .Nothing:   return "there is nothing in that part"
	case .Target:    return mux_error_text(c.muxer.error)
	}
	return ""
}

// `buffer` is for the muxer, and `packet` as large as the largest packet may be. `user_ptr` is for all three.
cut_begin :: proc "contextless" (c: ^Cut, from_us, to_us, size: u64, buffer, packet: []u8, user_ptr: rawptr, read: Read, write: Write, patch: Patch) -> bool {
	c.at_us, c.from_us, c.to_us, c.error = from_us, from_us, to_us, .None
	c.shown, c.is_used, c.packet = {}, false, packet
	d, m := &c.demuxer, &c.muxer
	if c.source = open(d, read, user_ptr, size); c.source != .None {
		c.error = .Source
		return false
	}
	if d.duration_ns > 0 {
		c.to_us = min(to_us, d.duration_ns / 1000)
	}
	if c.to_us <= from_us {
		c.error = .Nothing
		return false
	}
	mux_open(m, buffer)
	c.tracks = {.Other = -1, .Video = track_first(d, .Video), .Audio = track_first(d, .Audio)}
	for track, kind in c.tracks {
		c.is_past[kind] = track < 0
		if track < 0 {
			continue
		}
		t := d.tracks[track]
		private: []u8
		if t.codec == .Flac {
			if t.private_size < size_of(c.header) || read(user_ptr, t.private_at, c.header[:]) < size_of(c.header) || !flac_header_check(&c.header) {
				c.error = .Damaged
				return false
			}
			flac_header_cut(&c.header)
			private = c.header[:]
		}
		c.new[kind], _ = mux_track_add(m, t, private)
	}
	mux_begin(m, write, user_ptr, patch)
	// Sound can lie somewhat in front of the picture that it belongs to.
	EARLY :: 2_000_000 // our choice
	seek(d, from_us - min(from_us, EARLY))
	return cut_check(c)
}

// Copies the next packet. False at the end, or if there is an error; the new file is whole if there is none.
cut_next :: proc "contextless" (c: ^Cut) -> bool {
	if c.error != .None {
		return false
	}
	p: Packet
	status := Status.End
	if !c.is_past[.Video] || !c.is_past[.Audio] {
		p, status = next_packet(&c.demuxer)
	}
	switch status {
	case .Again: return true
	case .Damaged:
		c.error = .Damaged
		return false
	case .End:
		if c.shown.size > 0 {
			packet_copy(c, c.shown, 0) or_return
		}
		if !c.is_used {
			c.error = .Nothing
			return false
		}
		mux_end(&c.muxer, (c.to_us - c.from_us + 500) / 1000)
		cut_check(c)
		return false
	case .Ok:
	}
	if p.kind == .Other || p.track != c.tracks[p.kind] {
		return true
	}
	if p.pts_us >= c.to_us {
		c.is_past[p.kind] = true
		return true
	}
	if p.kind == .Video {
		if p.pts_us <= c.from_us {
			c.shown = p
			return true
		}
		if c.shown.size > 0 {
			packet_copy(c, c.shown, 0) or_return
			c.shown.size = 0
		}
	}
	if p.pts_us < c.from_us {
		return true
	}
	c.at_us = max(c.at_us, p.pts_us)
	return packet_copy(c, p, p.pts_us - c.from_us)
}

@(private="file")
packet_copy :: proc "contextless" (c: ^Cut, p: Packet, us: u64) -> bool {
	d := &c.demuxer
	if p.size > u64(len(c.packet)) {
		c.error = .Too_Large
		return false
	}
	for count := 0; count < int(p.size); {
		got := d.read(d.user_ptr, p.file_offset + u64(count), c.packet[count:p.size])
		if got == 0 {
			c.error = .Damaged
			return false
		}
		count += got
	}
	mux_packet(&c.muxer, c.new[p.kind], (us + 500) / 1000, c.packet[:p.size])
	c.is_used = true
	return cut_check(c)
}

@(private="file")
cut_check :: proc "contextless" (c: ^Cut) -> bool {
	if c.muxer.error != .None {
		c.error = .Target
	}
	return c.error == .None
}

/*
What a track with FLAC has in front: "fLaC", and STREAMINFO as the only block of metadata. Others are left out: a seek
table is wrong in here, and what is in the comments is said by Matroska in its own way. RFC 9639, 8.1 and 8.2
*/
// [spec:rfc-9639#8.1] [spec:rfc-9639#8.2]
Flac_Header :: [42]u8
@(private)
FLAC_INFO :: 8 // where in it the contents of STREAMINFO begin

// Whether that is what it should be. It becomes the only block.
flac_header_check :: proc "contextless" (header: ^Flac_Header) -> bool {
	header[4] |= 0x80 // the last block of metadata
	return string(header[:4]) == "fLaC" && header[4] == 0x80 && header[5] == 0 && header[6] == 0 && header[7] == 34
}

// How many samples there are and their MD5 are not true any more. 0 is for what is not known.
flac_header_cut :: proc "contextless" (header: ^Flac_Header) {
	info := header[FLAC_INFO:]
	info[13] &= 0xF0
	for &byte in info[14:34] {
		byte = 0
	}
}

// Makes one header for the frames of both, if they are of the same kind.
flac_header_join :: proc "contextless" (to, other: ^Flac_Header) -> bool {
	a, b := to[FLAC_INFO:], other[FLAC_INFO:]
	if a[10] != b[10] || a[11] != b[11] || a[12] != b[12] || a[13] & 0xF0 != b[13] & 0xF0 { // rate, channels and depth
		return false
	}
	least := min(u16(a[0]) << 8 | u16(a[1]), u16(b[0]) << 8 | u16(b[1])) // samples in a block
	most := max(u16(a[2]) << 8 | u16(a[3]), u16(b[2]) << 8 | u16(b[3]))
	a[0], a[1], a[2], a[3] = u8(least >> 8), u8(least), u8(most >> 8), u8(most)
	for &byte in a[4:10] { // bytes in a frame: not known
		byte = 0
	}
	return true
}