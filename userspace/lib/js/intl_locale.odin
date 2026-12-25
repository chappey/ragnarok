#+vet !unused-procedures
package js

/*
Intl.Locale: https://402.ecma-international.org/12.0/#locale-objects

A language tag and its parts, whether there is anything here for that language or not. All of it is in the tag, so that is all
that is kept. The methods that say what is usual somewhere, such as getWeekInfo, are from the draft for the next edition:
https://tc39.es/ecma402/. There is no getTimeZones, as lib:time does not know which zones a country has.
*/

@(private="file")
Locale_Field :: enum u8 {
	Base_Name,
	Language,
	Script,
	Region,
	Variants,
	Calendar, // from here on keys of the extension
	Collation,
	First_Day,
	Hour_Cycle,
	Case_First,
	Numeric,
	Numbering_System,
}

@(private="file", rodata)
FIELD_NAMES := [Locale_Field]string {
	.Base_Name = "baseName", .Language = "language", .Script = "script", .Region = "region", .Variants = "variants",
	.Calendar = "calendar", .Collation = "collation", .First_Day = "firstDayOfWeek", .Hour_Cycle = "hourCycle",
	.Case_First = "caseFirst", .Numeric = "numeric", .Numbering_System = "numberingSystem",
}

@(private="file", rodata)
FIELD_KEYS := [Locale_Field]string {
	.Base_Name = "", .Language = "", .Script = "", .Region = "", .Variants = "", .Calendar = "ca", .Collation = "co",
	.First_Day = "fw", .Hour_Cycle = "hc", .Case_First = "kf", .Numeric = "kn", .Numbering_System = "nu",
}

@(private="file", rodata)
METHODS := [?]Method {
	{"maximize", locale_maximize, 0},
	{"minimize", locale_minimize, 0},
	{"toString", locale_to_string, 0},
	{"getTextInfo", locale_text_info, 0},
	{"getWeekInfo", locale_week_info, 0},
}

@(private="file", rodata)
LIST_METHODS := [?]Method {
	{"getCalendars", locale_list, 0}, {"getCollations", locale_list, 0}, {"getHourCycles", locale_list, 0},
	{"getNumberingSystems", locale_list, 0},
}

@(private)
locale_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	proto := vm.protos[.Locale]
	f := class_make(vm, "Locale", locale_make, 1, .Locale, METHODS[:]) or_return
	tag_add(vm, proto, "Intl.Locale") or_return
	for name, field in FIELD_NAMES {
		getter_add(vm, proto, name, locale_field, nil, int(field)) or_return
	}
	for field, i in ([len(LIST_METHODS)]Locale_Field{.Calendar, .Collation, .Hour_Cycle, .Numbering_System}) {
		methods_add(vm, proto, LIST_METHODS[i:i + 1], int(field)) or_return
	}
	return value_add(vm, intl, "Locale", object_value(f), HIDDEN)
}

@(private="file")
locale_this :: proc "contextless" (vm: ^VM, this: Value) -> (tag: string, ok: bool) {
	l := service_this(vm, Intl_Service, this, .Locale, "Locale") or_return
	return locale_text(l), true
}

// It is part of a string that the object keeps.
@(private="file")
locale_text :: proc "contextless" (l: ^Intl_Service) -> string {
	s := as_string(l.locale)
	return string(narrow(s)[:s.length])
}

// -- What a tag is made of --

@(private="file")
Tag_Parts :: struct {
	base, language, script, region, variants: string, // "" if there is none
	rest:                                     string, // the extensions, with a `-` in front
}

@(private="file")
tag_split :: proc "contextless" (tag: string) -> (p: Tag_Parts) {
	size, first := 0, -1 // `first` is where the first variant is.
	for rest := tag; rest != ""; {
		part := record_next(&rest, '-')
		if len(part) == 1 {
			break
		}
		from := size + int(size > 0)
		switch {
		case from == 0:                     p.language = part
		case first >= 0: // another one
		case is_part(part, 4, 4, .Letters): p.script = part
		case len(part) <= 3:                p.region = part
		case:                               first = from
		}
		size = from + len(part)
	}
	p.base, p.rest = tag[:size], tag[size:]
	if first >= 0 {
		p.variants = tag[first:size]
	}
	return
}

// A text that is put together before it is read as a tag. One that gets too long is not cut, but wrong.
@(private="file")
Tag_Text :: struct {
	buffer: [TAG_MOST + 1]u8,
	size:   int,
}

@(private="file")
tag_put :: proc "contextless" (t: ^Tag_Text, texts: ..string) {
	for text in texts {
		t.size += copy(t.buffer[t.size:], text)
	}
}

// With the same part behind a `-`, if there is one
@(private="file")
tag_part :: proc "contextless" (t: ^Tag_Text, part: string) {
	if part != "" {
		tag_put(t, "-", part)
	}
}

// The canonical form of that, as a string
@(private="file")
tag_done :: proc "contextless" (vm: ^VM, t: ^Tag_Text) -> (v: Value, ok: bool) {
	s := string_new(vm, string(t.buffer[:t.size]))
	(s != nil) or_return
	return tag_canonical(vm, s)
}

@(private="file")
tag_canonical :: proc "contextless" (vm: ^VM, s: ^String) -> (v: Value, ok: bool) {
	burn(vm, 16) or_return
	t: Language_Tag
	if !tag_read(&t, s) {
		return UNDEFINED, throw_range(vm, "Incorrect locale information provided")
	}
	made := string_new(vm, string(t.out[:t.out_size]))
	return string_value(made), made != nil
}

@(private="file")
locale_new :: proc "contextless" (vm: ^VM, tag: Value, proto: ^Object) -> (v: Value, ok: bool) {
	keep(vm, tag)
	l := service_new(vm, Intl_Service, .Locale, proto) or_return
	l.locale = tag
	return object_value(l), true
}

// -- Making one --

// An option that takes the place of a part of the tag, in small letters
@(private="file")
option_part :: proc "contextless" (vm: ^VM, options: Value, field: Locale_Field, usual: string, buffer: []u8) -> (part: string, ok: bool) {
	v := option_get(vm, options, FIELD_NAMES[field]) or_return
	if v == UNDEFINED {
		return usual, true
	}
	s := to_string(vm, v) or_return
	is_right := int(s.length) <= len(buffer) && s.length > 0
	if is_right {
		for i in 0 ..< int(s.length) {
			c := unit_at(s, i)
			if c >= 'A' && c <= 'Z' {
				c += 32
			}
			is_right &= c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-'
			buffer[i] = u8(c)
		}
		part = string(buffer[:s.length])
		#partial switch field {
		case .Language: is_right &= is_language(part)
		case .Script:   is_right &= is_part(part, 4, 4, .Letters)
		case .Region:   is_right &= is_region(part)
		case .Variants:
			is_right &= part[len(part) - 1] != '-'
			for rest := part; rest != "" && is_right; {
				is_right = is_variant(record_next(&rest, '-'))
			}
		}
	}
	return part, is_right || throw_range(vm, "Invalid value for the option %s", FIELD_NAMES[field])
}

@(private="file", rodata) DAYS := [?]string{"sun", "mon", "tue", "wed", "thu", "fri", "sat", "sun"}
@(private="file", rodata) CYCLES := [?]string{"h11", "h12", "h23", "h24"}
@(private="file", rodata) CASES := [?]string{"upper", "lower", "false"}

/*
https://tc39.es/ecma402/#sec-Intl.Locale
https://tc39.es/ecma402/#sec-updatelanguageid
https://tc39.es/ecma402/#sec-makelocalerecord
A tag is put together with the options in front, as of two keys with the same name the first one counts, and is read again.
*/
@(private="file")
locale_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	new_target := vm.new_target
	if new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor Intl.Locale requires 'new'")
	}
	proto := proto_for(vm, new_target, .Locale) or_return
	keep(vm, object_value(proto))
	given := arg(args, 0)
	if !is_string(given) && !is_object(given) {
		return UNDEFINED, throw_type(vm, "A locale has to be a string or an object")
	}
	if is_object(given) && as_object(given).kind == .Locale {
		given = (^Intl_Service)(as_object(given)).locale
	}
	s := to_string(vm, given) or_return
	keep(vm, string_value(s))
	options := options_coerce(vm, arg(args, 1)) or_return
	keep(vm, options)
	tag := tag_canonical(vm, s) or_return
	keep(vm, tag)
	if options == UNDEFINED {
		return locale_new(vm, tag, proto)
	}

	text := string(narrow(as_string(tag))[:as_string(tag).length])
	p := tag_split(text)
	parts: [4][TAG_MOST]u8
	t: Tag_Text
	tag_put(&t, option_part(vm, options, .Language, p.language, parts[0][:]) or_return)
	tag_part(&t, option_part(vm, options, .Script, p.script, parts[1][:]) or_return)
	tag_part(&t, option_part(vm, options, .Region, p.region, parts[2][:]) or_return)
	tag_part(&t, option_part(vm, options, .Variants, p.variants, parts[3][:]) or_return)

	wishes: Tag_Text
	for field in ([7]Locale_Field{.Calendar, .Collation, .First_Day, .Hour_Cycle, .Case_First, .Numeric, .Numbering_System}) {
		name := FIELD_NAMES[field]
		v := option_get(vm, options, name) or_return
		if v == UNDEFINED {
			continue
		}
		buffer: [TAG_MOST]u8
		value: string
		if field == .Numeric {
			value = "true" if to_boolean(v) else "false"
		} else {
			wish := to_string(vm, v) or_return
			#partial switch field {
			case .Hour_Cycle, .Case_First:
				texts := CYCLES[:] if field == .Hour_Cycle else CASES[:]
				which := text_index(string_value(wish), texts)
				if which < 0 {
					return UNDEFINED, throw_range(vm, "Invalid value for the option %s", name)
				}
				value = texts[which]
			case:
				if digit := unit_at(wish, 0) if wish.length == 1 else 0; field == .First_Day && digit >= '0' && digit <= '7' {
					value = DAYS[digit - '0']
				} else {
					value = type_read(vm, wish, name, buffer[:]) or_return
				}
			}
		}
		tag_put(&wishes, "-", FIELD_KEYS[field], "-", value)
	}

	from, to := extension_find(p.rest)
	extension := p.rest[from:to]
	if wishes.size > 0 || extension != "" {
		tag_put(&t, "-u")
		at := 0 // The attributes come before the keys.
		for at < len(extension) {
			tail := extension[at + 1:]
			attribute := record_next(&tail, '-')
			if len(attribute) < 3 {
				break
			}
			at += 1 + len(attribute)
		}
		tag_put(&t, extension[:at], string(wishes.buffer[:wishes.size]), extension[at:])
		tag_put(&t, p.rest[:from - 2] if extension != "" else "", p.rest[to:] if extension != "" else p.rest)
	} else {
		tag_put(&t, p.rest)
	}
	return locale_new(vm, tag_done(vm, &t) or_return, proto)
}

// -- Its fields --

// https://402.ecma-international.org/12.0/#sec-properties-of-intl-locale-prototype-object
@(private="file")
locale_field :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	tag := locale_this(vm, this) or_return
	field := Locale_Field(as_int(vm.callee.data[0]))
	text, has := field_of(tag, field)
	if field == .Numeric {
		return bool_value(has && text == ""), true
	}
	if !has {
		return UNDEFINED, true
	}
	s := string_new(vm, text)
	return string_value(s), s != nil
}

@(private="file")
field_of :: proc "contextless" (tag: string, field: Locale_Field) -> (text: string, has: bool) {
	p := tag_split(tag)
	#partial switch field {
	case .Base_Name: text = p.base
	case .Language:  text = p.language
	case .Script:    text = p.script
	case .Region:    text = p.region
	case .Variants:  text = p.variants
	case:
		from, to := extension_find(tag)
		return extension_value(tag[from:to], FIELD_KEYS[field])
	}
	return text, text != ""
}

// https://402.ecma-international.org/12.0/#sec-Intl.Locale.prototype.toString
@(private="file")
locale_to_string :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	l := service_this(vm, Intl_Service, this, .Locale, "Locale") or_return
	return l.locale, true
}

// -- What is likely --

// The value of a table of intl_locale_data.odin for a key, which can be two texts
@(private="file")
table_value :: proc "contextless" (table, key: string, more := "") -> string {
	for rest := table; rest != ""; {
		keys := record_next(&rest)
		value := record_next(&keys, ' ')
		for keys != "" {
			k := record_next(&keys, ',')
			if len(k) == len(key) + len(more) && k[:len(key)] == key && k[len(key):] == more {
				return value
			}
		}
	}
	return ""
}

// Fills in what a tag leaves out. False for a language that is not known, which stays as it is.
// https://www.unicode.org/reports/tr35/#Likely_Subtags
@(private="file")
likely_add :: proc "contextless" (p: Tag_Parts) -> (full: Tag_Parts, ok: bool) {
	full = p
	if full.script == "Zzzz" {
		full.script = ""
	}
	if full.region == "ZZ" {
		full.region = ""
	}
	language, script, region := full.language, full.script, full.region
	if language != "und" {
		if script != "" && region != "" {
			return full, true
		}
		usual := table_value(LIKELY_OF_LANGUAGE, language)
		if usual == "" {
			return p, false
		}
		if script == "" {
			full.script = table_value(LIKELY_OF_LANGUAGE_REGION, language, region) if region != "" else ""
			full.script = full.script if full.script != "" else usual[:4]
		}
		if region == "" {
			full.region = table_value(LIKELY_OF_LANGUAGE_SCRIPT, language, script) if script != "" else ""
			full.region = full.region if full.region != "" else usual[4:]
		}
		return full, true
	}
	full.language = "en"
	if script != "" {
		found := table_value(LIKELY_OF_SCRIPT_REGION, script, region) if region != "" else ""
		of_script := table_value(LIKELY_OF_SCRIPT, script)
		if found == "" && of_script != "" {
			found = of_script[:2]
		}
		if found != "" {
			full.language = found
		}
		if region == "" {
			full.region = of_script[2:] if of_script != "" else "US"
		}
		return full, true
	}
	full.script = "Latn"
	if region == "" {
		full.region = "US"
	} else if found := table_value(LIKELY_OF_REGION, region); found != "" {
		full.language, full.script = found[:2], found[2:]
	}
	return full, true
}

@(private="file")
locale_from_parts :: proc "contextless" (vm: ^VM, p: ^Tag_Parts) -> (result: Value, ok: bool) {
	t: Tag_Text
	tag_put(&t, p.language)
	tag_part(&t, p.script)
	tag_part(&t, p.region)
	tag_part(&t, p.variants)
	tag_put(&t, p.rest)
	return locale_new(vm, tag_done(vm, &t) or_return, vm.protos[.Locale])
}

@(private="file") LIKELY_COST :: 200 // of going through the tables

// https://402.ecma-international.org/12.0/#sec-Intl.Locale.prototype.maximize
@(private="file")
locale_maximize :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := tag_split(locale_this(vm, this) or_return)
	burn(vm, LIKELY_COST) or_return
	full, _ := likely_add(p)
	return locale_from_parts(vm, &full)
}

// https://402.ecma-international.org/12.0/#sec-Intl.Locale.prototype.minimize
@(private="file")
locale_minimize :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := tag_split(locale_this(vm, this) or_return)
	burn(vm, 4 * LIKELY_COST) or_return
	full, is_known := likely_add(p)
	if is_known {
		tries := [3]Tag_Parts{full, full, full}
		tries[0].script, tries[0].region = "", ""
		tries[1].script = ""
		tries[2].region = ""
		for &less in tries {
			if again, found := likely_add(less); found && again == full {
				return locale_from_parts(vm, &less)
			}
		}
	}
	return locale_from_parts(vm, &full)
}

// -- What is usual where --

// The region of a tag, and one that counts before it if the tag has the key `rg`
// https://tc39.es/ecma402/#sec-regionpreference
@(private="file")
regions_of :: proc "contextless" (tag: string, buffer: ^[2][3]u8) -> (regions: [2]string) {
	p := tag_split(tag)
	regions[0] = region_of_key(tag, "rg", &buffer[0])
	regions[1] = p.region
	if regions[1] == "" {
		regions[1] = region_of_key(tag, "sd", &buffer[1])
	}
	if regions[1] == "" {
		full, _ := likely_add(p)
		regions[1] = full.region if full.region != "" else "001"
	}
	return
}

// The country of such a value, which is one of its parts: "gbsct" for Scotland
// https://tc39.es/ecma402/#sec-canonicalunicodesubdivision
@(private="file")
region_of_key :: proc "contextless" (tag, key: string, buffer: ^[3]u8) -> string {
	from, to := extension_find(tag)
	value, _ := extension_value(tag[from:to], key)
	if value == "" {
		return ""
	}
	size := 3 if value[0] <= '9' else 2
	if !is_part(value, size + 1, size + 4, .Both) || !is_region(value[:size]) {
		return ""
	}
	for i in 0 ..< size {
		buffer[i] = value[i] - 32 if value[i] >= 'a' else value[i]
	}
	return string(buffer[:size])
}

@(private="file")
list_new :: proc "contextless" (vm: ^VM, texts: ..string) -> (result: Value, ok: bool) {
	list := array_new(vm)
	(list != nil) or_return
	for text in texts {
		s := string_new(vm, text)
		(s != nil && array_push(vm, list, string_value(s))) or_return
	}
	return object_value(list), true
}

// https://tc39.es/ecma402/#sec-calendarsoflocale
// https://tc39.es/ecma402/#sec-collationsoflocale
// https://tc39.es/ecma402/#sec-hourcyclesoflocale
// https://tc39.es/ecma402/#sec-numberingsystemsoflocale
@(private="file")
locale_list :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	tag := locale_this(vm, this) or_return
	field := Locale_Field(as_int(vm.callee.data[0]))
	if value, has := field_of(tag, field); has {
		return list_new(vm, value)
	}
	#partial switch field {
	case .Calendar: return list_new(vm, "gregory")
	case .Collation: // Our own Collator has only the usual one.
		if tag_split(tag).language == "en" {
			return list_new(vm)
		}
		return list_new(vm, "emoji", "eor")
	case .Hour_Cycle:
		burn(vm, 2 * LIKELY_COST) or_return
		buffer: [2][3]u8
		for region in regions_of(tag, &buffer) {
			cycle := table_value(HOUR_CYCLES, tag_split(tag).language, region)
			if cycle == "" {
				cycle = table_value(HOUR_CYCLES, region)
			}
			if cycle != "" {
				return list_new(vm, cycle)
			}
		}
		return list_new(vm, "h23")
	}
	return list_new(vm, "latn")
}

// https://tc39.es/ecma402/#sec-Intl.Locale.prototype.getTextInfo
@(private="file")
locale_text_info :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := tag_split(locale_this(vm, this) or_return)
	burn(vm, LIKELY_COST) or_return
	if p.script == "" {
		p, _ = likely_add(p)
	}
	o := plain_new(vm)
	(o != nil) or_return
	if direction := table_value(SCRIPT_DIRECTIONS, p.script); direction != "" {
		return object_value(o), option_put(vm, o, "direction", direction)
	}
	return object_value(o), value_add(vm, o, "direction", UNDEFINED, PLAIN)
}

// https://tc39.es/ecma402/#sec-Intl.Locale.prototype.getWeekInfo
// https://tc39.es/ecma402/#sec-weekinfooflocale
@(private="file")
locale_week_info :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	tag := locale_this(vm, this) or_return
	burn(vm, 2 * LIKELY_COST) or_return
	start, weekend := "1", ""
	buffer: [2][3]u8
	for region in regions_of(tag, &buffer) {
		starts := table_value(WEEK_STARTS, region)
		weekend = table_value(WEEKENDS, region)
		if starts != "" || weekend != "" {
			start = starts if starts != "" else start
			break
		}
	}
	first := int(start[0] - '0')
	if day, has := field_of(tag, .First_Day); has {
		for name, i in DAYS {
			if i > 0 && name == day {
				first = i
			}
		}
	}
	from, to := 6, 7
	if weekend != "" {
		from, to = int(weekend[0] - '0'), int(weekend[1] - '0')
	}
	o := plain_new(vm)
	(o != nil) or_return
	value_add(vm, o, "firstDay", int_value(i32(first)), PLAIN) or_return
	days := array_new(vm)
	(days != nil) or_return
	for day in from ..= to {
		array_push(vm, days, int_value(i32(day))) or_return
	}
	return object_value(o), value_add(vm, o, "weekend", object_value(days), PLAIN)
}
