#+vet !unused-procedures
package flac

/*
FLAC inside of another kind of file, such as Matroska, which has all that is in front of the frames in one
place, and each frame as a packet of its own. RFC 9639, 10.2. A decoder that open_header began is only for
decode_packet: `next` and `seek` are for whole files.
*/
// [spec:rfc-9639#10.2]

// Reads `header`, from the "fLaC" up to the first frame. It is not needed afterwards.
open_header :: proc "contextless" (d: ^Decoder, header: []u8, samples: ^[SAMPLES_MOST]i64) -> Error {
	d.packet = header
	defer d.packet = nil
	return open(d, packet_read, d, u64(len(header)), samples)
}

// Decodes one frame, of `count` samples for each channel. If it is damaged, the next packet is as good as ever.
decode_packet :: proc "contextless" (d: ^Decoder, packet: []u8) -> (count: int, ok: bool) {
	f := &d.input
	d.packet = packet
	defer d.packet = nil
	f.read, f.user_ptr = packet_read, d
	f.base, f.count, f.at = 0, 0, 0 // forget the packet before
	input_seek(f, 0)
	h := header_read(d, input_look(f, HEADER_BYTES_MOST)) or_return
	frame_read(d, h, 0) or_return
	d.sample = h.sample + u64(h.size)
	return h.size, true
}

@(private)
packet_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int {
	packet := (^Decoder)(user_ptr).packet
	return copy(into, packet[min(offset, u64(len(packet))):])
}
