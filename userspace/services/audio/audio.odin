/*
The mixer: it has the sound card's ring to itself, and adds up what all programs play. [doc:services/06-audio#6]
*/
package audio

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"

LEAD :: ipc.MIX_FRAMES // frames that wait for the card at most

Stream :: struct {
	stream: ^ipc.Audio_Stream, // nil: a free row
	id:     u32,
	region: sys.Handle,
	peer:   sys.Handle,
	loud:   bool, // it can set the volume, of all and of each
	percent: int, // as the user wants this one
	last_us: u64, // when something of it was last played; 0: never
}

// Somebody who records what all play together.
Tap :: struct {
	tap:    ^ipc.Audio_Tap, // nil: a free row
	id:     u32,
	region: sys.Handle,
	peer:   sys.Handle,
}

TAP_SLACK :: ipc.AUDIO_RATE / 25 // our choice: 40 ms, as the card says how far it is only every 21 ms

g_ring: ^ipc.Audio_Ring
g_ring_notify: sys.Handle
g_streams: [ipc.CLIENTS_MOST]Stream
g_taps: [2]Tap
g_volume := 100 // percent

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	messages_read()
	if g_ring == nil {
		ipc.exit("There is no sound card")
	}
	volume_set(g_volume)
	for {
		messages_read()
		wishes_read()
		mix()
		heard_tell()
		ipc.wake_wait()
	}
}

messages_read :: proc "contextless" () {
	for m in ipc.message_pop() {
		#partial switch m.kind {
		case .Connect:
			if m.service == .Speaker {
				g_ring, g_ring_notify = ipc.connect(ipc.Audio_Ring, m), m.peer
				ipc.wake_add(m.arrived)
				continue
			}
			if m.service == .Tap {
				tap_add(m)
				continue
			}
			stream_add(m)
		case .Disconnect:
			for &t in g_taps {
				if t.tap != nil && t.id == m.id {
					ipc.connection_close(t.tap, size_of(ipc.Audio_Tap) / sys.PAGE_BYTES, t.region, t.peer)
					t = {}
				}
			}
			for &s in g_streams {
				if s.stream != nil && s.id == m.id {
					ipc.connection_close(s.stream, size_of(ipc.Audio_Stream) / sys.PAGE_BYTES, s.region, s.peer)
					s = {}
				}
			}
		}
	}
}

stream_add :: proc "contextless" (m: ^ipc.Message) {
	for &s in g_streams {
		if s.stream != nil {
			continue
		}
		stream := ipc.connect(ipc.Audio_Stream, m)
		if stream == nil {
			break
		}
		s = {stream = stream, id = m.id, region = m.region, peer = m.peer, loud = bool(m.writable), percent = 100}
		return
	}
	ipc.connection_drop(m)
}

tap_add :: proc "contextless" (m: ^ipc.Message) {
	for &t in g_taps {
		if t.tap == nil {
			t = {ipc.connect(ipc.Audio_Tap, m), m.id, m.region, m.peer}
			if t.tap != nil {
				return
			}
			break
		}
	}
	ipc.connection_drop(m)
}

// Gives a tap what goes to the card. It follows the last sound without a gap, unless there was silence between them or
// the clock of the card has drifted away.
tap_put :: proc "contextless" (t: ^ipc.Audio_Tap, place: u64, frames: [][2]i32) {
	at, skipped := t.written.count, 0
	if place > at + TAP_SLACK {
		for silent in max(at, place - min(place, ipc.TAP_FRAMES)) ..< place {
			t.frames[silent % ipc.TAP_FRAMES] = {}
		}
		at = place
	} else if at > place + TAP_SLACK {
		skipped = int(min(at - place, u64(len(frames))))
	}
	for frame, i in frames[skipped:] {
		t.frames[(at + u64(i)) % ipc.TAP_FRAMES] = {i16(frame.x), i16(frame.y)}
	}
	intrinsics.atomic_store(&t.written.count, at + u64(len(frames) - skipped))
}

volume_set :: proc "contextless" (percent: int) {
	g_volume = min(percent, 100)
	text: [8]u8
	ipc.status_set(fmt.bprintf(text[:], "%i%%", g_volume))
}

// What those want that can set the volume. Nobody else is listened to.
wishes_read :: proc "contextless" () {
	for &s in g_streams {
		if s.stream == nil {
			continue
		}
		all, one := intrinsics.atomic_exchange(&s.stream.volume, 0), intrinsics.atomic_exchange(&s.stream.wish, 0)
		if !s.loud {
			continue
		}
		if all != 0 {
			volume_set(int(min(all, 101)) - 1)
		}
		if percent := u32(one); percent != 0 {
			for &other in g_streams {
				if other.stream != nil && other.id == u32(one >> 32) {
					other.percent = int(min(percent, 101)) - 1
				}
			}
		}
	}
}

// Tells the same ones which streams there are.
heard_tell :: proc "contextless" () {
	for to in g_streams {
		if to.stream == nil || !to.loud {
			continue
		}
		for &s, i in g_streams {
			row: ipc.Heard
			if s.stream != nil {
				row = {s.id, intrinsics.volatile_load(&s.stream.window), u32(s.percent), s.last_us}
			}
			intrinsics.volatile_store(&to.stream.heard[i], row)
		}
	}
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

		read := s.stream.read.count
		ready := intrinsics.atomic_load(&s.stream.written.count) - read
		if ready > ipc.STREAM_FRAMES { // that cannot be: begin anew from there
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
		s.last_us = ipc.now_us()
		gain := (1 << 16 - i32(min(intrinsics.volatile_load(&s.stream.softer), 1 << 16))) * i32(s.percent) / 100
		for i in 0 ..< count {
			frame := s.stream.frames[(read + u64(i)) % ipc.STREAM_FRAMES]
			sums[i] += {i32(frame.x) * gain >> 16, i32(frame.y) * gain >> 16}
		}
		intrinsics.atomic_store(&s.stream.read.count, read + u64(count))
		sys.event_raise(s.peer)
	}
	if most == 0 {
		return
	}
	for &sum, i in sums[:most] {
		sum = {clamp(sum.x * i32(g_volume) / 100, -0x8000, 0x7FFF), clamp(sum.y * i32(g_volume) / 100, -0x8000, 0x7FFF)}
		g_ring.frames[(written + u64(i)) % ipc.AUDIO_FRAMES] = {i16(sum.x), i16(sum.y)}
	}
	for t in g_taps {
		if t.tap != nil {
			tap_put(t.tap, ipc.tap_place(ipc.now_us()) + waiting, sums[:most])
		}
	}
	intrinsics.atomic_store(&g_ring.written.count, written + u64(most))
	sys.event_raise(g_ring_notify)
}
