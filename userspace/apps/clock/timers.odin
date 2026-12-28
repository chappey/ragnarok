package clock

import "lib:strconv"
import "lib:system/alarms"

// The stopwatch and the timers, without a window. The caller tells them what time it is, in microseconds.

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

NAME_BYTES :: 32 // our choice

// The usual lengths of the Pomodoro Technique, without its longer break after four rounds
WORK_US  :: 25 * MINUTE
BREAK_US :: 5 * MINUTE

Timer :: struct {
	name:       [NAME_BYTES]u8,
	name_count: int,
	pomodoro:   bool, // work and breaks take turns
	is_break:   bool,
	round:      int, // of work, from 1 on
	state:      Timer_State,
	total_us:   u64,
	rest_us:    u64, // while Paused
	end_us:     u64, // while Running, and after that
}

TIMER_LEAST :: SECOND
TIMER_MOST  :: 24 * 60 * MINUTE // our choice
RING_US     :: alarms.RING_US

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

timer_name :: proc "contextless" (t: ^Timer) -> string {
	return string(t.name[:t.name_count])
}

// What is typed for a timer: a name and how long, as in `Tea 4`, or one of them. False if it is not a time from a
// second to a day. Without a time `us` is 0.
timer_parse :: proc "contextless" (text: string) -> (name: string, us: u64, ok: bool) {
	name = text
	for name != "" && name[0] == ' ' {
		name = name[1:]
	}
	for name != "" && name[len(name) - 1] == ' ' {
		name = name[:len(name) - 1]
	}
	from := len(name)
	for from > 0 && name[from - 1] != ' ' {
		from -= 1
	}
	if time, is_time := duration_parse(name[from:]); is_time {
		us = time
		name = name[:from]
		for name != "" && name[len(name) - 1] == ' ' {
			name = name[:len(name) - 1]
		}
		return name, us, us >= TIMER_LEAST && us <= TIMER_MOST && len(name) <= NAME_BYTES
	}
	return name, 0, name != "" && len(name) <= NAME_BYTES
}

// `4` minutes, `4:30`, `1:02:03`, or numbers with units: `90s`, `5m`, `1h30m`
duration_parse :: proc "contextless" (word: string) -> (us: u64, ok: bool) {
	MOST :: 1_000_000 // more is no time anyway, and nothing overflows
	rest := word
	parts: [3]u64
	count := 0
	for rest != "" {
		number, digits := strconv.read_u64(rest)
		if digits == 0 || number > MOST {
			return 0, false
		}
		rest = rest[digits:]
		if rest == "" || rest[0] == ':' {
			if count == len(parts) || us > 0 || count > 0 && (digits != 2 || number > 59) {
				return 0, false
			}
			parts[count] = number
			count += 1
			if rest == "" {
				break
			}
			if rest = rest[1:]; rest == "" {
				return 0, false
			}
			continue
		}
		unit: u64
		switch rest[0] {
		case 'h': unit = 60 * MINUTE
		case 'm': unit = MINUTE
		case 's': unit = SECOND
		case:     return 0, false
		}
		if count > 0 {
			return 0, false
		}
		us += number * unit
		rest = rest[1:]
	}
	switch count {
	case 1: us = parts[0] * MINUTE
	case 2: us = parts[0] * MINUTE + parts[1] * SECOND
	case 3: us = (parts[0] * 60 + parts[1]) * MINUTE + parts[2] * SECOND
	}
	return us, word != ""
}

pomodoro_make :: proc "contextless" () -> (t: Timer) {
	t = {pomodoro = true, round = 1, total_us = WORK_US}
	t.name_count = copy(t.name[:], "Pomodoro")
	return
}

// The break after the work, or the work after the break. It begins at once.
pomodoro_next :: proc "contextless" (t: ^Timer, now: u64) {
	t.is_break = !t.is_break
	t.round += 0 if t.is_break else 1
	t.total_us = BREAK_US if t.is_break else WORK_US
	t.state, t.end_us = .Running, now + t.total_us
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
