package settings

import "base:intrinsics"
import "lib:ipc"
import "lib:math"
import "lib:strconv"
import "lib:sys"
import "lib:ui/app"

// What is not in the file: sound, and what the network and the kernel tell.

g_telemetry: ^ipc.Telemetry
g_desktop: ^ipc.Desktop
g_volume: int // percent, as wished or as last told
g_volume_loud := 100 // before it was muted
g_volume_told: ipc.Name
g_net: struct {
	text:    [1024]u8, // what the service said last
	count:   int,
	coming:  [1024]u8, // the next one
	come:    int,
	asked:   bool, // and no response yet
	next_us: u64, // when we ask again
}

machine_open :: proc "contextless" () {
	g_telemetry, g_desktop = ipc.telemetry_map(), ipc.desktop_map()
	volume_look()
}

// Takes over what the sound service has, as somebody else may have set it.
volume_look :: proc "contextless" () {
	told := ipc.g_start.audio_status
	if told != g_volume_told {
		g_volume_told = told
		percent, _ := strconv.read_u64(ipc.name_text(&told))
		g_volume = int(min(percent, 100))
	}
}

volume_wish :: proc "contextless" (percent: int) {
	g_volume = clamp(percent, 0, 100)
	if app.g_sound != nil {
		intrinsics.atomic_store(&app.g_sound.volume, u32(g_volume) + 1)
		sys.event_raise(app.g_sound_peer)
	}
}

mute_toggle :: proc "contextless" () {
	if g_volume > 0 {
		g_volume_loud = g_volume
		volume_wish(0)
	} else {
		volume_wish(g_volume_loud)
	}
}

CHIME_HZ     :: 440
CHIME_FRAMES :: ipc.AUDIO_RATE * 2 / 5 // our choice, as is how loud it is
CHIME_LOUD   :: 9000

chime_play :: proc "contextless" () {
	if app.g_sound == nil {
		return
	}
	@(static) frames: [CHIME_FRAMES]ipc.Frame
	for &frame, i in frames {
		rise := min(f32(i) / (ipc.AUDIO_RATE / 200), 1) // 5 ms, as a step would click
		fall := f32(CHIME_FRAMES - i) / CHIME_FRAMES
		turn := f32(i * CHIME_HZ % ipc.AUDIO_RATE) / ipc.AUDIO_RATE
		frame = i16(CHIME_LOUD * rise * fall * fall * math.sin(turn * math.TAU))
	}
	ipc.audio_take_back(app.g_sound)
	ipc.audio_write(app.g_sound, app.g_sound_peer, frames[:])
}

// Asks the network service how it is, every few seconds while that is on show. True if there is something new.
net_look :: proc "contextless" (now: u64) -> bool {
	c, n := app.g_net, &g_net
	if c == nil {
		return false
	}
	if !n.asked {
		if now >= n.next_us && (section() == .About || section() == .Time || section() == .Network) {
			n.asked, n.come, n.next_us = true, 0, now + (2 if section() == .Network else 5) * SECOND
			net_ask(.Status)
		}
		return false
	}
	if intrinsics.atomic_load(&c.turn) != .Responded {
		return false
	}
	n.come += copy(n.coming[n.come:], c.data[:min(c.data_count, ipc.NET_DATA_BYTES)])
	if c.response == .Note || c.response == .Body {
		net_ask(.More)
		return false
	}
	c.turn = .Idle
	n.asked, n.text, n.count = false, n.coming, n.come
	return true
}

net_ask :: proc "contextless" (op: ipc.Net_Op) {
	app.g_net.op = op
	intrinsics.atomic_store(&app.g_net.turn, .Requested)
	sys.event_raise(app.g_net_peer)
}

// The next line of what the network said: its title, which is empty if it goes on with the one above, and the rest.
net_line :: proc "contextless" (at: ^int) -> (title, text: string, ok: bool) {
	TITLE :: 9 // characters, as the service writes them
	line := string(g_net.text[at^:g_net.count])
	for i in 0 ..< len(line) {
		if line[i] == '\n' {
			line = line[:i]
			break
		}
	}
	if line == "" {
		return
	}
	at^ = min(at^ + len(line) + 1, g_net.count)
	first := 0
	for first < min(TITLE, len(line)) && line[first] == ' ' {
		first += 1
	}
	end := first
	for end < min(TITLE, len(line)) && line[end] != ' ' {
		end += 1
	}
	return line[first:end], line[min(TITLE, len(line)):], true
}
