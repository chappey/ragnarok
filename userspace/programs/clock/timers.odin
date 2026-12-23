package clock

// The stopwatch and the timer, without a window. The caller tells them what time it is, in microseconds.

SECOND    :: u64(1_000_000)
MINUTE    :: 60 * SECOND
HUNDREDTH :: SECOND / 100

LAPS_MOST :: 999 // our choice

Stopwatch :: struct {
	runs:      bool,
	from_us:   u64, // since then
	before_us: u64, // what it had counted by then
	laps:      [LAPS_MOST]u64, // what it showed at the end of each, in whole hundredths, so that they add up
	lap_count: int,
}

stopwatch_time :: proc "contextless" (s: ^Stopwatch, now: u64) -> u64 {
	return s.before_us + (now - min(s.from_us, now) if s.runs else 0)
}

stopwatch_toggle :: proc "contextless" (s: ^Stopwatch, now: u64) {
	s.before_us, s.from_us, s.runs = stopwatch_time(s, now), now, !s.runs
}

// Only while it runs, and while there is room.
stopwatch_lap :: proc "contextless" (s: ^Stopwatch, now: u64) {
	if s.runs && s.lap_count < LAPS_MOST {
		time := stopwatch_time(s, now)
		s.laps[s.lap_count] = time - time % HUNDREDTH
		s.lap_count += 1
	}
}

lap_time :: proc "contextless" (s: ^Stopwatch, lap: int) -> u64 {
	return s.laps[lap] - (s.laps[lap - 1] if lap > 0 else 0)
}

Timer_State :: enum {
	Ready,
	Running,
	Paused,
	Ringing,
	Over, // it has rung, and nobody came
}

Timer :: struct {
	state:    Timer_State,
	total_us: u64,
	rest_us:  u64, // while Paused
	end_us:   u64, // while Running, and after that
}

TIMER_LEAST :: SECOND
TIMER_MOST  :: 24 * 60 * MINUTE // our choice
RING_US     :: MINUTE // our choice

timer_rest :: proc "contextless" (t: ^Timer, now: u64) -> u64 {
	switch t.state {
	case .Ready:          return t.total_us
	case .Running:        return t.end_us - min(now, t.end_us)
	case .Paused:         return t.rest_us
	case .Ringing, .Over:
	}
	return 0
}

timer_toggle :: proc "contextless" (t: ^Timer, now: u64) {
	switch t.state {
	case .Ready, .Over: t.state, t.end_us = .Running, now + t.total_us
	case .Paused:       t.state, t.end_us = .Running, now + t.rest_us
	case .Running:      t.rest_us, t.state = timer_rest(t, now), .Paused
	case .Ringing:      t.state = .Ready
	}
}

// Adds to what is left, also while it runs. A step that would leave nothing, or too much, is not made.
timer_change :: proc "contextless" (t: ^Timer, now: u64, by: i64) {
	if t.state == .Ringing || t.state == .Over {
		t.state = .Ready
	}
	total, rest := i64(t.total_us) + by, i64(timer_rest(t, now)) + by
	if rest < i64(TIMER_LEAST) || total > i64(TIMER_MOST) {
		return
	}
	t.total_us, t.rest_us, t.end_us = u64(total), u64(rest), now + u64(rest)
}

// True if it has begun or ceased to ring.
timer_look :: proc "contextless" (t: ^Timer, now: u64) -> bool {
	#partial switch t.state {
	case .Running:
		if now >= t.end_us {
			t.state = .Ringing
			return true
		}
	case .Ringing:
		if now >= t.end_us + RING_US {
			t.state = .Over
			return true
		}
	}
	return false
}

// The seconds that are shown: the last one stays until it is over.
seconds_left :: proc "contextless" (rest: u64) -> u64 {
	return (rest + SECOND - 1) / SECOND
}
