#+vet !unused-procedures
package js

/*
Intl.DateTimeFormat: https://402.ecma-international.org/12.0/#datetimeformat-objects

It writes the times of Date, and those of Temporal as https://tc39.es/proposal-temporal/ has it. Here the options are read;
intl_date_text.odin writes. The calendars are "gregory" and "iso8601", and any other becomes "gregory". So a date of Temporal in
another calendar cannot be written: it never has the calendar of the format.
*/

@(private="file")
Date_Time_Format :: struct {
	using service: Intl_Service,
	using rules:   Date_Rules,
}

@(private="file")
Date_Rules :: struct {
	zone:       Zone,
	zero:       rune,
	cycle:      Hour_Cycle, // The first two of them have 12 hours.
	is_iso:     bool,
	is_zoned:   bool, // It is for one Temporal.ZonedDateTime, which names its zone.
	date_style: Date_Style,
	time_style: Date_Style,
	needs:      Date_Needs,
	defaults:   Date_Needs, // Any: a date and a time
	given:      Shown, // what the options asked for
}

@(private="file")
Date_Style :: enum u8 {
	None,
	Full,
	Long,
	Medium,
	Short,
}

@(private)
Date_Needs :: enum u8 {
	Any,
	Date,
	Time,
}

@(private="file", rodata)
STYLES := [?]string{"", "full", "long", "medium", "short"} // as in Date_Style

@(private="file", rodata)
LOOKS := [?]string { // as in Look
	"", "2-digit", "numeric", "narrow", "short", "long", "shortOffset", "longOffset", "shortGeneric", "longGeneric",
}

@(private="file", rodata)
CYCLES := [?]string{"", "h11", "h12", "h23", "h24"} // as in Hour_Cycle

@(private="file")
Field_Option :: struct {
	name:        string,
	first, last: Look,
}

@(private="file", rodata)
FIELD_OPTIONS := [Date_Field]Field_Option {
	.Weekday    = {"weekday", .Narrow, .Long},
	.Era        = {"era", .Narrow, .Long},
	.Year       = {"year", .Two_Digit, .Numeric},
	.Month      = {"month", .Two_Digit, .Long},
	.Day        = {"day", .Two_Digit, .Numeric},
	.Day_Period = {"dayPeriod", .Narrow, .Long},
	.Hour       = {"hour", .Two_Digit, .Numeric},
	.Minute     = {"minute", .Two_Digit, .Numeric},
	.Second     = {"second", .Two_Digit, .Numeric},
	.Fraction   = {"fractionalSecondDigits", .None, .None}, // 1 to 3
	.Zone_Name  = {"timeZoneName", .Short, .Long_Generic},
}

@(private="file", rodata)
METHODS := [?]Method {
	{"formatRange", date_format_range, 2},
	{"formatRangeToParts", date_format_range_parts, 2},
	{"formatToParts", date_format_parts, 1},
	{"resolvedOptions", date_format_options, 0},
}

@(private)
date_time_format_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	f := service_add(vm, intl, "DateTimeFormat", "Intl.DateTimeFormat", date_format_make, .Date_Time_Format, METHODS[:]) or_return
	vm.names[.Date_Time_Format_Class] = object_value(f)
	return getter_add(vm, vm.protos[.Date_Time_Format], "format", date_format_getter)
}

// -- Options --

// https://402.ecma-international.org/12.0/#sec-createdatetimeformat
// `followed` gets the keys of the tag that were followed. `zone` is that of a Temporal.ZonedDateTime.
@(private="file")
date_rules_read :: proc "contextless" (vm: ^VM, locales, given: Value, needs, defaults: Date_Needs, zone: Zone, followed: ^[64]u8) -> (r: Date_Rules, found: Found_Locale, size: int, ok: bool) {
	r.needs, r.defaults, r.is_zoned = needs, defaults, zone != .None
	list := locales_read(vm, locales) or_return
	options := options_coerce(vm, given) or_return
	is_lookup := option_matcher(vm, options) or_return
	calendar_buffer: [16]u8
	calendar := option_type(vm, options, "calendar", calendar_buffer[:]) or_return
	system := option_system(vm, options) or_return
	hour_12 := option_get(vm, options, "hour12") or_return
	wants_12 := to_boolean(hour_12)
	cycle := Hour_Cycle(option_among(vm, options, "hourCycle", CYCLES[1:]) or_return)

	extension: string
	found, extension = locale_find(list, is_lookup)
	put :: proc "contextless" (followed: ^[64]u8, size: ^int, key, value: string) {
		size^ += copy(followed[size^:], key)
		size^ += copy(followed[size^:], value)
	}
	if calendar != "" && calendar_known(calendar) {
		r.is_iso = calendar == "iso8601"
	}
	if value, _ := extension_value(extension, "ca"); calendar_known(value) {
		is_iso := value == "iso8601"
		if !calendar_known(calendar) {
			r.is_iso = is_iso
		}
		if r.is_iso == is_iso {
			put(followed, &size, "-ca-", value)
		}
	}
	r.cycle = cycle
	if hour_12 != UNDEFINED {
		r.cycle = .H12 if wants_12 else .H23
	}
	if value, _ := extension_value(extension, "hc"); value != "" {
		for text, i in CYCLES {
			if text == value && hour_12 == UNDEFINED && (cycle == .None || cycle == Hour_Cycle(i)) {
				r.cycle = Hour_Cycle(i)
				put(followed, &size, "-hc-", text)
			}
		}
	}
	if r.cycle == .None {
		r.cycle = .H12
	}
	r.zero = system
	if value, _ := extension_value(extension, "nu"); value != "" {
		if zero := system_zero(value); zero != 0 && (system == 0 || system == zero) {
			r.zero = zero
			put(followed, &size, "-nu-", value)
		}
	}
	if r.zero == 0 {
		r.zero = '0'
	}

	r.zone = zone
	zone_given := option_get(vm, options, "timeZone") or_return
	if zone_given == UNDEFINED {
		if zone == .None {
			r.zone = zone_system(vm)
		}
	} else {
		if zone != .None {
			throw_type(vm, "A ZonedDateTime has its own time zone")
			return
		}
		text := ascii_text(vm, to_string(vm, zone_given) or_return) or_return
		r.zone = zone_named(vm, text) or_return
	}
	for &option, field in FIELD_OPTIONS {
		if field == .Fraction {
			v := option_get(vm, options, option.name) or_return
			r.given[field] = Look(option_number(vm, v, option.name, 1, 3, 0) or_return)
		} else {
			which := option_among(vm, options, option.name, LOOKS[int(option.first):][:int(option.last) - int(option.first) + 1]) or_return
			r.given[field] = Look(which + int(option.first) - 1) if which > 0 else .None
		}
	}
	@(static, rodata)
	MATCHERS := [?]string{"best fit", "basic"}
	option_text(vm, options, "formatMatcher", MATCHERS[:], 0) or_return // There is only one way to find a pattern.
	r.date_style = Date_Style(option_among(vm, options, "dateStyle", STYLES[1:]) or_return)
	r.time_style = Date_Style(option_among(vm, options, "timeStyle", STYLES[1:]) or_return)
	if r.date_style != .None || r.time_style != .None {
		switch {
		case r.given != {}:
			throw_type(vm, "dateStyle and timeStyle cannot be used with other fields")
			return
		case needs == .Date && r.time_style != .None:
			throw_type(vm, "timeStyle cannot be used for a date")
			return
		case needs == .Time && r.date_style != .None:
			throw_type(vm, "dateStyle cannot be used for a time")
			return
		}
	}
	return r, found, size, true
}

@(private="file")
calendar_known :: proc "contextless" (name: string) -> bool {
	return name == "gregory" || name == "iso8601"
}

// -- What a time shows --

@(private="file")
Time_Kind :: enum {
	Number, // of a Date
	Instant,
	Zoned, // cannot be written, but the kinds of both ends of a range are compared first
	Plain_Date,
	Plain_Time,
	Plain_Date_Time,
	Plain_Year_Month,
	Plain_Month_Day,
}

// Of each kind what makes it whole. That is there if the options ask for nothing that it has.
// https://tc39.es/proposal-temporal/#sec-getdatetimeformat
@(private="file", rodata)
KIND_FIELDS := [Time_Kind]bit_set[Date_Field] {
	.Number           = DATE_SHOWN + TIME_SHOWN,
	.Instant          = DATE_SHOWN + TIME_SHOWN,
	.Zoned            = {},
	.Plain_Date       = DATE_SHOWN,
	.Plain_Time       = TIME_SHOWN,
	.Plain_Date_Time  = DATE_SHOWN + TIME_SHOWN,
	.Plain_Year_Month = {.Year, .Month},
	.Plain_Month_Day  = {.Month, .Day},
}

@(private="file") DEFAULTS :: bit_set[Date_Field]{.Year, .Month, .Day, .Hour, .Minute, .Second}

@(private="file")
shown_find :: proc "contextless" (vm: ^VM, r: ^Date_Rules, kind: Time_Kind) -> (s: Shown, ok: bool) {
	fields := KIND_FIELDS[kind]
	is_plain := kind > .Zoned
	if r.date_style != .None || r.time_style != .None {
		s = style_shown(r)
		if !shows(&s, fields) {
			return s, throw_type(vm, "The style has nothing that this can show")
		}
	} else {
		s = r.given
		defaults := DEFAULTS & fields
		if kind == .Number {
			switch r.needs {
			case .Any:
			case .Date: fields = DATE_SHOWN
			case .Time: fields = TIME_SHOWN
			}
			switch r.defaults {
			case .Any:
			case .Date: defaults &= DATE_SHOWN
			case .Time: defaults &= TIME_SHOWN
			}
		}
		if !shows(&s, fields) {
			if is_plain && shows(&s, DATE_SHOWN + TIME_SHOWN) {
				return s, throw_type(vm, "The options have nothing that this can show")
			}
			for field in defaults {
				s[field] = .Numeric
			}
			if r.is_zoned && s[.Zone_Name] == .None {
				s[.Zone_Name] = .Short
			}
		}
	}
	if is_plain {
		if .Year in fields {
			fields += {.Era}
		}
		for &look, field in s {
			if field not_in fields {
				look = .None
			}
		}
	}

	// How these are written next to each other
	if s[.Hour] != .None {
		if r.cycle >= .H23 {
			s[.Hour], s[.Day_Period] = .Two_Digit, .None
		}
		if s[.Minute] != .None {
			s[.Minute] = .Two_Digit
		}
	}
	if s[.Minute] != .None && s[.Second] != .None {
		s[.Minute], s[.Second] = .Two_Digit, .Two_Digit
	} else {
		if s[.Minute] != .None && s[.Hour] == .None {
			s[.Minute] = .Numeric
		}
		if s[.Second] != .None {
			s[.Second] = .Numeric
		}
	}
	return s, true
}

// "dateFormats" and "timeFormats" of cldr-dates-full/main/en/ca-gregorian.json
@(private="file")
style_shown :: proc "contextless" (r: ^Date_Rules) -> (s: Shown) {
	if r.date_style != .None {
		s[.Year], s[.Month], s[.Day] = .Numeric, .Long, .Numeric
		#partial switch r.date_style {
		case .Full:   s[.Weekday] = .Long
		case .Medium: s[.Month] = .Short
		case .Short:
			s[.Month] = .Numeric
			s[.Year] = .Numeric if r.is_iso else .Two_Digit
		}
	}
	if r.time_style != .None {
		s[.Hour], s[.Minute] = .Numeric, .Two_Digit
		if r.time_style != .Short {
			s[.Second] = .Two_Digit
		}
		#partial switch r.time_style {
		case .Full: s[.Zone_Name] = .Long
		case .Long: s[.Zone_Name] = .Short
		}
	}
	return
}

// -- Times --

@(private="file")
Time_Given :: struct {
	kind:     Time_Kind,
	calendar: Calendar,
	number:   f64,
	ns:       i128, // of all others. If the kind has no time zone, as in UTC
}

// https://tc39.es/proposal-temporal/#sec-todatetimeformattable
@(private="file")
time_read :: proc "contextless" (vm: ^VM, v: Value) -> (t: Time_Given, ok: bool) {
	if is_object(v) {
		o := as_object(v)
		#partial switch o.kind {
		case .Zoned_Date_Time:
			return {kind = .Zoned}, true
		case .Instant:
			return {kind = .Instant, ns = (^Instant)(o).ns}, true
		case .Plain_Date, .Plain_Time, .Plain_Date_Time, .Plain_Year_Month, .Plain_Month_Day:
			plain := (^Plain)(o).t
			t.calendar = plain.calendar
			#partial switch o.kind {
			case .Plain_Date:       t.kind = .Plain_Date
			case .Plain_Time:       t.kind = .Plain_Time
			case .Plain_Date_Time:  t.kind = .Plain_Date_Time
			case .Plain_Year_Month: t.kind = .Plain_Year_Month
			case .Plain_Month_Day:  t.kind = .Plain_Month_Day
			}
			if t.kind == .Plain_Time {
				plain.date = {1970, 1, 1}
			} else if t.kind != .Plain_Date_Time {
				plain.time = NS_PER_DAY / 2
			}
			t.ns = date_time_ns(plain)
			return t, true
		}
	}
	t.number = to_number(vm, v) or_return
	return t, true
}

// https://tc39.es/proposal-temporal/#sec-temporal-handledatetimevalue
@(private="file")
date_text :: proc "contextless" (vm: ^VM, r: ^Date_Rules, first: Time_Given, last: Maybe(Time_Given), wants_parts: bool) -> (result: Value, ok: bool) {
	first := first
	end: Maybe(i128)
	if other, is_range := last.?; is_range {
		if other.kind != first.kind {
			return UNDEFINED, throw_type(vm, "The ends of a range must be of the same type")
		}
		time_check(vm, r, &first) or_return
		time_check(vm, r, &other) or_return
		end = other.ns
	} else {
		time_check(vm, r, &first) or_return
	}
	l := Date_Look{zone = r.zone, zero = r.zero, cycle = r.cycle, is_iso = r.is_iso}
	l.shown = shown_find(vm, r, first.kind) or_return
	if first.kind > .Zoned {
		l.zone = .Utc
	}
	return date_write(vm, &l, first.ns, end, wants_parts)
}

@(private="file")
time_check :: proc "contextless" (vm: ^VM, r: ^Date_Rules, t: ^Time_Given) -> bool {
	is_same := t.calendar == (.Iso8601 if r.is_iso else .Gregory)
	#partial switch t.kind {
	case .Number:
		number := time_clip(t.number)
		if number != number {
			return throw_range(vm, "Invalid time value")
		}
		t.ns = i128(i64(number)) * i128(UNIT_NS[.Millisecond])
	case .Zoned:
		return throw_type(vm, "A ZonedDateTime is formatted by its own toLocaleString")
	case .Plain_Year_Month, .Plain_Month_Day: // Whether one is a whole one of another calendar depends on the day.
		return is_same || throw_range(vm, "The calendar is not that of the format")
	}
	return is_same || t.calendar == .Iso8601 || throw_range(vm, "The calendar is not that of the format")
}

// Date.prototype.toLocaleString, toLocaleDateString and toLocaleTimeString. Without arguments there is nothing to read.
// https://402.ecma-international.org/12.0/#sup-date.prototype.tolocalestring
// https://402.ecma-international.org/12.0/#sup-date.prototype.tolocaledatestring
// https://402.ecma-international.org/12.0/#sup-date.prototype.tolocaletimestring
@(private)
date_locale_text :: proc "contextless" (vm: ^VM, t: f64, args: []Value, needs: Date_Needs) -> (result: Value, ok: bool) {
	r := locale_rules(vm, args, needs, needs, .None) or_return
	return date_text(vm, &r, {number = t}, nil, false)
}

// The same of all that Temporal has but Duration
// https://tc39.es/proposal-temporal/#sup-temporal.plaindate.prototype.tolocalestring, and those next to it
@(private)
temporal_locale_text :: proc "contextless" (vm: ^VM, v: Value, args: []Value) -> (result: Value, ok: bool) {
	if o := as_object(v); o.kind == .Zoned_Date_Time {
		z := (^Zoned)(o)^
		r := locale_rules(vm, args, .Any, .Any, z.zone) or_return
		return date_text(vm, &r, {kind = .Instant, calendar = z.calendar, ns = z.ns}, nil, false)
	}
	t := time_read(vm, v) or_return
	needs := Date_Needs.Date
	#partial switch t.kind {
	case .Plain_Time:                needs = .Time
	case .Plain_Date_Time, .Instant: needs = .Any
	}
	r := locale_rules(vm, args, needs, needs, .None) or_return
	return date_text(vm, &r, t, nil, false)
}

@(private="file")
locale_rules :: proc "contextless" (vm: ^VM, args: []Value, needs, defaults: Date_Needs, zone: Zone) -> (r: Date_Rules, ok: bool) {
	if arg(args, 0) == UNDEFINED && arg(args, 1) == UNDEFINED {
		return {
			zone = zone if zone != .None else zone_system(vm), zero = '0', cycle = .H12, needs = needs, defaults = defaults,
			is_zoned = zone != .None,
		}, true
	}
	followed: [64]u8
	r, _, _ = date_rules_read(vm, arg(args, 0), arg(args, 1), needs, defaults, zone, &followed) or_return
	return r, true
}

// -- The class --

// https://402.ecma-international.org/12.0/#sec-intl.datetimeformat
@(private="file")
date_format_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	proto := proto_for(vm, new_target, .Date_Time_Format) or_return
	keep(vm, object_value(proto)) // Reading the options may take it from what it was found in.
	followed: [64]u8
	r, found, size := date_rules_read(vm, arg(args, 0), arg(args, 1), .Any, .Date, .None, &followed) or_return
	d := service_new(vm, Date_Time_Format, .Date_Time_Format, proto) or_return
	d.rules = r
	d.locale = locale_name(vm, found, string(followed[:size])) or_return
	return service_chain(vm, d, new_target, this, .Date_Time_Format_Class)
}

@(private="file")
date_format_this :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Date_Time_Format, ok: bool) {
	return service_this(vm, Date_Time_Format, this, .Date_Time_Format, "DateTimeFormat")
}

// https://402.ecma-international.org/12.0/#sec-intl.datetimeformat.prototype.format
@(private="file")
date_format_getter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := date_format_this(vm, service_unwrap(vm, this, .Date_Time_Format, .Date_Time_Format_Class) or_return) or_return
	if d.bound == UNDEFINED {
		keep(vm, object_value(d))
		d.bound = native_with(vm, date_format_bound, 1, object_value(d)) or_return
	}
	return d.bound, true
}

// https://402.ecma-international.org/12.0/#sec-datetime-format-functions
@(private="file")
date_format_bound :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return date_format_one(vm, vm.callee.data[0], arg(args, 0), false)
}

// https://402.ecma-international.org/12.0/#sec-Intl.DateTimeFormat.prototype.formatToParts
@(private="file")
date_format_parts :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return date_format_one(vm, this, arg(args, 0), true)
}

@(private="file")
date_format_one :: proc "contextless" (vm: ^VM, this, v: Value, wants_parts: bool) -> (result: Value, ok: bool) {
	d := date_format_this(vm, this) or_return
	t := Time_Given{number = f64(clock_read(vm))} if v == UNDEFINED else time_read(vm, v) or_return
	return date_text(vm, &d.rules, t, nil, wants_parts)
}

// https://402.ecma-international.org/12.0/#sec-intl.datetimeformat.prototype.formatRange
@(private="file")
date_format_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return date_format_two(vm, this, args, false)
}

// https://402.ecma-international.org/12.0/#sec-Intl.DateTimeFormat.prototype.formatRangeToParts
@(private="file")
date_format_range_parts :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return date_format_two(vm, this, args, true)
}

@(private="file")
date_format_two :: proc "contextless" (vm: ^VM, this: Value, args: []Value, wants_parts: bool) -> (result: Value, ok: bool) {
	d := date_format_this(vm, this) or_return
	if arg(args, 0) == UNDEFINED || arg(args, 1) == UNDEFINED {
		return UNDEFINED, throw_type(vm, "A range needs a start and an end")
	}
	first := time_read(vm, args[0]) or_return
	last := time_read(vm, args[1]) or_return
	return date_text(vm, &d.rules, first, last, wants_parts)
}

// https://402.ecma-international.org/12.0/#sec-intl.datetimeformat.prototype.resolvedoptions
@(private="file")
date_format_options :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := date_format_this(vm, service_unwrap(vm, this, .Date_Time_Format, .Date_Time_Format_Class) or_return) or_return
	keep(vm, object_value(d))
	o := plain_new(vm)
	(o != nil) or_return
	s := shown_find(vm, &d.rules, .Number) or_return
	value_add(vm, o, "locale", d.locale, PLAIN) or_return
	option_put(vm, o, "calendar", "iso8601" if d.is_iso else "gregory") or_return
	option_put(vm, o, "numberingSystem", system_name(d.zero)) or_return
	zone := zone_text(vm, d.zone) or_return
	value_add(vm, o, "timeZone", zone, PLAIN) or_return
	if s[.Hour] != .None {
		option_put(vm, o, "hourCycle", CYCLES[d.cycle]) or_return
		value_add(vm, o, "hour12", bool_value(d.cycle <= .H12), PLAIN) or_return
	}
	if d.date_style != .None || d.time_style != .None {
		if d.date_style != .None {
			option_put(vm, o, "dateStyle", STYLES[d.date_style]) or_return
		}
		if d.time_style != .None {
			option_put(vm, o, "timeStyle", STYLES[d.time_style]) or_return
		}
		return object_value(o), true
	}
	for look, field in s {
		switch {
		case look == .None:
		case field == .Fraction: value_add(vm, o, FIELD_OPTIONS[field].name, int_value(i32(look)), PLAIN) or_return
		case:                    option_put(vm, o, FIELD_OPTIONS[field].name, LOOKS[look]) or_return
		}
	}
	return object_value(o), true
}
