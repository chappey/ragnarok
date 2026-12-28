#+private
// What the service asks of the card: listening, joining and leaving. Everything is one station in one network, with
// number 0 for whatever the firmware wants a number for. Drivers 16.4
package iwm

import "base:intrinsics"
import "kernel:arch"
import "kernel:card"

request :: proc "contextless" (r: ^card.Radio_Request) -> bool {
	if g.radio.state != .Ready || g.is_dead {
		return false
	}
	switch r.op {
	case .None:
	case .Scan:       return scan(r.name[:min(int(r.name_count), len(r.name))])
	case .Join:       return join(r^)
	case .Associated: return associated(r.id)
	case .Leave:      return leave()
	}
	return false
}

// -- Listening --

SCAN_US_MOST :: 15_000_000 // our choice: twice what all channels need

// With a name it also asks for that network on every channel where the rules allow it, as one that hides its name only
// answers to that. Not while we are in a network.
scan :: proc "contextless" (name: []u8) -> bool {
	@(static) s: Scan_Command // too large for the stack
	if g.scan_until_us != 0 {
		return false
	}
	HIGH :: 2
	s = {
		priority      = HIGH,
		priority_too  = HIGH,
		general       = SCAN_GENERAL | SCAN_PASSIVE,
		dwell         = {10, 110, 44},
		networks      = {2, 10},
		budget        = 300,
		channel_count = u8(g.channel_count),
	}
	if g.is_joined { // it goes on in between
		s.away[0], s.home[0] = 120, 120
	}
	for channel, i in g.channels[:g.channel_count] {
		s.channels[i] = {channel = channel, times = 1}
	}
	if len(name) > 0 && !g.is_joined {
		s.general, s.budget = SCAN_GENERAL | SCAN_PROBES, 100
		for &channel in s.channels[:g.channel_count] {
			channel.flags = 1 << 0 // the first name
		}
		s.names[0].count = u8(len(name))
		copy(s.names[0].bytes[:], name)
		probe_fill(&s.probe)
	}
	s.plans[0].times = 1
	command_send(SCAN, &s) or_return
	g.scan_until_us = arch.tsc_us() + SCAN_US_MOST
	return true
}

// The elements are those that lib:net/wifi reads in the frames of others. The firmware writes the channel into its element.
probe_fill :: proc "contextless" (p: ^Scan_Probe) {
	PROBE_REQUEST      :: 0x40
	ELEMENT_NAME       :: 0
	ELEMENT_RATES      :: 1
	ELEMENT_CHANNEL    :: 3
	ELEMENT_RATES_MORE :: 50
	Head :: struct #packed {
		control, duration: u16,
		to, from, bssid:   [6]u8,
		sequence:          u16,
		name:              [2]u8,
	}
	#assert(size_of(Head) == FRAME_HEAD_BYTES + 2)
	(^Head)(&p.frame)^ = {control = PROBE_REQUEST, to = 0xFF, from = g.mac, bssid = 0xFF, name = {ELEMENT_NAME, 0}}
	low := [?]u8{ // in 500 kbit/s
		ELEMENT_RATES, 8, 2, 4, 11, 22, 12, 18, 24, 36,
		ELEMENT_RATES_MORE, 4, 48, 72, 96, 108,
		ELEMENT_CHANNEL, 1, 0,
	}
	high := [?]u8{ELEMENT_RATES, 8, 12, 18, 24, 36, 48, 72, 96, 108}
	at := size_of(Head)
	p.head = {0, u16(at)}
	p.bands[0] = {u16(at), len(low)}
	at += copy(p.frame[at:], low[:])
	p.bands[1] = {u16(at), len(high)}
	at += copy(p.frame[at:], high[:])
	p.common = {u16(at), 0}
}

scan_ended :: proc "contextless" () {
	g.scan_is_over = true
	if g.scan_until_us != 0 {
		g.scan_until_us = 0
		intrinsics.atomic_add(&g.radio.scans, 1)
	}
}

scan_stop :: proc "contextless" () {
	if g.scan_until_us != 0 {
		g.scan_is_over = false
		nothing: [2]u32
		// It says that the scan has ended, which must not be taken for the end of the next one.
		if !command_send(SCAN_ABORT, &nothing) || !wait(&g.scan_is_over, 500) {
			scan_ended()
		}
	}
}

// -- In a network --

phy_context :: proc "contextless" (id: u32, action: u32, channel: u8) -> bool {
	c := Phy_Context{
		id             = id,
		action         = action,
		band           = 1 if channel <= 14 else 0,
		channel        = channel,
		send_chains    = g.antennas.send,
		receive_chains = g.antennas.receive << 1 | RECEIVE_CHAINS_ONE,
	}
	return command_send(PHY_CONTEXT, &c)
}

join :: proc "contextless" (r: card.Radio_Request) -> bool {
	r := r
	r.rates &= 1 << RATES - 1
	r.rates_basic &= r.rates
	if r.channel > 14 {
		r.rates &= ~u16(1 << RATES_B - 1)
		r.rates_basic &= r.rates
	}
	is_ours := false
	for channel in g.channels[:g.channel_count] {
		is_ours ||= channel == r.channel
	}
	if !is_ours || r.rates == 0 || r.bssid[0] & 1 != 0 || r.interval == 0 {
		return false
	}
	if r.rates_basic == 0 {
		r.rates_basic = 1 << uint(rate_lowest(r.rates))
	}
	scan_stop()
	leave() or_return
	g.join = r
	g.beacon = {}
	rate_init()

	phy_context(0, ACTION_MODIFY, r.channel) or_return
	rate_table_send() // it may be too early for the firmware, and comes again later
	if g.is_dead {
		return false
	}
	mac_context(ACTION_ADD) or_return
	g.has_mac = true
	binding(ACTION_ADD) or_return
	g.has_binding = true
	station(false) or_return
	g.has_station = true

	// Without it the card would not stay on the channel until we are associated.
	JOIN_UNITS :: 900 // our choice: enough for asking three times
	t := Time_Event{action = ACTION_ADD, delay_most = u32(r.interval) / 2, interval = 1, duration = JOIN_UNITS, repeat = 1, policy = TIME_EVENT_NOW}
	response := command(TIME_EVENT, ([^]u8)(&t)[:size_of(t)]) or_return
	if len(response) < size_of(Time_Event_Response) {
		return false
	}
	a := (^Time_Event_Response)(raw_data(response))^
	if a.status != 0 {
		return false
	}
	g.time_event, g.has_time_event = a.unique, true
	g.is_joined = true
	return true
}

associated :: proc "contextless" (id: u16) -> bool {
	if !g.is_joined || id == 0 || id > 2007 { // IEEE 802.11-2020, 9.4.1.8
		return false
	}
	// The firmware has to know when the beacons come, and we may have been quicker than the first one.
	for end := arch.tsc_us() + 4 * u64(g.join.interval) * 1024; g.beacon.dtim == 0; {
		none := false
		wait(&none, 10)
		if g.is_dead || arch.tsc_us() > end {
			return false
		}
	}
	g.join.id = id
	station(true) or_return
	mac_context(ACTION_MODIFY) or_return
	smart_fifo(SMART_FIFO_FULL) or_return
	groups := Multicast_Filter{own = 1, all = 1, bssid = g.join.bssid}
	command_send(MULTICAST_FILTER, &groups) or_return
	device_power() or_return

	// The card sends something now and then, so that the access point does not forget us.
	units := 3 * u32(max(g.join.dtim, 1)) * u32(g.join.interval)
	power := Mac_Power{flags = 1, keep_alive = u16(max((units + 999) / 1000, 25))}
	command_send(MAC_POWER, &power) or_return

	quota_send(QUOTA_ALL) or_return
	rate_table_send() or_return
	write(LED, LED_ON)
	g.link = true
	return true
}

quota_send :: proc "contextless" (ours: u32) -> bool {
	quota: Time_Quota
	for &b in quota.bindings {
		b.id = NONE
	}
	quota.bindings[0] = {quota = ours}
	return command_send(TIME_QUOTA, &quota)
}

leave :: proc "contextless" () -> bool {
	g.link = false
	write(LED, LED_OFF)
	if g.join.id != 0 {
		smart_fifo(SMART_FIFO_OFF) or_return
		quota_send(0) or_return
		g.join.id = 0
		mac_context(ACTION_MODIFY) or_return
	}
	if g.has_time_event {
		t := Time_Event{action = ACTION_REMOVE, id = g.time_event}
		command_send(TIME_EVENT, &t) or_return
		g.has_time_event = false
	}
	if g.has_station {
		drain(true) or_return
		Flush :: struct #packed {
			station: u32,
			kinds:   u16,
			_:       u16,
		}
		f := Flush{station = OUR_STATION, kinds = 0xFFFF}
		command_send(FRAMES_FLUSH, &f) or_return
		if !frames_wait() {
			g.is_dead = true
			return false
		}
		drain(false) or_return
		remove := u32(OUR_STATION)
		command_send(STATION_REMOVE, &remove) or_return
		g.has_station = false
	}
	g.is_joined = false
	if g.has_binding {
		binding(ACTION_REMOVE) or_return
		g.has_binding = false
	}
	if g.has_mac {
		mac_context(ACTION_REMOVE) or_return
		g.has_mac = false
		phy_context(0, ACTION_MODIFY, g.channels[0]) or_return // any that is not in use
	}
	g.join = {}
	return true
}

// Until all that was given to the card has been sent or given up.
frames_wait :: proc "contextless" () -> bool {
	end := arch.tsc_us() + 2_000_000
	for g.frame_done != g.frame_at {
		if g.is_dead || arch.tsc_us() > end {
			return false
		}
		none := false
		wait(&none, 10)
	}
	return true
}

mac_context :: proc "contextless" (action: u32) -> bool {
	j := &g.join
	b, ofdm := ack_rates(j.rates_basic)
	m := Mac_Context{
		action         = action,
		type           = MAC_TYPE_STATION,
		ours           = g.mac,
		bssid          = j.bssid,
		rates_b        = b if j.channel <= 14 else 1,
		rates_g        = ofdm,
		short_preamble = MAC_SHORT_PREAMBLE if j.short_preamble else 0,
		short_slot     = MAC_SHORT_SLOT if j.short_slot else 0,
		filter         = FILTER_MULTICAST,
		// What is usual where the access point says nothing. IEEE 802.11-2020, 9.4.2.28; background goes first here
		edca = {
			0 = {15, 1023, 7, 1 << 0, 0},
			1 = {15, 1023, 3, 1 << 1, 0},
			2 = {7, 15, 2, 1 << 2, 94 * 32},
			3 = {3, 7, 2, 1 << 3, 47 * 32},
		},
	}
	if j.id == 0 || g.beacon.dtim == 0 {
		m.filter |= FILTER_BEACONS
	} else {
		// When the next beacon comes that announces what is for everybody
		ahead := u32(g.beacon.before) * u32(j.interval) * 1024
		m.is_member = 1
		m.beacon_time = g.beacon.time
		m.dtim_time = g.beacon.time + ahead
		m.dtim_clock = g.beacon.clock + u64(ahead)
		m.interval = u32(j.interval)
		m.interval_inverse = 0xFFFF_FFFF / m.interval
		m.dtim_interval = m.interval * u32(g.beacon.dtim)
		m.dtim_inverse = 0xFFFF_FFFF / m.dtim_interval
		m.listen = 10
		m.member_id = u32(j.id)
	}
	return command_send(MAC_CONTEXT, &m)
}

binding :: proc "contextless" (action: u32) -> bool {
	b := Binding{action = action, macs = {0, NONE, NONE}}
	status, ok := command_status(BINDING, &b)
	return ok && status == 0
}

station :: proc "contextless" (is_change: bool) -> bool {
	s := Station_Command{
		station        = OUR_STATION,
		type           = STATION_TYPE_LINK,
		aggregates_off = 0xFFFF,
		flags_mask     = STATION_WIDTHS,
		queues         = 1 << QUEUE_FRAMES,
	}
	if is_change {
		s.is_change, s.changes = 1, STATION_CHANGES
	} else {
		s.address = g.join.bssid
	}
	return station_send(&s)
}

drain :: proc "contextless" (on: bool) -> bool {
	s := Station_Command{is_change = 1, station = OUR_STATION, flags = STATION_DRAIN if on else 0, flags_mask = STATION_DRAIN}
	return station_send(&s)
}

station_send :: proc "contextless" (s: ^Station_Command) -> bool {
	status, ok := command_status(STATION_ADD, s)
	return ok && status & 0xFF == STATION_OK
}

// The card wakes us for received frames sooner or later, by what is going on.
smart_fifo :: proc "contextless" (state: u32) -> bool {
	s := Smart_Fifo{state = state, marks = {4096, 8192 if state == SMART_FIFO_OFF else 4096}}
	for i in 0 ..< len(s.full) {
		s.long_delay[i] = 1_000_000
		s.full[i] = {400, 160} if state == SMART_FIFO_OFF else {2016, 320}
	}
	if state == SMART_FIFO_FULL {
		s.full[2] = {10_016, 2016} // for groups
	}
	return command_send(SMART_FIFO, &s)
}

device_power :: proc "contextless" () -> bool {
	flags := u32(1) // it may save power
	return command_send(DEVICE_POWER, &flags)
}

// -- Beacons of our network --

Beacon :: struct {
	time:   u32, // by the card's clock
	clock:  u64, // by the network's
	dtim:   u8, // as in a request
	before: u8, // how many beacons come before the next one of those
}

beacon_update :: proc "contextless" (frame: []u8) {
	// IEEE 802.11-2020, 9.2.4.1 and 9.3.3.2: a timestamp, an interval, capabilities and then elements
	BEACON   :: 0x80
	ELEMENTS :: FRAME_HEAD_BYTES + 8 + 2 + 2
	ELEMENT_TIM :: 5 // 9.4.2.5
	if frame[0] != BEACON || !g.is_joined || (^[6]u8)(&frame[16])^ != g.join.bssid || len(frame) < ELEMENTS {
		return
	}
	for rest := frame[ELEMENTS:]; len(rest) >= 2; {
		bytes := 2 + int(intrinsics.volatile_load(&rest[1])) // once, as the card can still write here
		if bytes > len(rest) {
			return
		}
		if rest[0] == ELEMENT_TIM && bytes >= 4 {
			g.beacon = {g.phy_info.time, intrinsics.unaligned_load((^u64)(&frame[FRAME_HEAD_BYTES])), rest[3], rest[2]}
			return
		}
		rest = rest[bytes:]
	}
}

BEACONS_MISSED_MOST :: 20 // our choice: two seconds

beacons_missed :: proc "contextless" (count: u32) {
	if g.link && count > BEACONS_MISSED_MOST {
		g.link = false
		intrinsics.atomic_add(&g.radio.losses, 1)
	}
}

// -- Rates --

rate_lowest :: proc "contextless" (rates: u16) -> int {
	return int(intrinsics.count_trailing_zeros(rates | 1 << RATES)) % RATES
}

rate_code :: proc "contextless" (rate: int) -> u32 {
	return u32(RATE_CODES[rate]) | u32(1) << (RATE_ANTENNAS + intrinsics.count_trailing_zeros(g.antennas.send)) | (RATE_IS_B if rate < RATES_B else 0)
}

// Acknowledgements go out at a rate that every member must have, or at one that every such radio has: 1 Mbit/s with
// all below the lowest of those, and 6, 12 and 24 Mbit/s. IEEE 802.11-2020, 10.6.6.5
ack_rates :: proc "contextless" (basic: u16) -> (b, ofdm: u32) {
	OFDM_ALWAYS :: [?]uint{0, 2, 4}
	b = u32(basic) & (1 << RATES_B - 1)
	if b != 0 {
		b |= 1 << intrinsics.count_trailing_zeros(b) - 1
	}
	b |= 1
	ofdm = u32(basic) >> RATES_B
	lowest := intrinsics.count_trailing_zeros(ofdm) if ofdm != 0 else 0
	for rate in OFDM_ALWAYS {
		if u32(rate) < lowest || rate == 0 {
			ofdm |= 1 << rate
		}
	}
	return
}

RATE_WINDOW :: 32 // our choice: frames to judge a rate by

Rate :: struct {
	now:              int,
	frames, failures: int,
	good:             int, // windows in a row
	is_new:           bool, // the card does not know yet
}

// Begins in the middle: most rooms allow it, and it is quickly left.
rate_init :: proc "contextless" () {
	BEGIN :: 8 // 24 Mbit/s
	g.rate = {now = rate_lowest(g.join.rates)}
	for rate in 0 ..= BEGIN {
		if g.join.rates & (1 << uint(rate)) != 0 {
			g.rate.now = rate
		}
	}
}

// One step down if every third frame needed another try, and one step up after a while with hardly any.
rate_update :: proc "contextless" (failures: int, is_ok: bool) {
	r := &g.rate
	r.frames += 1
	r.failures += min(failures, 2) if is_ok else 2
	if r.frames < RATE_WINDOW {
		return
	}
	step := 0
	switch {
	case r.failures > r.frames / 3:
		step, r.good = -1, 0
	case r.failures < r.frames / 10:
		r.good += 1
		if r.good >= 2 {
			step, r.good = 1, 0
		}
	case:
		r.good = 0
	}
	r.frames, r.failures = 0, 0
	if step == 0 {
		return
	}
	for rate := r.now + step; rate >= 0 && rate < RATES; rate += step {
		if g.join.rates & (1 << uint(rate)) != 0 {
			r.now, r.is_new = rate, true
			break
		}
	}
}

// The card tries these one after another: from the present rate down to the slowest.
rate_table_send :: proc "contextless" () -> bool {
	t := Rate_Table{station = OUR_STATION, antenna_one = u8(1 << intrinsics.count_trailing_zeros(g.antennas.send)), antennas_two = u8(g.antennas.send), aggregate_us = 4000, aggregate_tries = 3, aggregate_most = 63}
	rate := g.rate.now
	for &r in t.rates {
		r = rate_code(rate)
		for lower := rate - 1; lower >= 0; lower -= 1 {
			if g.join.rates & (1 << uint(lower)) != 0 {
				rate = lower
				break
			}
		}
	}
	g.rate.is_new = false
	return command_send(RATE_TABLE, &t)
}
