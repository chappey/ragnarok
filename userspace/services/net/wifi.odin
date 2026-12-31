package net

import "base:intrinsics"
import "lib:encoding/ini"
import "lib:fmt"
import "lib:ipc"
import "lib:net/wifi"

/*
With a card that has no cable: which networks there are, joining one and staying in it. The card goes where it is told,
lib:net/wifi speaks with the access point, and what is below here only sees Ethernet. [doc:services/04-net#4] (4.18)
*/

NEAR        :: 48 // our choice: access points to know at a time
NEAR_US     :: 60 * SECOND // our choice: how long one counts as there after it was heard
SCAN_US     :: 20 * SECOND // our choice: after that, one that never ended is forgotten
RETRY_S     :: 2 // our choice, doubled up to
RETRY_S_MOST :: 60

Near :: struct {
	network:  wifi.Network,
	heard_us: u64, // 0: a free row
}

Air :: enum u8 {
	Quiet,
	Joining, // the card is on its way to the channel
	Joined, // g_station does the rest
}

g_up: bool // frames can go out: the cable is what it is, or we are in a network
g_station: wifi.Station
g_near: [NEAR]Near

g_wifi: struct {
	starts, scans, losses: u32, // of the card's counts, as far as we have seen
	asking:     ipc.Radio_Op, // which the card has not answered yet
	air:        Air,
	on_air:     bool, // the card has joined, and has to be told to leave
	told:       bool, // the card knows that we are associated
	settled:    bool, // and has said so
	scan_wanted: bool,
	scanning:   u64, // since when, or 0
	scanned:    u64, // when the last one ended
	probed:     bool, // it asked for the network that we want, which may hide its name
	// The network that we want to be in
	wanted:     bool,
	by_user:    bool, // asked for just now, so a failure ends it
	since:      u64, // when that began: only scans after it count
	name:       [wifi.NETWORK_NAME_MOST]u8,
	name_count: int,
	pass:       [64]u8,
	pass_count: int,
	target:     wifi.Network,
	tries:      uint,
	retry_us:   u64,
	problem:    string, // why it did not work the last time
	files:      ipc.Files, // the one file where that is kept
	save_error: ipc.Fs_Error, // of the last time that it was written
	loaded:     bool,
}

// What a card with a cable needs of all this: nothing.
wifi_tick :: proc "contextless" () -> (due: u64) {
	w, r := &g_wifi, &g_card.radio
	if switches := intrinsics.atomic_load(&g_card.switches); switches != g_card.switches_seen { // it waits for us
		link_down()
		g_station = {}
		w.air, w.on_air, w.asking, w.scanning, w.scanned, w.tries, w.retry_us = .Quiet, false, .None, 0, 0, 0, 0
		intrinsics.atomic_store(&g_card.switches_seen, switches)
		g_sending = true
	}
	if !g_card.is_radio {
		g_up = bool(intrinsics.atomic_load(&g_card.is_ready))
		return
	}
	at := now()
	if !w.loaded && w.files.channel != nil {
		w.loaded = true
		if !w.wanted {
			wish_load()
		}
	}
	state := intrinsics.atomic_load(&r.state)
	if state != .Ready || r.starts != w.starts { // the card has forgotten everything
		w.starts, w.scans, w.losses = r.starts, r.scans, r.losses
		link_down()
		g_station = {}
		w.air, w.on_air, w.scanning = .Quiet, false, 0
		if state != .Ready {
			return
		}
	}
	if w.air == .Joined {
		due = wifi.station_tick(&g_station, at)
	}
	if r.scans != w.scans || w.scanning != 0 && at > w.scanning + SCAN_US {
		w.scans, w.scanning, w.scanned = r.scans, 0, at
	}
	if r.losses != w.losses {
		w.losses = r.losses
		if w.air == .Joined {
			wish_failed("The access point fell silent")
		}
	}
	if intrinsics.atomic_load_explicit(&r.answered, .Acquire) != g_card.asked {
		return // it wakes us
	}
	if w.asking != .None {
		answer_take(bool(r.ok), at)
	}
	if w.air == .Joined {
		s := &g_station
		#partial switch s.state {
		case .Failed:
			wish_failed(wifi.problem_text(s.problem))
		case .Associating, .Agreeing, .Connected:
			if s.id != 0 && !w.told {
				w.told = true
				card_ask({op = .Associated, id = s.id})
				return
			}
			if s.state == .Connected && w.settled && !g_up {
				link_up()
			}
		}
	}
	busy := w.air == .Joining || w.air == .Joined && !g_up
	switch {
	case w.scanning != 0:
		return sooner(due, w.scanning + SCAN_US)
	case busy:
	case w.scan_wanted:
		scan_begin(at)
	case w.air == .Joined:
	case !w.wanted:
		if w.on_air {
			w.on_air = false
			card_ask({op = .Leave})
		}
	case at < w.retry_us:
		return sooner(due, w.retry_us)
	case:
		if n := near_find(string(w.name[:w.name_count]), at); n != nil {
			join_begin(n)
		} else if w.scanned <= w.since {
			scan_begin(at)
		} else if !w.probed && (w.by_user || near_hides(at)) {
			if w.on_air { // while it is in a network it only listens
				w.on_air = false
				card_ask({op = .Leave})
				return
			}
			scan_begin(at, string(w.name[:w.name_count]))
			w.probed = true
		} else {
			wish_failed("There is no such network here")
			return sooner(due, w.retry_us if w.wanted else 0)
		}
	}
	return
}

@(private = "file")
card_ask :: proc "contextless" (request: ipc.Radio_Request) {
	g_wifi.asking = request.op
	g_card.request = request
	intrinsics.atomic_store_explicit(&g_card.asked, g_card.asked + 1, .Release)
	g_sending = true // so that it is told
}

@(private = "file")
answer_take :: proc "contextless" (ok: bool, at: u64) {
	w := &g_wifi
	op := w.asking
	w.asking = .None
	#partial switch op {
	case .Scan:
		if !ok {
			w.scanning, w.scanned = 0, at
		}
	case .Join:
		w.on_air = true // also if it stopped half-way
		if w.air != .Joining {
			return // it was called off
		}
		if !ok {
			wish_failed("The card could not go to that network")
			return
		}
		w.air, w.told, w.settled = .Joined, false, false
		seed := [4]u64{random(), random(), random(), random()}
		pass := string(w.pass[:w.pass_count])
		wifi.station_begin(&g_station, g_card.mac, &w.target, pass, transmute([32]u8)seed, at, station_send, nil)
	case .Associated:
		if w.air == .Joined {
			w.settled = ok
			if !ok {
				wish_failed("The card could not stay in that network")
			}
		}
	}
}

@(private = "file")
scan_begin :: proc "contextless" (at: u64, name := "") {
	g_wifi.scan_wanted, g_wifi.scanning, g_wifi.probed = false, at, false
	request := ipc.Radio_Request{op = .Scan}
	request.name_count = u8(copy(request.name[:], name))
	card_ask(request)
}

@(private = "file")
join_begin :: proc "contextless" (n: ^wifi.Network) {
	w := &g_wifi
	w.target, w.air = n^, .Joining
	request := ipc.Radio_Request{
		op             = .Join,
		bssid          = n.bssid,
		channel        = n.channel,
		dtim           = n.dtim,
		interval       = n.interval,
		short_preamble = n.capability & wifi.CAPABILITY_SHORT_PREAMBLE != 0,
		short_slot     = n.capability & wifi.CAPABILITY_SHORT_SLOT != 0,
	}
	for rate in n.rates[:n.rate_count] {
		for our, i in wifi.OUR_RATES {
			if our == rate & 0x7F {
				request.rates |= 1 << uint(i)
				request.rates_basic |= 1 << uint(i) if rate & 0x80 != 0 else 0
			}
		}
	}
	card_ask(request)
}

@(private = "file")
link_up :: proc "contextless" () {
	w := &g_wifi
	network_reset()
	g_up = true
	w.tries, w.problem = 0, ""
	if w.by_user {
		w.by_user = false
		wish_save()
	}
}

@(private = "file")
link_down :: proc "contextless" () {
	if g_up {
		g_up = false
		network_reset()
	}
}

// -- The network that we want --

wish :: proc "contextless" (name, pass: string, by_user: bool) {
	w := &g_wifi
	wish_end()
	w.name, w.pass = {}, {} // whoever compares names looks at all the bytes
	w.name_count, w.pass_count = copy(w.name[:], name), copy(w.pass[:], pass)
	w.wanted, w.by_user, w.since, w.save_error = true, by_user, now(), .None
}

wish_end :: proc "contextless" () {
	w := &g_wifi
	wifi.station_end(&g_station)
	link_down()
	g_station = {}
	w.air, w.wanted, w.by_user, w.problem, w.tries, w.retry_us = .Quiet, false, false, "", 0, 0
}

// What a person has just asked for is not tried again, and we go back to what was kept.
@(private = "file")
wish_failed :: proc "contextless" (problem: string) {
	w := &g_wifi
	link_down()
	g_station = {}
	w.air, w.problem = .Quiet, problem
	if w.by_user {
		w.wanted, w.by_user = false, false
		wish_load()
		w.problem = problem
	}
	w.since = now()
	w.retry_us = w.since + u64(min(RETRY_S << min(w.tries, 5), RETRY_S_MOST)) * SECOND
	w.tries += 1
}

@(private = "file")
wish_load :: proc "contextless" () {
	text: [1024]u8
	f := &g_wifi.files
	if f.channel == nil || ipc.fs_call(f, .Open) != .None {
		return
	}
	count, error := ipc.fs_load(f, text[:])
	if error != .None {
		return
	}
	if name, pass := wish_read(string(text[:count])); name != "" && len(name) <= wifi.NETWORK_NAME_MOST && len(pass) <= 64 {
		wish(name, pass, by_user = false)
	}
}

@(private = "file")
wish_read :: proc "contextless" (text: string) -> (name, pass: string) {
	r := ini.reader(text)
	for section, key, value in ini.next(&r) {
		if section == "network" {
			switch key {
			case "ssid":       name = value
			case "passphrase": pass = value
			}
		}
	}
	return
}

// Any bytes can be a name, but not everything survives as a line of text. That is not kept, and has to be typed again;
// whoever asks to join it says so. If the file cannot be written, wifi_describe tells.
@(private = "file")
wish_save :: proc "contextless" () {
	w := &g_wifi
	name, pass := string(w.name[:w.name_count]), string(w.pass[:w.pass_count])
	buffer: [512]u8
	text := fmt.bprintf(buffer[:], "# The wireless network that the machine connects to when it starts\n[network]\nssid = %s\npassphrase = %s\n", name, pass)
	if read_name, read_pass := wish_read(text); read_name != name || read_pass != pass {
		return
	}
	save: ipc.Save
	w.save_error = .No_Volume if w.files.channel == nil else ipc.save_begin(&save, &w.files, "")
	if w.save_error == .None {
		ipc.save_put(&save, transmute([]u8)text)
		w.save_error = ipc.save_keep(&save)
	}
}

// -- Frames --

// 802.11 in the slot that `frame_begin` said, after what it said is there.
wifi_wrap :: proc "contextless" (slot: []u8, length: int) -> (bytes: int) {
	frame := wifi.station_wrap(&g_station, slot, length)
	return copy(slot, frame) // without encryption it begins a little later
}

@(private = "file")
station_send :: proc "contextless" (_: rawptr, frame: []u8) {
	if slot := slot_free(); slot != nil {
		slot_send(copy(slot, frame))
	}
}

wifi_in :: proc "contextless" (frame: []u8, channel: u8, signal: i8) {
	if n, ok := wifi.beacon_read(frame, channel, signal); ok {
		near_put(&n)
		return
	}
	if g_wifi.air != .Joined {
		return
	}
	if ethernet := wifi.station_receive(&g_station, frame, now()); ethernet != nil && g_up {
		frame_in(ethernet)
	}
}

// -- What is near --

@(private = "file")
near_put :: proc "contextless" (n: ^wifi.Network) {
	if n.name == {} { // as long as the name, or empty: it hides it
		n.name_count = 0
	}
	row := &g_near[0]
	for &other in g_near {
		if other.heard_us != 0 && other.network.bssid == n.bssid {
			row = &other
			break
		}
		if other.heard_us < row.heard_us {
			row = &other
		}
	}
	// Only an answer to who knows the name has it, and only a beacon says when it announces broadcasts.
	if old := &row.network; row.heard_us != 0 && old.bssid == n.bssid {
		if n.name_count == 0 {
			n.name, n.name_count = old.name, old.name_count
		}
		n.dtim = n.dtim if n.dtim != 0 else old.dtim
	}
	row^ = {n^, now()}
}

// Whether something near hides its name. Otherwise we do not tell everybody which network we look for.
@(private = "file")
near_hides :: proc "contextless" (at: u64) -> bool {
	for &row in g_near {
		if row.heard_us != 0 && at <= row.heard_us + NEAR_US && row.network.name_count == 0 {
			return true
		}
	}
	return false
}

// The strongest of that name that we can join, or else one that we cannot. With a passphrase that is also one without
// encryption, however strong it is.
@(private = "file")
near_find :: proc "contextless" (name: string, at: u64) -> (best: ^wifi.Network) {
	is_unfit :: proc "contextless" (n: ^wifi.Network) -> bool {
		return n.security == .Other || n.security == .Open && g_wifi.pass_count > 0
	}
	for &row in g_near {
		n := &row.network
		if row.heard_us == 0 || at > row.heard_us + NEAR_US || wifi.network_name(n) != name {
			continue
		}
		worse, better := is_unfit(n), best == nil || is_unfit(best)
		if best == nil || (n.signal > best.signal if worse == better else better) {
			best = n
		}
	}
	return
}

// -- For whoever may ask --

wifi_describe :: proc "contextless" (out: ^ipc.Wifi) {
	w := &g_wifi
	at := now()
	out^ = {is_scanning = b32(w.scanning != 0 || w.scan_wanted), scans = w.scans, save_error = w.save_error}
	switch intrinsics.atomic_load(&g_card.radio.state) {
	case .None:     out.state = .None if !g_card.is_radio else .Starting
	case .Waiting:  out.state = .No_Firmware
	case .Starting: out.state = .Starting
	case .Blocked:  out.state = .Blocked
	case .Failed:   out.state = .Failed
	case .Ready:    out.state = .Connected if g_up else .Connecting if w.wanted else .Idle
	}
	out.problem_count = u32(copy(out.problem[:], w.problem))
	if w.wanted {
		out.current.name = w.name
		out.current.name_count = u8(w.name_count)
	}
	for &row in g_near {
		n := &row.network
		if row.heard_us == 0 {
			continue
		}
		seen := ipc.Wifi_Network{name = n.name, name_count = n.name_count, channel = n.channel, signal = n.signal, security = ipc.Wifi_Security(n.security)}
		if g_up && n.bssid == w.target.bssid {
			out.current = seen
		} else if at > row.heard_us + NEAR_US {
			continue
		}
		if n.name_count == 0 { // it does not say
			continue
		}
		// One row for each name, the strongest first
		place := int(out.count)
		for other, i in out.networks[:out.count] {
			if other.name == seen.name && other.name_count == seen.name_count {
				place = i
				break
			}
		}
		if place == int(out.count) {
			if place == len(out.networks) {
				continue
			}
			out.count += 1
		} else if out.networks[place].signal >= seen.signal {
			continue
		}
		for place > 0 && out.networks[place - 1].signal < seen.signal {
			out.networks[place] = out.networks[place - 1]
			place -= 1
		}
		out.networks[place] = seen
	}
}

// One of the requests that only a radio has. None of them waits.
wifi_request :: proc "contextless" (c: ^Client, op: ipc.Net_Op) {
	channel := c.channel
	w := &g_wifi
	problem := ""
	if !c.tunes {
		problem = "Only the terminal and the network icon have a say in the wireless network"
	} else if !g_card.is_radio && op != .Wifi {
		problem = "There is no wireless card in use"
	} else {
		#partial switch op {
		case .Wifi:
			// The service has the last word on what is there, so it is made elsewhere.
			@(static) made: ipc.Wifi
			wifi_describe(&made)
			respond(c, .End, copy(channel.data[:], ([^]u8)(&made)[:size_of(made)]))
			return
		case .Wifi_Scan:
			w.scan_wanted = w.scanning == 0
		case .Wifi_Leave:
			wish_end()
		case .Wifi_Join:
			text: [wifi.NETWORK_NAME_MOST + 1 + 64 + 1]u8 // our copy, as the client can still write there
			count := copy(text[:], channel.text[:min(intrinsics.volatile_load(&channel.text_count), ipc.NET_TEXT_BYTES_MOST)])
			at := 0
			name, _ := ipc.word_next(text[:count], &at)
			pass, _ := ipc.word_next(text[:count], &at)
			if name == "" || len(name) > wifi.NETWORK_NAME_MOST || len(pass) > 64 || count == len(text) {
				problem = "That cannot be a network"
				break
			}
			if pass == "" && name == string(w.name[:w.name_count]) { // we know it
				kept := w.pass
				wish(name, string(kept[:w.pass_count]), by_user = true)
			} else {
				wish(name, pass, by_user = true)
			}
		}
	}
	respond(c, .Failed if problem != "" else .End, copy(channel.data[:], problem))
}
