package gen

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import zones "../../userspace/lib/time"

ZONES :: "userspace/lib/time/zones.bin"

/*
Makes the table of time zones of lib:time from the source of the tz database, https://www.iana.org/time-zones ("Data Only"),
which is in the public domain. How its lines are read is in zic(8): https://man7.org/linux/man-pages/man8/zic.8.html.

It is made twice: as a plain list of all changes of each zone up to CHECKED_UNTIL, which follows the source line by line, and
as the packed table. What lib:time reads out of the second has to be the first, or nothing is written.
*/
zones_make :: proc(folder: string) {
	z: Zones
	z.folder = folder
	z.version = strings.trim_space(string(read_file(fmt.tprintf("%s/version", folder))))
	if len(z.version) == 0 || len(z.version) >= zones.ZONE_VERSION {
		fail("%s/version does not say a version", folder)
	}
	for name in ZONE_FILES {
		zone_file_read(&z, name)
	}
	names_make(&z)
	for name in z.order {
		append(&z.zones, zone_follow(&z, name))
	}

	// A rule may apply at the very moment at which a zone begins to follow it, by the clock until then. That time and its
	// saving are an era of their own, and where these are, only the packed table can tell.
	zones.zone_data = zones_pack(&z)
	for &zone, i in z.zones {
		zone_mend(&z, &zone, i)
	}
	zones.zone_data = zones_pack(&z)
	times := 0
	for &zone in z.zones {
		times += zone_check(&zone)
	}
	write_file(ZONES, zones.zone_data)
	fmt.printfln("Wrote %s from %s: %d names, %d zones, %d bytes, the same as the source at %d times up to %d", ZONES, z.version, zones.zone_count(), len(z.zones), len(zones.zone_data), times, CHECKED_UNTIL)
}

@(private="file") CHECKED_UNTIL :: 2200
@(private="file") FROM :: 1970
@(private="file") ONWARDS :: 9999 // "max"

@(private="file", rodata)
ZONE_FILES := []string{"africa", "antarctica", "asia", "australasia", "europe", "northamerica", "southamerica", "etcetera", "backward"}

// A day of a month: that day, or the first such weekday from it on. For "lastSun" and "Sat<=30" it is six days earlier.
@(private="file")
Day :: struct {
	month, day: int,
	weekday:    int, // or -1
	is_last:    bool, // Then `day` is 0, as the length of the month is not known yet.
}

@(private="file")
Rule :: struct {
	from, to: int,
	day:      Day,
	at:       int, // seconds
	clock:    zones.Zone_Clock,
	saving:   int,
}

@(private="file")
Era :: struct { // a line of a zone
	offset:   int,
	rules:    string, // or ""
	saving:   int, // without rules
	is_last:  bool,
	year:     int, // until when
	day:      Day,
	at:       int,
	clock:    zones.Zone_Clock,
	until:    i64, // the same in UTC, once it is known
}

@(private="file")
Change :: struct {
	at:     i64,
	offset: int,
}

@(private="file")
Zone :: struct {
	name:    string,
	eras:    [dynamic]Era,
	changes: [dynamic]Change, // the first one is from the beginning
}

@(private="file")
Zones :: struct {
	folder, version: string,
	rules:           map[string][dynamic]Rule,
	lines:           map[string][dynamic]Era,
	order:           [dynamic]string,
	zones:           [dynamic]Zone,
	links:           map[string]string,
	countries:       map[string]string, // what links stand for that have the name of a place in another country
	table:           map[string]bool, // zone.tab
	names:           [dynamic]string,
}

// -- Reading --

@(private="file")
zone_file_read :: proc(z: ^Zones, name: string) {
	text := string(read_file(fmt.tprintf("%s/%s", z.folder, name)))
	zone := ""
	for line in strings.split_lines_iterator(&text) {
		end := strings.index_byte(line, '#')
		f := strings.fields(line if end < 0 else line[:end])
		if len(f) == 0 {
			continue
		}
		switch f[0] {
		case "Rule":
			rule := Rule{from = number_read(f[2]), day = day_read(f[5], f[6])}
			rule.to = rule.from if f[3] == "only" else ONWARDS if f[3] == "max" else number_read(f[3])
			rule.at, rule.clock = clock_read(f[7])
			rule.saving, _ = clock_read(f[8])
			set := z.rules[f[1]]
			append(&set, rule)
			z.rules[f[1]] = set
			continue
		case "Link":
			z.links[f[2]] = f[1]
			if i := strings.index(line, "#= "); i >= 0 { // the target in the same country: "Backward compatibility", there
				z.countries[f[2]] = strings.fields(line[i + 3:])[0]
			}
			continue
		case "Zone":
			zone = f[1]
			append(&z.order, zone)
			f = f[2:]
		}
		e := Era{rules = f[1], is_last = len(f) <= 3}
		e.offset, _ = clock_read(f[0])
		if f[1][0] == '-' || f[1][0] >= '0' && f[1][0] <= '9' { // a dash, or the saving itself
			e.rules = ""
			e.saving, _ = clock_read(f[1])
		}
		if !e.is_last {
			e.year = number_read(f[3])
			e.day = day_read(f[4] if len(f) > 4 else "Jan", f[5] if len(f) > 5 else "1")
			if len(f) > 6 {
				e.at, e.clock = clock_read(f[6])
			}
		}
		lines := z.lines[zone]
		append(&lines, e)
		z.lines[zone] = lines
	}
}

@(private="file")
number_read :: proc(text: string) -> int {
	n, ok := strconv.parse_int(text, 10)
	if !ok {
		fail("%s in the tz database is not a number", text)
	}
	return n
}

// Hours, minutes and seconds with a sign, and a letter that says whose clock they are of
@(private="file")
clock_read :: proc(text: string) -> (seconds: int, clock: zones.Zone_Clock) {
	s := text
	switch s[len(s) - 1] {
	case 'u', 'g', 'z': clock = .Utc
	case 's':           clock = .Standard
	}
	s = strings.trim_right(s, "ugzsw")
	if s == "-" {
		return 0, clock
	}
	is_minus := s[0] == '-'
	s = strings.trim_left(s, "-")
	unit := 3600
	for part in strings.split_iterator(&s, ":") {
		seconds += number_read(part) * unit
		unit /= 60
	}
	return -seconds if is_minus else seconds, clock
}

@(private="file")
day_read :: proc(month, on: string) -> (d: Day) {
	MONTHS := []string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	DAYS := []string{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"}
	index, found := slice.linear_search(MONTHS, month)
	d.month, d.weekday = index + 1, -1
	name, rest := on, ""
	switch {
	case strings.has_prefix(on, "last"): name, d.is_last = on[4:], true
	case strings.contains(on, ">="):     name, rest = on[:3], on[5:]
	case strings.contains(on, "<="):     name, rest = on[:3], on[5:]
	case:                                d.day = number_read(on)
	}
	if d.day == 0 {
		is_day: bool
		d.weekday, is_day = slice.linear_search(DAYS, name)
		found &&= is_day
	}
	if rest != "" {
		d.day = number_read(rest) - (6 if on[3] == '<' else 0)
	}
	if !found {
		fail("%s %s in the tz database is not a day", month, on)
	}
	return
}

// Which name stands for which: https://tc39.es/ecma402/#sup-availablenamedtimezoneidentifiers
@(private="file")
names_make :: proc(z: ^Zones) {
	text := string(read_file(fmt.tprintf("%s/zone.tab", z.folder)))
	for line in strings.split_lines_iterator(&text) {
		if f := strings.split(line, "\t"); len(f) >= 3 && line[0] != '#' {
			z.table[f[2]] = true
		}
	}
	text = string(read_file(fmt.tprintf("%s/backzone", z.folder)))
	for line in strings.split_lines_iterator(&text) {
		if f := strings.fields(strings.trim_prefix(line, "#PACKRATLIST zone.tab ")); len(f) >= 3 && f[0] == "Link" {
			z.countries[f[2]] = f[1]
		}
	}
	// Its country has one line in zone.tab, and then that counts. Of all links this is the only one where it is another name.
	z.countries["Atlantic/Jan_Mayen"] = "Arctic/Longyearbyen"
	for name in z.order {
		append(&z.names, name)
	}
	for name in z.links {
		append(&z.names, name)
	}
	slice.sort_by(z.names[:], proc(a, b: string) -> bool {
		return zones.zone_name_order(a, b) < 0
	})
}

@(private="file")
name_primary :: proc(z: ^Zones, name: string) -> string {
	n := name
	for !z.table[n] && (n in z.links) {
		n = z.countries[n] or_else z.links[n]
	}
	return "UTC" if n == "Etc/UTC" || n == "Etc/GMT" || n == "GMT" else n
}

// -- The list of changes --

@(private="file")
day_unix :: proc(d: Day, year: int) -> i64 {
	first := d.day if !d.is_last else int(zones.days_in_month(u32(year), u32(d.month))) - 6
	unix := zones.unix_from_date(u32(year), u32(d.month), 1) + i64(first - 1) * zones.DAY // "Fri<=1" may be in the month before.
	if d.weekday >= 0 {
		unix += (i64(d.weekday) - (unix / zones.DAY + 4) %% 7) %% 7 * zones.DAY // 1970 began on a Thursday.
	}
	return unix
}

@(private="file")
in_utc :: proc(at: i64, clock: zones.Zone_Clock, offset, saving: int) -> i64 {
	return at if clock == .Utc else at - i64(offset) if clock == .Standard else at - i64(offset + saving)
}

@(private="file")
Applied :: struct { // a rule in one year
	at:   i64, // by its clock
	rule: Rule,
}

// All that a set of rules does in some years, in order
@(private="file")
rules_apply :: proc(set: []Rule, first, last: int) -> (all: [dynamic]Applied) {
	for year in first ..= last {
		for rule in set {
			if rule.from <= year && year <= rule.to {
				append(&all, Applied{day_unix(rule.day, year) + i64(rule.at), rule})
			}
		}
	}
	slice.sort_by(all[:], proc(a, b: Applied) -> bool {
		return a.at < b.at
	})
	return
}

@(private="file")
rules_first :: proc(set: []Rule) -> int {
	first := ONWARDS
	for rule in set {
		first = min(first, rule.from)
	}
	return first
}

@(private="file")
zone_follow :: proc(z: ^Zones, name: string) -> (zone: Zone) {
	put :: proc(zone: ^Zone, at: i64, offset: int) {
		if n := len(zone.changes); n > 0 && zone.changes[n - 1].at == at {
			pop(&zone.changes)
		}
		if n := len(zone.changes); n == 0 || zone.changes[n - 1].offset != offset {
			append(&zone.changes, Change{at, offset})
		}
	}
	zone.name = name
	start := min(i64)
	saving, offset := 0, 0
	for line in z.lines[name] {
		e := line
		until := day_unix(e.day, e.year) + i64(e.at) if !e.is_last else 0
		before, saved := offset, saving // by the clock until now
		offset, saving = e.offset, e.saving
		has_begun := e.rules == ""
		if has_begun {
			put(&zone, start, offset + saving)
		} else {
			if e.rules not_in z.rules {
				fail("%s follows the rules %s, which are not there", name, e.rules)
			}
			set := z.rules[e.rules][:]
			for a in rules_apply(set, rules_first(set), CHECKED_UNTIL if e.is_last else e.year + 1) {
				at := in_utc(a.at, a.rule.clock, offset, saving)
				if !e.is_last && at >= in_utc(until, e.clock, offset, saving) {
					break
				}
				if at <= start || !has_begun && in_utc(a.at, a.rule.clock, before, saved) == start {
					saving = a.rule.saving
					continue
				}
				if !has_begun {
					has_begun = true
					put(&zone, start, offset + saving)
				}
				saving = a.rule.saving
				put(&zone, at, offset + saving)
			}
			if !has_begun {
				put(&zone, start, offset + saving)
			}
		}
		e.until = in_utc(until, e.clock, offset, saving) if !e.is_last else max(i64)
		start = e.until
		if e.until > 0 {
			append(&zone.eras, e)
		}
	}
	return
}

@(private="file")
offset_at :: proc(zone: ^Zone, at: i64) -> int {
	offset := zone.changes[0].offset
	for c in zone.changes {
		if c.at > at {
			break
		}
		offset = c.offset
	}
	return offset
}

// -- The packed table --

@(private="file")
zone_index :: proc(z: ^Zones, name: string) -> int {
	index, found := slice.linear_search(z.names[:], name)
	if !found {
		fail("%s is a target in the tz database, but not a name", name)
	}
	return index
}

@(private="file")
place_of :: proc(list: ^[dynamic]$T, item: T, most: int) -> int {
	index, found := slice.linear_search(list[:], item)
	if !found {
		index = len(list)
		append(list, item)
	}
	if index >= most {
		fail("the time zones have more offsets, rules or savings than their table can number")
	}
	return index
}

@(private="file")
zones_pack :: proc(z: ^Zones) -> []u8 {
	out: [zones.Zone_Section][dynamic]u8
	offsets, savings: [dynamic]int
	sets: [dynamic]string

	for name in z.names {
		number_put(&out[.Name_Starts], len(out[.Text]), 2)
		append(&out[.Text], name)
		zone := name
		for (zone in z.links) {
			zone = z.links[zone]
		}
		index, _ := slice.linear_search(z.order[:], zone)
		number_put(&out[.Name_Zones], index, 2)
		number_put(&out[.Name_Primary], zone_index(z, name_primary(z, name)), 2)
	}
	number_put(&out[.Name_Starts], len(out[.Text]), 2)

	for zone in z.zones {
		number_put(&out[.Zone_Starts], len(out[.Eras]) / 6, 2)
		for e in zone.eras {
			number_put(&out[.Eras], int(min(e.until, i64(max(u32)))), 4)
			number_put(&out[.Eras], place_of(&offsets, e.offset + e.saving, 256), 1)
			number_put(&out[.Eras], place_of(&sets, e.rules, zones.NO_SET) if e.rules != "" else zones.NO_SET, 1)
		}
	}
	number_put(&out[.Zone_Starts], len(out[.Eras]) / 6, 2)
	for offset in offsets {
		number_put(&out[.Offsets], offset, 4)
	}

	pairs := 0
	for name in sets {
		number_put(&out[.Set_Starts], len(out[.Changes]) / 4, 2)
		set := z.rules[name][:]
		last := 0
		ends: [dynamic]Rule
		for rule in set {
			last = max(last, rule.from if rule.to == ONWARDS else rule.to)
			if rule.to == ONWARDS {
				append(&ends, rule)
			}
		}
		saving := 0 // from before the table
		all := rules_apply(set, rules_first(set), last)
		for a, i in all {
			if a.at < 0 {
				saving = a.rule.saving
				continue
			}
			if saving != 0 && (i == 0 || all[i - 1].at < 0) {
				change_put(&out[.Changes], 0, .Utc, place_of(&savings, saving, 16))
			}
			change_put(&out[.Changes], a.at, a.rule.clock, place_of(&savings, a.rule.saving, 16))
		}
		if len(ends) == 0 {
			number_put(&out[.Set_Ends], zones.NO_SET, 1)
			continue
		}
		if len(ends) != 2 {
			fail("%d of the rules %s go on for ever, and not 2", len(ends), name)
		}
		number_put(&out[.Set_Ends], pairs, 1)
		pairs += 1
		for rule in ends {
			if rule.day.weekday < 0 || rule.day.month == 2 || !rule.day.is_last && rule.day.day < 1 {
				fail("the rules %s end in a way that the table does not have", name)
			}
			first := rule.day.day if !rule.day.is_last else int(zones.days_in_month(FROM, u32(rule.day.month))) - 6
			append(&out[.Ends], u8(rule.day.month), u8(first), u8(rule.day.weekday), u8(rule.clock) | u8(place_of(&savings, rule.saving, 16) << 2))
			number_put(&out[.Ends], rule.at / 60, 2)
		}
	}
	number_put(&out[.Set_Starts], len(out[.Changes]) / 4, 2)
	for saving in savings {
		number_put(&out[.Savings], saving / 60, 2)
	}

	whole: [dynamic]u8
	append(&whole, z.version)
	resize(&whole, zones.ZONE_VERSION)
	at := zones.ZONE_VERSION + (len(zones.Zone_Section) + 1) * 4
	for part in out {
		number_put(&whole, at, 4)
		at += len(part)
	}
	number_put(&whole, at, 4)
	for part in out {
		append(&whole, ..part[:])
	}
	return whole[:]
}

@(private="file")
change_put :: proc(out: ^[dynamic]u8, at: i64, clock: zones.Zone_Clock, saving: int) {
	if at % 60 != 0 || at / 60 >= 1 << zones.MINUTE_BITS {
		fail("a rule of the tz database applies at a time that the table cannot have")
	}
	number_put(out, int(at / 60) | int(clock) << zones.MINUTE_BITS | saving << (zones.MINUTE_BITS + 2), 4)
}

// -- The two against each other --

// Puts an era without rules where the packed table is wrong from the beginning of one.
@(private="file")
zone_mend :: proc(z: ^Zones, zone: ^Zone, index: int) {
	name := zone_index(z, zone.name)
	eras: [dynamic]Era
	start := i64(0)
	for e in zone.eras {
		offset := offset_at(zone, start)
		if int(zones.zone_offset(name, start)) != offset {
			at := start
			for int(zones.zone_offset(name, at)) != offset_at(zone, at) {
				at += 60
				if at - start > zones.DAY || at >= e.until {
					fail("%s cannot be mended at %d", zone.name, start)
				}
			}
			append(&eras, Era{offset = offset, until = at})
		}
		append(&eras, e)
		start = e.until
	}
	zone.eras = eras
}

// Says at how many times it is right, or ends the program.
@(private="file")
zone_check :: proc(zone: ^Zone) -> (times: int) {
	index, _ := zones.zone_find(zone.name)
	end := zones.unix_from_date(CHECKED_UNTIL, 1, 1)
	at := i64(0)
	for c in zone.changes {
		if c.at <= 0 || c.at >= end {
			continue
		}
		next, _ := zones.zone_next(index, at)
		back, is_first := zones.zone_previous(index, c.at)
		if next != c.at || is_first != (at > 0) || back != at {
			fail("%s has a change at %d, and the table one at %d after %d", zone.name, c.at, next, back)
		}
		for t in ([]i64{c.at - 1, c.at}) {
			if ours, right := int(zones.zone_offset(index, t)), offset_at(zone, t); ours != right {
				fail("%s is %d s ahead of UTC at %d, and not %d as in the table", zone.name, right, t, ours)
			}
		}
		at = c.at
		times += 2
	}
	if next, more := zones.zone_next(index, at); more && next < end {
		fail("%s has a change at %d in the table that is not in the source", zone.name, next)
	}
	if int(zones.zone_offset(index, 0)) != offset_at(zone, 0) {
		fail("%s begins with another offset", zone.name)
	}
	return times + 1
}
