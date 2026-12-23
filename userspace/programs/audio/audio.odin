/*
The mixer: it has the sound card's ring to itself, and adds up what all programs play. Services 6
*/
package audio

import "base:intrinsics"
import "lib:proto"
import "lib:sys"

LEAD :: proto.MIX_FRAMES // frames that wait for the card at most

Stream :: struct {
	stream: ^proto.Audio_Stream, // nil: a free row
	id:     u32,
	region: sys.Handle,
	peer:   sys.Handle,
	loud:   bool, // it can set the volume
}

g_ring: ^proto.Audio_Ring
g_ring_notify: sys.Handle
g_streams: [proto.CLIENTS_MOST]Stream
g_volume := 100 // percent

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
	proto.start_open(start)
	messages_read()
	if g_ring == nil {
		proto.exit("There is no sound card")
	}
	volume_set(g_volume)
	for {
		messages_read()
		mix()
		proto.wake_wait()
	}
}

messages_read :: proc "contextless" () {
	for m in proto.message_pop() {
		#partial switch m.kind {
		case .Connect:
			if m.service == .Speaker {
				g_ring, g_ring_notify = proto.connect(proto.Audio_Ring, m), m.peer
				proto.wake_add(m.arrived)
				continue
			}
			stream_add(m)
		case .Disconnect:
			for &s in g_streams {
				if s.stream != nil && s.id == m.id {
					sys.region_unmap(s.stream, size_of(proto.Audio_Stream) / sys.PAGE_BYTES)
					sys.handle_close(s.region)
					sys.handle_close(s.peer)
					s = {}
				}
			}
		}
	}
}

stream_add :: proc "contextless" (m: ^proto.Message) {
	for &s in g_streams {
		if s.stream != nil {
			continue
		}
		stream := proto.connect(proto.Audio_Stream, m)
		if stream == nil {
			break
		}
		s = {stream = stream, id = m.id, region = m.region, peer = m.peer, loud = bool(m.writable)}
		return
	}
	proto.connection_drop(m)
}

volume_set :: proc "contextless" (percent: int) {
	g_volume = min(percent, 100)
	number: [20]u8
	proto.status_set(proto.format_u64(&number, u64(g_volume)), "%")
}

// Fills the ring as far as it should be, if anybody plays.
mix :: proc "contextless" () {
	@(static) sums: [LEAD][2]i32
	written := g_ring.written.count
	waiting := written - intrinsics.atomic_load(&g_ring.read.count)
	room := LEAD - int(min(waiting, LEAD))
	most := 0
	for &s in g_streams {
		if s.stream == nil {
			continue
		}
		if wish := intrinsics.volatile_load(&s.stream.volume); wish != 0 {
			s.stream.volume = 0
			if s.loud {
				volume_set(int(min(wish, 101)) - 1)
			}
		}
		read := s.stream.read.count
		ready := intrinsics.atomic_load(&s.stream.written.count) - read
		if ready > proto.STREAM_FRAMES { // that cannot be: begin anew from there
			s.stream.read.count = read + ready
			continue
		}
		count := min(int(ready), room)
		if count == 0 {
			continue
		}
		for i in most ..< count {
			sums[i] = 0
		}
		most = max(most, count)
		gain := 1 << 16 - i32(min(intrinsics.volatile_load(&s.stream.softer), 1 << 16))
		for i in 0 ..< count {
			frame := s.stream.frames[(read + u64(i)) % proto.STREAM_FRAMES]
			sums[i] += {i32(frame.x) * gain >> 16, i32(frame.y) * gain >> 16}
		}
		intrinsics.atomic_store(&s.stream.read.count, read + u64(count))
		sys.event_raise(s.peer)
	}
	if most == 0 {
		return
	}
	for sum, i in sums[:most] {
		x := clamp(sum.x * i32(g_volume) / 100, -0x8000, 0x7FFF)
		y := clamp(sum.y * i32(g_volume) / 100, -0x8000, 0x7FFF)
		g_ring.frames[(written + u64(i)) % proto.AUDIO_FRAMES] = {i16(x), i16(y)}
	}
	intrinsics.atomic_store(&g_ring.written.count, written + u64(most))
	sys.event_raise(g_ring_notify)
}
