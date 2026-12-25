package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// Temporal of lib:js. test262 has the details, so this is about what it cannot see, and what V8 was compared with.

@(private="file")
vm: js.VM
@(private="file")
memory: [4 << 20]u8
@(private="file")
printed: strings.Builder

@(private="file")
clock_shows: i64

@(private="file")
print :: proc "contextless" (user_ptr: rawptr, level: js.Console_Level, text: string) {
	context = runtime.default_context()
	fmt.sbprintf(&printed, "%s;", text)
}

@(private="file")
prints :: proc(t: ^testing.T, source, expected: string, offset := 0, now := i64(0), zone := "", loc := #caller_location) {
	SETUP :: `var log = (...a) => console.log(a.join(' ')), fails = f => { try { f(); return 'nothing' } catch (e) { return e.name } };
var churn = () => { for (var i = 0; i < 40; i++) [{i}, 'n' + i] };`
	testing.expect(t, js.vm_init(&vm, memory[:], 1), loc = loc)
	vm.console = print
	vm.utc_offset = offset
	testing.expect(t, js.zone_set(&vm, zone), loc = loc)
	clock_shows = now
	vm.clock = proc "contextless" (user_ptr: rawptr) -> i64 { return clock_shows }
	strings.builder_reset(&printed)
	_, error := js.vm_eval(&vm, SETUP)
	if error == .None {
		_, error = js.vm_eval(&vm, source)
	}
	if error != .None {
		text := js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator))
		fmt.sbprint(&printed, text if error == .Thrown else fmt.tprint(error))
	}
	testing.expectf(t, strings.to_string(printed) == expected, "%s\n  gave %q\n  not  %q", source, strings.to_string(printed), expected, loc = loc)
}

// It is made when a script asks for it, and only once, whichever way it is reached first.
@(test)
js_temporal_first_use :: proc(t: ^testing.T) {
	prints(t, "log('Temporal' in globalThis, Temporal === Temporal, Temporal, Object.keys(Temporal).length)", "true true [object Temporal] 0;")
	prints(t, "var i = new Date(5).toTemporalInstant(); log(i instanceof Temporal.Instant, i.constructor === Temporal.Instant, i)", "true true 1970-01-01T00:00:00.005Z;")
	prints(t, "Temporal = 7; log(Temporal, new Date(0).toTemporalInstant())", "7 1970-01-01T00:00:00Z;")
	prints(t, "log(fails(() => new Date(NaN).toTemporalInstant()), fails(() => Date.prototype.toTemporalInstant.call({})))", "RangeError TypeError;")

	testing.expect(t, js.vm_init(&vm, memory[:], 1))
	js.vm_gc(&vm)
	before := int(vm.used)
	_, _ = js.vm_eval(&vm, "typeof Temporal")
	js.vm_gc(&vm)
	testing.expectf(t, int(vm.used) - before > 0 && (int(vm.used) - before) * 16 < 36 << 10, "Temporal takes %d bytes", (int(vm.used) - before) * 16)
}

@(test)
js_temporal_duration :: proc(t: ^testing.T) {
	prints(t, "log(new Temporal.Duration(1, 2, 3, 4, 5, 6, 7, 8, 9, 10), Temporal.Duration.from('-pt1,5h'), Temporal.Duration.from({hours: -0}).hours)", "P1Y2M3W4DT5H6M7.00800901S -PT1H30M 0;")
	prints(t, "var d = Temporal.Duration.from('PT130H20M'); log(d.round({largestUnit: 'day'}), d.round('hour'), d.total('days'))", "P5DT10H20M PT130H 5.430555555555555;")
	prints(t, "var d = new Temporal.Duration(0, 1, 0, 30); log(d.round({largestUnit: 'year', relativeTo: '2020-01-31'}), d.total({unit: 'month', relativeTo: '2020-01-31'}))", "P1M30D 1.967741935483871;")
	prints(t, "log(Temporal.Duration.from({months: 1}).total({unit: 'hours', relativeTo: {year: 2024, month: 2, day: 1, timeZone: '+05:30'}}), Temporal.Duration.compare('P1M', 'P30D', {relativeTo: '2024-02-01[UTC]'}))", "696 -1;")
	prints(t, "log(...['P1Y1Y', 'PT', 'P', 'P1.5D', 'PT1.5H1M', 'PT1S1M', 'P1é', 'PT0.0000000001S', 'P1YT', 'P4294967296Y', 'PT99999999999999999999999999999999999999999999H'].map(s => fails(() => Temporal.Duration.from(s))))", strings.concatenate({strings.repeat("RangeError ", 10, context.temp_allocator), "RangeError;"}, context.temp_allocator))
	prints(t, "log(fails(() => new Temporal.Duration(1, -1)), fails(() => Temporal.Duration.from({})), fails(() => Temporal.Duration.from({day: 1})), fails(() => new Temporal.Duration() + 1))", "RangeError TypeError TypeError TypeError;")
	// The nearest number of microseconds, not the sum of what fits in one
	prints(t, "log(new Temporal.Duration(0, 0, 0, 0, 0, 0, 8692288669465520, 0, 373761).total('microseconds'))", "8.692288669465521e+21;")
}

@(test)
js_temporal_instant :: proc(t: ^testing.T) {
	prints(t, "var i = Temporal.Instant.from('1969-12-31T23:59:59.999999999-01:00'); log(i, i.epochNanoseconds, i.epochMilliseconds, i.toString({timeZone: '-08:00', smallestUnit: 'minute'}))", "1970-01-01T00:59:59.999999999Z 3599999999999 3599999 1969-12-31T16:59-08:00;")
	prints(t, "var i = new Temporal.Instant(-1n); log(i.epochMilliseconds, i.round('second'), i.round({smallestUnit: 'second', roundingMode: 'trunc'}), i.toString({fractionalSecondDigits: 3}))", "-1 1970-01-01T00:00:00Z 1969-12-31T23:59:59Z 1969-12-31T23:59:59.999Z;")
	prints(t, "var m = 8640000000000000000000n; log(new Temporal.Instant(m), new Temporal.Instant(-m), fails(() => new Temporal.Instant(m + 1n)), fails(() => new Temporal.Instant(1n << 200n)), fails(() => new Temporal.Instant(5)))", "+275760-09-13T00:00:00Z -271821-04-20T00:00:00Z RangeError RangeError TypeError;")
	prints(t, "var a = Temporal.Instant.from('2020-01-01T00Z'), b = Temporal.Instant.from('2020-01-02T01:01:01.5Z'); log(a.until(b), a.since(b, {largestUnit: 'hour', smallestUnit: 'minute', roundingMode: 'expand'}), b.subtract('PT25H1M1.5S').equals(a), Temporal.Instant.compare(a, b))", "PT90061.5S -PT25H2M true -1;")
	prints(t, "log(Temporal.Instant.from('20200101T0000+0530[u-ca=iso8601][foo=bar]'), fails(() => Temporal.Instant.from('2020-01-01T00:00')), fails(() => Temporal.Instant.from('2020-01-01T00:00Z[!foo=bar]')), fails(() => Temporal.Instant.from('2021-02-29T00Z')))", "2019-12-31T18:30:00Z RangeError RangeError RangeError;")
	// Part of a text with wide characters is as good as any other.
	prints(t, "var s = 'é2020-01-01T00:00:00Zdays', d = 'éhours'; log(Temporal.Instant.from(s.slice(1, 21)), new Temporal.Duration(0, 0, 0, 1).total(d.slice(1)), new Temporal.Instant(0n).until(new Temporal.Instant(1n), {roundingMode: 'éexpand'.slice(1), smallestUnit: 'hour'}))", "2020-01-01T00:00:00Z 24 PT1H;")
}

@(test)
js_temporal_plain :: proc(t: ^testing.T) {
	prints(t, "var d = Temporal.PlainDate.from('2020-12-31'); log(d, d.dayOfWeek, d.dayOfYear, d.weekOfYear, d.yearOfWeek, d.daysInYear, d.era, d.with({month: 2}), d.add({months: 2, hours: 47}), d.toPlainYearMonth(), d.toPlainMonthDay())", "2020-12-31 4 366 53 2020 366  2020-02-29 2021-03-01 2020-12 12-31;")
	prints(t, "log(new Temporal.PlainTime(23, 59, 59, 1, 2, 3).add('PT2S'), Temporal.PlainTime.from('T1230').until('09:15'), Temporal.PlainTime.from('12:34:56.5').round('minute'), Temporal.PlainTime.from({hour: 99}))", "00:00:01.001002003 -PT3H15M 12:35:00 23:00:00;")
	prints(t, "var t = Temporal.PlainDateTime.from('2024-02-29T23:59:59.9'); log(t.round('second'), t.toString({smallestUnit: 'minute', calendarName: 'critical'}), t.until('2025-02-28', {largestUnit: 'year'}), t.withPlainTime(), t.toPlainTime())", "2024-03-01T00:00:00 2024-02-29T23:59[!u-ca=iso8601] P11M29DT0.1S 2024-02-29T00:00:00 23:59:59.9;")
	prints(t, "var m = Temporal.PlainYearMonth.from('2020-02'); log(m.add({months: 11}), m.until('2021-05'), m.toPlainDate({day: 31}), m.toString({calendarName: 'always'}), Temporal.PlainMonthDay.from({month: 2, day: 30}), Temporal.PlainMonthDay.from('02-29').toPlainDate({year: 2023}))", "2021-01 P1Y3M 2020-02-29 2020-02-01[u-ca=iso8601] 02-29 2023-02-28;")
	// The first and the last of each, and what a date has that a time on it does not
	prints(t, "var d = Temporal.PlainDate.from('-271821-04-19'); log(d, fails(() => d.toPlainDateTime()), d.toPlainDateTime('00:00:00.000000001'), fails(() => d.subtract('P1D')), d.toPlainYearMonth(), fails(() => d.toPlainYearMonth().add('P1M')), fails(() => Temporal.PlainYearMonth.from('+275760-10')))", "-271821-04-19 RangeError -271821-04-19T00:00:00.000000001 RangeError -271821-04 RangeError RangeError;")
	// Weeks after whole months begin where the months end, and not at the origin.
	prints(t, "log(Temporal.PlainDate.from('2012-01-01').until('2012-02-01', {largestUnit: 'months', smallestUnit: 'weeks', roundingMode: 'ceil'}), new Temporal.Duration(0, 1).total({unit: 'days', relativeTo: Temporal.PlainDate.from('2024-02-01')}))", "P1M 29;")
	prints(t, "log(fails(() => Temporal.PlainDate.from('2021-02-29')), fails(() => new Temporal.PlainDate(2021, 2, 29)), fails(() => Temporal.PlainDate.from({year: 2021, day: 1})), fails(() => Temporal.PlainDate.from({year: 2021, month: 2, day: 29}, {overflow: 'reject'})), fails(() => Temporal.PlainDate.from('2020-01-01Z')), fails(() => Temporal.PlainTime.from('1130')), fails(() => Temporal.PlainDate.prototype.add.call(new Temporal.PlainDateTime(1, 1, 1), 'P1D')))", "RangeError RangeError TypeError RangeError RangeError RangeError TypeError;")
}

@(test)
js_temporal_zoned :: proc(t: ^testing.T) {
	prints(t, "var z = new Temporal.ZonedDateTime(-1n, '-00:01'); log(z, z.year, z.nanosecond, z.offset, z.offsetNanoseconds, z.timeZoneId, z.epochMilliseconds, z.epochNanoseconds, z.hoursInDay, z.toInstant(), z.startOfDay(), z.getTimeZoneTransition('next'))", "1969-12-31T23:58:59.999999999-00:01[-00:01] 1969 999 -00:01 -60000000000 -00:01 -1 -1 24 1969-12-31T23:59:59.999999999Z 1969-12-31T00:00:00-00:01[-00:01] ;")
	// What the offset in the text says against that of the zone
	prints(t, "var s = '2020-01-01T00:00+05:30[+01:00]'; log(fails(() => Temporal.ZonedDateTime.from(s)), ...['use', 'ignore', 'prefer'].map(offset => Temporal.ZonedDateTime.from(s, {offset})), Temporal.ZonedDateTime.from('2020-01-01T00Z[+01]'), Temporal.ZonedDateTime.from('2020-01-01[+01]'))", "RangeError 2019-12-31T19:30:00+01:00[+01:00] 2020-01-01T00:00:00+01:00[+01:00] 2020-01-01T00:00:00+01:00[+01:00] 2020-01-01T01:00:00+01:00[+01:00] 2020-01-01T00:00:00+01:00[+01:00];")
	prints(t, "var a = Temporal.ZonedDateTime.from('2024-01-31T12:00[+02:00]'), b = a.withTimeZone('UTC'); log(b, a.equals(b), Temporal.ZonedDateTime.compare(a, b), a.add({months: 1, hours: 13}), a.until('2024-03-01T00:00[+02:00]', {largestUnit: 'month'}), a.since(b.add('PT49H')), fails(() => a.until(b, {largestUnit: 'day'})))", "2024-01-31T10:00:00+00:00[UTC] false 0 2024-03-01T01:00:00+02:00[+02:00] P29DT12H -PT49H RangeError;")
	prints(t, "var z = Temporal.ZonedDateTime.from('2024-06-01T12:00:00.5+02:00[+02:00]'); log(z.round('day'), z.with({day: 31, offset: '+03:00'}, {offset: 'use'}), z.withPlainTime('01:02'), z.toString({smallestUnit: 'second', roundingMode: 'ceil', offset: 'never', timeZoneName: 'critical', calendarName: 'always'}), z.toPlainDate(), z.toPlainTime(), z.toPlainDateTime())", "2024-06-02T00:00:00+02:00[+02:00] 2024-06-30T11:00:00.5+02:00[+02:00] 2024-06-01T01:02:00+02:00[+02:00] 2024-06-01T12:00:01[!+02:00][u-ca=iso8601] 2024-06-01 12:00:00.5 2024-06-01T12:00:00.5;")
	// The other types take one, and make one.
	prints(t, "var z = Temporal.ZonedDateTime.from('2024-02-01T23:30[-03:00]'); log(Temporal.PlainDate.from(z), Temporal.PlainTime.from(z), Temporal.PlainYearMonth.from(z), Temporal.Instant.from(z), Temporal.PlainDate.from(z).toZonedDateTime({timeZone: z, plainTime: '10:00'}), Temporal.PlainDateTime.from(z).toZonedDateTime('UTC'), z.toInstant().toZonedDateTimeISO(z).equals(z), new Temporal.Duration(0, 1).total({unit: 'day', relativeTo: z}))", "2024-02-01 23:30:00 2024-02 2024-02-02T02:30:00Z 2024-02-01T10:00:00-03:00[-03:00] 2024-02-01T23:30:00+00:00[UTC] true 29;")
	// The last day has no end.
	prints(t, "log(...['2024-06-01[Europe/Atlantis]', '2024-06-01[+01:00:30]', '2024-06-01', '2024-06-01T00Z', '-271821-04-19T00:00[UTC]', '+275760-09-13T00:00:00.000000001[UTC]'].map(s => fails(() => Temporal.ZonedDateTime.from(s))), fails(() => new Temporal.ZonedDateTime(0n, '2020-01-01[UTC]')), fails(() => new Temporal.ZonedDateTime(0, 'UTC')), fails(() => Temporal.ZonedDateTime.from('+275760-09-13[UTC]').hoursInDay))", "RangeError RangeError RangeError RangeError RangeError RangeError RangeError TypeError RangeError;")
}

@(test)
js_temporal_places :: proc(t: ^testing.T) {
	prints(t, "var z = Temporal.ZonedDateTime.from('2026-03-29T02:30[europe/vienna]'); log(z, z.hoursInDay, z.startOfDay(), z.getTimeZoneTransition('next'), z.getTimeZoneTransition('previous').equals(z.subtract('PT30M')), z.add('P1D').since(z, {largestUnit: 'day'}))", "2026-03-29T03:30:00+02:00[Europe/Vienna] 23 2026-03-29T00:00:00+01:00[Europe/Vienna] 2026-10-25T02:00:00+01:00[Europe/Vienna] true P1D;")
	// Both times that the clocks show in autumn, and none of those that they leave out in spring
	prints(t, "log(...['earlier', 'later', 'compatible'].flatMap(disambiguation => ['2026-10-25T02:30', '2026-03-29T02:30'].map(s => Temporal.PlainDateTime.from(s).toZonedDateTime('Europe/Berlin', {disambiguation}).offset + ' ' + Temporal.PlainDateTime.from(s).toZonedDateTime('Europe/Berlin', {disambiguation}).hour)), fails(() => Temporal.PlainDateTime.from('2026-10-25T02:30').toZonedDateTime('Europe/Berlin', {disambiguation: 'reject'})))", "+02:00 2 +01:00 1 +01:00 2 +02:00 3 +02:00 2 +02:00 3 RangeError;")
	prints(t, "log(...['2026-10-25T02:30+01:00', '2026-10-25T02:30+02:00'].map(s => Temporal.Instant.from(Temporal.ZonedDateTime.from(s + '[Europe/Berlin]'))), fails(() => Temporal.ZonedDateTime.from('2026-07-01T00:00+01:00[Europe/Berlin]')), Temporal.ZonedDateTime.from('1971-01-01T00:00-00:45[Africa/Monrovia]').offset)", "2026-10-25T01:30:00Z 2026-10-25T00:30:00Z RangeError -00:44:30;")
	// Which names are the same place. The sign in Etc/GMT+5 is the other way around.
	prints(t, "var z = n => new Temporal.ZonedDateTime(0n, n); log(z('EUROPE/KIEV'), z('Europe/Kiev').equals(z('Europe/Kyiv')), z('Europe/Berlin').equals(z('Europe/Vienna')), z('etc/utc').timeZoneId, z('GMT').equals(z('UTC')), z('+00:00').equals(z('UTC')), z('Etc/GMT+5'), z('Europe/Kiev').until(z('Europe/Kyiv').add('PT72H'), {largestUnit: 'day'}))", "1970-01-01T03:00:00+03:00[Europe/Kiev] true false Etc/UTC true false 1969-12-31T19:00:00-05:00[Etc/GMT+5] P3D;")
	// Casey had two midnights that day, and a time after the second one is not past the end of its day.
	prints(t, "log(...['trunc', 'ceil'].map(roundingMode => Temporal.ZonedDateTime.from('2010-03-04T23:10:00+08:00[Antarctica/Casey]').round({smallestUnit: 'day', roundingMode})))", "2010-03-04T00:00:00+11:00[Antarctica/Casey] 2010-03-05T00:00:00+11:00[Antarctica/Casey];")
	prints(t, "log(Temporal.PlainDate.from('2011-12-30').toZonedDateTime('Pacific/Apia'), Temporal.PlainDate.from('2024-02-01').toZonedDateTime({timeZone: 'America/New_York', plainTime: '12:00'}).until('2024-04-01T12:00[America/New_York]', {largestUnit: 'hour'}), new Temporal.Duration(0, 0, 0, 0, 24).round({largestUnit: 'day', relativeTo: '2026-03-28T12:00[Europe/Berlin]'}))", "2011-12-31T00:00:00+14:00[Pacific/Apia] PT1439H P1DT1H;")
}

// The zone that the host gives is that of Date and of Temporal.
@(test)
js_date_zone :: proc(t: ^testing.T) {
	prints(t, "var w = new Date(2026, 0, 1), s = new Date(2026, 6, 1); log(Temporal.Now.timeZoneId(), w, s.getTimezoneOffset(), s.toISOString(), new Date('2026-07-01T00:00').getTime() === s.getTime(), Temporal.Now.plainTimeISO())", "Europe/Berlin Thu Jan 01 2026 00:00:00 GMT+0100 -120 2026-06-30T22:00:00.000Z true 01:00:00;", offset = -300, zone = "europe/berlin")
	// The hour that is left out, the one that is there twice, and a setter that goes over the change
	prints(t, "var d = new Date(2026, 2, 28, 2, 30); d.setDate(29); log(new Date(2026, 2, 29, 2, 30).toISOString(), new Date(2026, 9, 25, 2, 30).toISOString(), d.toISOString(), d.setMonth(6) - Date.UTC(2026, 6, 29, 1, 30))", "2026-03-29T01:30:00.000Z 2026-10-25T00:30:00.000Z 2026-03-29T01:30:00.000Z 0;", zone = "Europe/Berlin")
	prints(t, "log(new Date(NaN).getTimezoneOffset(), new Date(8.64e15).getHours(), new Date(275760, 8, 13, 2).getTime(), new Date(275760, 8, 13, 3).getTime(), new Date(1e9, 0).getTime(), new Date(-8.64e15).getTimezoneOffset())", "NaN 2 8640000000000000 NaN NaN -60;", zone = "Europe/Berlin")
	prints(t, "log(Temporal.Now.timeZoneId(), new Date(0).getTimezoneOffset())", "UTC 0;", offset = 90, zone = "utc")
	testing.expect(t, !js.zone_set(&vm, "Europe/Atlantis"))
}

// It has the clock and the offset of Date, whatever these are.
@(test)
js_temporal_now :: proc(t: ^testing.T) {
	AGREE :: "var n = Temporal.Now, d = new Date(); log(n.timeZoneId(), n.instant(), n.zonedDateTimeISO(), n.plainDateTimeISO('UTC'), n.plainTimeISO().hour == d.getHours() && n.plainTimeISO().minute == d.getMinutes(), n.plainDateISO().day == d.getDate(), n.instant().epochMilliseconds == Date.now(), n)"
	prints(t, AGREE, "UTC 1970-01-01T00:00:00Z 1970-01-01T00:00:00+00:00[UTC] 1970-01-01T00:00:00 true true true [object Temporal.Now];")
	prints(t, AGREE, "+05:45 2024-12-31T20:00:00.123Z 2025-01-01T01:45:00.123+05:45[+05:45] 2024-12-31T20:00:00.123 true true true [object Temporal.Now];", offset = 5 * 60 + 45, now = 1735675200123)
	prints(t, AGREE, "-00:30 1969-12-31T23:59:59.999Z 1969-12-31T23:29:59.999-00:30[-00:30] 1969-12-31T23:59:59.999 true true true [object Temporal.Now];", offset = -30, now = -1)
	prints(t, "var n = Temporal.Now; log(n.timeZoneId(), n.instant(), fails(() => n.plainDateISO('Europe/Atlantis')), fails(() => n.plainDateISO(null)))", "UTC +275760-09-13T00:00:00Z RangeError TypeError;", offset = 24 * 60, now = max(i64))
}

// What runs while the options are read cannot change what was read before, and nothing is lost in a collection there.
@(test)
js_temporal_hostile :: proc(t: ^testing.T) {
	prints(t, `var seen = [], bag = o => new Proxy(o, {get(o, k) { seen.push(String(k)); churn(); var v = o[k]; return v === undefined ? v : typeof v == 'object' ? v : {toString() { churn(); return String(v) }, valueOf() { churn(); return v }} }});
var d = Temporal.Duration.from(bag({hours: 30, minutes: 90}));
log(d.round(bag({smallestUnit: 'hour', largestUnit: 'day', roundingMode: 'ceil', roundingIncrement: 1, relativeTo: bag({year: 2020, monthCode: 'M02', day: 28, offset: '+01:00', timeZone: undefined})})));
log(seen.join())`, "P1DT8H;days,hours,microseconds,milliseconds,minutes,months,nanoseconds,seconds,weeks,years,largestUnit,relativeTo,calendar,day,hour,microsecond,millisecond,minute,month,monthCode,nanosecond,offset,second,timeZone,year,roundingIncrement,roundingMode,smallestUnit;")
	prints(t, `class D extends Temporal.Duration { constructor(...a) { super(...a); churn() } }
var d = Reflect.construct(D, [1, 2], new Proxy(D, {get(t, k) { churn(); return t[k] }})); churn(); log(d instanceof D, d, d.negated() instanceof D)`, "true P1Y2M false;")
	prints(t, `var seen = [], bag = o => new Proxy(o, {get(o, k) { seen.push(String(k)); churn(); var v = o[k]; return v === undefined ? v : {toString() { churn(); return String(v) }, valueOf() { churn(); return v }} }});
var d = Temporal.PlainDateTime.from(bag({year: 2021, monthCode: 'M02', day: 31, hour: 25}), bag({overflow: 'constrain'}));
log(d.with(bag({month: 4}), bag({})), d.add(bag({months: 1}), bag({overflow: 'reject'})), Temporal.PlainDateTime.prototype.toString.call(d, bag({smallestUnit: 'second', calendarName: 'always'})));
class E extends Temporal.PlainDate { constructor(...a) { super(...a); churn() } }
var e = Reflect.construct(E, [2020, {valueOf() { churn(); return 2 }}, 3], new Proxy(E, {get(t, k) { churn(); return t[k] }})); churn(); log(e instanceof E, e, e.add('P1D') instanceof E);
log(seen.slice(0, 13).join())`, "2021-04-28T23:00:00 2021-03-28T23:00:00 2021-02-28T23:00:00[u-ca=iso8601];true 2020-02-03 false;calendar,day,hour,microsecond,millisecond,minute,month,monthCode,nanosecond,second,year,overflow,calendar;")
	prints(t, `var seen = [], bag = o => new Proxy(o, {get(o, k) { seen.push(String(k)); churn(); var v = o[k]; return v === undefined ? v : {toString() { churn(); return String(v) }, valueOf() { churn(); return v }} }});
var z = Temporal.ZonedDateTime.from({year: 2021, monthCode: 'M02', day: 28, hour: 25, offset: '+01:00', timeZone: '+01:00'}, bag({offset: 'reject'}));
log(z.with(bag({month: 4, offset: '+02:00'}), bag({offset: 'use'})), z.add(bag({months: 1}), bag({})), Temporal.ZonedDateTime.prototype.toString.call(z, bag({smallestUnit: 'minute', timeZoneName: 'never'})));
class E extends Temporal.ZonedDateTime { constructor(...a) { super(...a); churn() } }
var e = Reflect.construct(E, [5n, 'UTC'], new Proxy(E, {get(t, k) { churn(); return t[k] }})); churn(); log(e instanceof E, e, e.startOfDay() instanceof E);
log(seen.slice(0, 3).join())`, "2021-04-28T22:00:00+01:00[+01:00] 2021-03-28T23:00:00+01:00[+01:00] 2021-02-28T23:00+01:00;true 1970-01-01T00:00:00.000000005+00:00[UTC] false;disambiguation,offset,overflow;")
	prints(t, "log(fails(() => { new Temporal.Duration(1, {valueOf() { throw new EvalError }}) }), fails(() => Temporal.Instant.from({toString() { throw new URIError }})), fails(() => Object.create(Temporal.Duration.prototype).years))", "EvalError URIError TypeError;")
	prints(t, "log(fails(() => Temporal.Instant.from('9'.repeat(1e6))), fails(() => Temporal.Duration.from('P' + '1'.repeat(1e6) + 'D')))", "RangeError RangeError;")
}
