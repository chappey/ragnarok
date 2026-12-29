#+vet !unused-procedures
package lib_time

import "base:intrinsics"

/*
The world's time zones, from the tz database: https://www.iana.org/time-zones. Zones have the database's names,
such as Europe/Vienna. `odin run meta/gen -- zones <folder>` generates zones.bin from the database's files.

A zone number is the index of its name in the sorted list. It changes with each new table, so store the name instead.

A zone is a list of eras. Each era has an end, a standard offset from UTC, and a set of daylight saving rules, which many
zones share. A set lists its past changes one by one, and may end with two rules that repeat every year. "Saving" below is
what daylight saving time adds to the standard offset.

The first era of most zones is local mean time, whose offset is not in whole minutes. Trade-off: the database vouches for
times since 1970 only. Zones that agree since then may share a row, and with it the earlier times of one of them.
*/
zone_data := #load("zones.bin") // a variable, so that meta can check a new table with this code before writing the file

// The arrays in zones.bin, in this order. A "Starts" array has one more item than there are rows: the end of the last one.
Zone_Section :: enum {
	Name_Starts, // u16: where each name begins in Text
	Name_Zones, // u16: the row of each name in Zone_Starts
	Name_Primary, // u16: the main name of the same place, see zone_primary
	Zone_Starts, // u16: the first era of each zone
	Eras, // i64: from the low bits up, 8 bits of set or NO_SET, OFFSET_BITS of signed seconds ahead of UTC, the end in Unix time
	Set_Starts, // u16: the first change of each set
	Set_Ends, // u8: the set's pair of rules in Ends, or NO_SET
	Changes, // u32: from the low bits up, MINUTE_BITS of minutes since CHANGES_FROM, an index in Kinds
	Ends, // pairs of rules, 6 bytes each: month, earliest day, weekday, index in Kinds, and i16 minute of the day
	Kinds, // i16: from the low bits up, 2 bits of Zone_Clock, the saving in minutes
	Text,
}

ZONE_VERSION :: 8 // bytes at the start of zones.bin for the database's version: "2026f" and zeros

NO_SET       :: 0xFF
OFFSET_BITS  :: 18
MINUTE_BITS  :: 27 // enough until 2155
CHANGES_FROM :: -2208988800 // the beginning of 1900 in Unix time

// The clock by which a rule gives its time
Zone_Clock :: enum u8 {
	Wall, // local time, with the saving before the change
	Standard, // local time without saving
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

zone_name :: proc "contextless" (zone: int) -> string {
	return string(section(.Text)[item(u16le, .Name_Starts, zone):item(u16le, .Name_Starts, zone + 1)])
}

// Ignores the case of ASCII letters.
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

// Resolves an alias to the main name of the same place: Europe/Kiev to Europe/Kyiv. Places in different countries keep
// their own names, even if their clocks always agree.
zone_primary :: proc "contextless" (zone: int) -> int {
	return item(u16le, .Name_Primary, zone)
}

// The order of the names in the table, which meta sorts with this too: by bytes, with a-z as A-Z. Below 0 if a comes first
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

// -- Offsets and changes --

@(private="file")
Era :: struct {
	from, until: i64,
	offset:      i64, // seconds, without the saving
	set:         int,
}

@(private="file")
era_at :: proc "contextless" (zone: int, at: i64) -> (e: Era) {
	z := item(u16le, .Name_Zones, zone)
	from, to := item(u16le, .Zone_Starts, z), item(u16le, .Zone_Starts, z + 1)
	e.until = min(i64)
	for i in from ..< to {
		row := i64(item(i64le, .Eras, i))
		e.from = e.until
		e.until = row >> (8 + OFFSET_BITS) if i < to - 1 else max(i64)
		e.offset = row << (64 - 8 - OFFSET_BITS) >> (64 - OFFSET_BITS) // extends the sign
		e.set = int(row & 0xFF)
		if at < e.until {
			break
		}
	}
	return
}

// The clock by which a change gives its time, and the saving in seconds after it
@(private="file")
kind_at :: proc "contextless" (index: int) -> (clock: Zone_Clock, saving: i64) {
	kind := item(i16le, .Kinds, index)
	return Zone_Clock(kind & 3), i64(kind >> 2) * 60
}

// The Unix time of a change of the era's set, and the saving in seconds after it. `first` is the first change of the set.
@(private="file")
change_at :: proc "contextless" (e: Era, index, first: int) -> (at, saving: i64) {
	change := item(u32le, .Changes, index)
	clock: Zone_Clock
	clock, saving = kind_at(change >> MINUTE_BITS)
	before: i64
	if index > first {
		_, before = kind_at(item(u32le, .Changes, index - 1) >> MINUTE_BITS)
	}
	return clock_utc(CHANGES_FROM + i64(change & (1 << MINUTE_BITS - 1)) * 60, clock, e.offset, before), saving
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

// As change_at, for one of the two rules that repeat every year. `index` is 0 or 1.
@(private="file")
end_at :: proc "contextless" (e: Era, pair, index: int, year: u32) -> (at, saving: i64) {
	rows := section(.Ends)[pair * 12:][:12]
	row, other := rows[index * 6:][:6], rows[(1 - index) * 6:][:6]
	clock: Zone_Clock
	clock, saving = kind_at(int(row[3]))
	_, before := kind_at(int(other[3]))
	month, day := u32(row[0]), u32(row[1])
	at = unix_from_date(year, month, day) + i64((u32(row[2]) + 7 - weekday(year, month, day)) % 7) * DAY
	at += i64(intrinsics.unaligned_load((^i16le)(raw_data(row[4:])))) * 60
	return clock_utc(at, clock, e.offset, before), saving
}

// The last change at or before a time, the first one after it, and the saving in between. The start and end of the era
// count as changes too.
@(private="file")
changes_around :: proc "contextless" (e: Era, at: i64) -> (last, next, saving: i64) {
	last, next = e.from, e.until
	if e.set == NO_SET {
		return
	}
	first, end := item(u16le, .Set_Starts, e.set), item(u16le, .Set_Starts, e.set + 1)
	from, to := first, end
	for from < to { // binary search for the first change after `at`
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
year_of :: proc "contextless" (at: i64) -> u32 { // from year 2 on
	year := u32(1970 + at / DAY * 400 / 146097) // 400 years have 146097 days. The loops correct an error of one year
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
	at := min(unix, TIME_MOST)
	e := era_at(zone, at)
	_, _, saving := changes_around(e, at)
	return e.offset + saving
}

@(private="file") TIME_MOST :: 1 << 44 // our choice: half a million years. Later times get the offset of this one

// The first change of a zone's offset after `unix`. Skips changes of the rules that leave the offset the same.
zone_next :: proc "contextless" (zone: int, unix: i64) -> (at: i64, ok: bool) {
	at = unix
	for at < TIME_MOST {
		e := era_at(zone, at)
		_, at, _ = changes_around(e, at)
		if at < TIME_MOST && zone_offset(zone, at) != zone_offset(zone, at - 1) {
			return at, true
		}
	}
	return 0, false
}

// The last change of a zone's offset before `unix`
zone_previous :: proc "contextless" (zone: int, unix: i64) -> (at: i64, ok: bool) {
	at = min(unix, TIME_MOST)
	for at > min(i64) {
		e := era_at(zone, at - 1)
		at, _, _ = changes_around(e, at - 1)
		if at > min(i64) && zone_offset(zone, at) != zone_offset(zone, at - 1) {
			return at, true
		}
	}
	return 0, false
}

/*
The Unix times at which a zone's clocks show some local time. There are two if the clocks were set back over it, and none if
they were set forward past it. For none, `first` and `last` convert it with the offset after and before the change, and
`change` lies between them.
*/
Zone_Times :: struct {
	count:       int, // 0, 1 or 2
	first, last: i64,
	change:      i64, // when the clocks were set forward. Only for a count of 0
}

// Converts local time to Unix time. `local` is encoded as if it were UTC, as from_date returns it.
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
