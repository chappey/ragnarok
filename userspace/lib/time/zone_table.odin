#+vet !unused-procedures
package lib_time

import "base:intrinsics"

/*
The time zones of the world by the names that the tz database gives them, such as Europe/Vienna, and what their clocks have
shown since 1970: https://www.iana.org/time-zones. All is in zones.bin, which `odin run meta/gen -- zones <folder>` makes from
the files of the database, and which says its version at its beginning. A zone is the place of its name in the sorted list,
so its number is another one with each new table, and what is kept is the name.

Many zones follow the same rules, so the changes are there once for each set of rules, in the time of the clock that the
rule names. A zone is a list of eras: until when it has had which offset without the saving, and which set. A set may end
with two rules that go on for ever. What governments decide after the table was made is not in it.

Trade-off: before 1970 a zone has the offset of 1970, which can be wrong by hours. The database itself does not vouch for
those times, and they would make the table half as large again.
*/
zone_data := #load("zones.bin") // meta puts a new table here and checks it before it writes that.

Zone_Section :: enum { // as meta writes them, each a multiple of the size of its items
	Name_Starts, // u16: where each name begins in Text, and the end
	Name_Zones, // u16: which zone it is
	Name_Primary, // u16: the name that stands for all names of the same place
	Zone_Starts, // u16: the first era of each zone, and the end
	Eras, // 6 bytes: until when, in seconds since 1970; its offset; its set, or NO_SET
	Offsets, // i32: seconds ahead of UTC
	Set_Starts, // u16: the first change of each set, and the end
	Set_Ends, // u8: its pair in Ends, or NO_SET
	Changes, // u32: the minute since 1970, then whose clock says that (Zone_Clock), then the place in Savings
	Ends, // two rules of 6 bytes: month, first day that it may be, weekday, clock and saving, and the minute of that day
	Savings, // i16: minutes
	Text,
}

ZONE_VERSION :: 8 // bytes at the beginning, "2026f" and zeros

NO_SET      :: 0xFF
MINUTE_BITS :: 26 // enough up to 2097

// Whose clock a rule means
Zone_Clock :: enum u8 {
	Wall, // with the saving until then
	Standard,
	Utc,
}

@(private="file")
section :: proc "contextless" (which: Zone_Section) -> []u8 {
	starts := ([^]u32le)(raw_data(zone_data[ZONE_VERSION:]))
	from := intrinsics.unaligned_load(&starts[int(which)])
	to := intrinsics.unaligned_load(&starts[int(which) + 1])
	return zone_data[from:to]
}

@(private="file")
item :: proc "contextless" ($T: typeid, which: Zone_Section, index: int) -> int {
	bytes := section(which)[index * size_of(T):][:size_of(T)]
	return int(intrinsics.unaligned_load((^T)(raw_data(bytes))))
}

// -- Names --

zone_count :: proc "contextless" () -> int {
	return len(section(.Name_Zones)) / 2
}

// As the database writes it
zone_name :: proc "contextless" (zone: int) -> string {
	return string(section(.Text)[item(u16le, .Name_Starts, zone):item(u16le, .Name_Starts, zone + 1)])
}

// Whatever the case of its letters
zone_find :: proc "contextless" (name: string) -> (zone: int, ok: bool) {
	from, to := 0, zone_count()
	for from < to {
		middle := (from + to) / 2
		order := zone_name_order(zone_name(middle), name)
		if order == 0 {
			return middle, true
		}
		if order < 0 {
			from = middle + 1
		} else {
			to = middle
		}
	}
	return
}

// The name that stands for this one: Europe/Kyiv for Europe/Kiev. Places in two countries are never the same one, though
// their clocks may be.
zone_primary :: proc "contextless" (zone: int) -> int {
	return item(u16le, .Name_Primary, zone)
}

// The order of the list: by letters, small ones as capitals
zone_name_order :: proc "contextless" (a, b: string) -> int {
	for i in 0 ..< min(len(a), len(b)) {
		x, y := a[i], b[i]
		x -= 32 if x >= 'a' && x <= 'z' else 0
		y -= 32 if y >= 'a' && y <= 'z' else 0
		if x != y {
			return int(x) - int(y)
		}
	}
	return len(a) - len(b)
}

// -- What its clocks show --

@(private="file")
Era :: struct {
	from, until: i64,
	offset:      i64, // without the saving
	set:         int,
}

@(private="file")
era_at :: proc "contextless" (zone: int, at: i64) -> (e: Era) {
	z := item(u16le, .Name_Zones, zone)
	from, to := item(u16le, .Zone_Starts, z), item(u16le, .Zone_Starts, z + 1)
	eras := section(.Eras)
	for i in from ..< to {
		row := eras[i * 6:][:6]
		e.from = e.until
		e.until = i64(intrinsics.unaligned_load((^u32le)(raw_data(row)))) if i < to - 1 else max(i64)
		e.offset, e.set = i64(item(i32le, .Offsets, int(row[4]))), int(row[5])
		if at < e.until {
			break
		}
	}
	return
}

// When a change of a set was in an era, and the saving in seconds from then on. With `before`, which is that until then.
@(private="file")
change_at :: proc "contextless" (e: Era, index, first: int) -> (at, saving: i64) {
	change := u32(item(u32le, .Changes, index))
	saving = i64(item(i16le, .Savings, int(change >> (MINUTE_BITS + 2)))) * 60
	before: i64
	if index > first {
		before = i64(item(i16le, .Savings, item(u32le, .Changes, index - 1) >> (MINUTE_BITS + 2))) * 60
	}
	return clock_utc(i64(change & (1 << MINUTE_BITS - 1)) * 60, Zone_Clock(change >> MINUTE_BITS & 3), e.offset, before), saving
}

@(private="file")
clock_utc :: proc "contextless" (at: i64, clock: Zone_Clock, offset, saving: i64) -> i64 {
	switch clock {
	case .Wall:     return at - offset - saving
	case .Standard: return at - offset
	case .Utc:
	}
	return at
}

// When one of the two rules that go on for ever applies in a year, and the saving from then on
@(private="file")
end_at :: proc "contextless" (e: Era, pair, index: int, year: u32) -> (at, saving: i64) {
	rows := section(.Ends)[pair * 12:][:12]
	row, other := rows[index * 6:][:6], rows[(1 - index) * 6:][:6]
	saving = i64(item(i16le, .Savings, int(row[3] >> 2))) * 60
	before := i64(item(i16le, .Savings, int(other[3] >> 2))) * 60
	month, day := u32(row[0]), u32(row[1])
	at = unix_from_date(year, month, day) + i64((u32(row[2]) + 7 - weekday(year, month, day)) % 7) * DAY
	at += i64(intrinsics.unaligned_load((^i16le)(raw_data(row[4:])))) * 60
	return clock_utc(at, Zone_Clock(row[3] & 3), e.offset, before), saving
}

// The last change up to a time and the first one after it, as the rules have them, and the saving in between.
@(private="file")
changes_around :: proc "contextless" (e: Era, at: i64) -> (last, next, saving: i64) {
	last, next = e.from, e.until
	if e.set == NO_SET {
		return
	}
	first, end := item(u16le, .Set_Starts, e.set), item(u16le, .Set_Starts, e.set + 1)
	from, to := first, end
	for from < to { // the first change that is later
		middle := (from + to) / 2
		if t, _ := change_at(e, middle, first); t <= at {
			from = middle + 1
		} else {
			to = middle
		}
	}
	since := min(i64)
	if from > first {
		since, saving = change_at(e, from - 1, first)
	}
	if from < end {
		t, _ := change_at(e, from, first)
		next = min(next, t)
	} else if pair := int(section(.Set_Ends)[e.set]); pair != NO_SET {
		year := year_of(at)
		for y in year - 1 ..= year + 1 {
			for i in 0 ..< 2 {
				t, s := end_at(e, pair, i, y)
				if t > at {
					next = min(next, t)
				} else if t > since {
					since, saving = t, s
				}
			}
		}
	}
	return max(last, since), next, saving
}

@(private="file")
year_of :: proc "contextless" (at: i64) -> u32 { // from 1970 on
	year := u32(1970 + at / DAY * 400 / 146097) // the days of 400 years: at most one too late or too early
	for unix_from_date(year, 1, 1) > at {
		year -= 1
	}
	for unix_from_date(year + 1, 1, 1) <= at {
		year += 1
	}
	return year
}

// Seconds that the clocks of a zone are ahead of UTC at a time
zone_offset :: proc "contextless" (zone: int, unix: i64) -> i64 {
	at := clamp(unix, 0, TIME_MOST)
	e := era_at(zone, at)
	_, _, saving := changes_around(e, at)
	return e.offset + saving
}

@(private="file") TIME_MOST :: 1 << 44 // half a million years: later times are as this one

// The first time after another at which the clocks of a zone are changed. A new rule that shows the same time is none.
zone_next :: proc "contextless" (zone: int, unix: i64) -> (at: i64, ok: bool) {
	at = max(unix, 0)
	for at < TIME_MOST {
		e := era_at(zone, at)
		_, at, _ = changes_around(e, at)
		if at < TIME_MOST && zone_offset(zone, at) != zone_offset(zone, at - 1) {
			return at, true
		}
	}
	return 0, false
}

// The last time before another. There is none up to 1970.
zone_previous :: proc "contextless" (zone: int, unix: i64) -> (at: i64, ok: bool) {
	at = min(unix, TIME_MOST)
	for at > 1 {
		e := era_at(zone, at - 1)
		at, _, _ = changes_around(e, at - 1)
		if at > 0 && zone_offset(zone, at) != zone_offset(zone, at - 1) {
			return at, true
		}
	}
	return 0, false
}

// When the clocks of a zone show a time. When they go back it is there twice, and when they go forward it is left out:
// then `first` and `last` are the times by the offsets after and before that, and it is between them that the clocks change.
Zone_Times :: struct {
	count:       int, // 0, 1 or 2
	first, last: i64,
	change:      i64, // when they went forward, if there is no such time
}

// `local` is the time that they show, as if it were in UTC.
zone_when :: proc "contextless" (zone: int, local: i64) -> (w: Zone_Times) {
	FAR :: 16 * 3600 // more than any offset
	at := local - FAR
	from, offset := min(i64), zone_offset(zone, at)
	for {
		next, changes := zone_next(zone, at)
		t := local - offset
		if t >= from && (!changes || t < next) {
			w.first = t if w.count == 0 else w.first
			w.last = t
			w.count += 1
		}
		if !changes || next > local + FAR {
			return
		}
		before := offset
		offset = zone_offset(zone, next)
		if w.count == 0 && t >= next && local - offset < next {
			w.first, w.last, w.change = local - offset, local - before, next
		}
		at, from = next, next
	}
}
