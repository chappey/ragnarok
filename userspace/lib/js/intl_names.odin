#+vet !unused-procedures
package js

/*
Intl.DisplayNames: https://402.ecma-international.org/12.0/#intl-displaynames-objects

The names of languages, regions and so on. For a code that has none here a script gets the code, or undefined if it asked for
that. An unknown one is no mistake, but one that cannot be a code is.
*/

@(private="file")
Display_Names :: struct {
	using service: Intl_Service,
	style:         List_Style,
	type:          Names_Type,
	is_none:       bool, // undefined stands for what has no name
	is_standard:   bool, // "English (Canada)" instead of "Canadian English"
}

@(private="file")
Names_Type :: enum u8 {
	Language,
	Region,
	Script,
	Currency,
	Calendar,
	Field,
}

@(private="file", rodata) TYPES := [?]string{"language", "region", "script", "currency", "calendar", "dateTimeField"}
@(private="file") FALLBACKS :: [2]string{"code", "none"}
@(private="file") DISPLAYS :: [2]string{"dialect", "standard"}

@(private="file", rodata)
METHODS := [?]Method{{"of", names_of, 1}, {"resolvedOptions", names_options, 0}}

@(private)
display_names_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	f := service_add(vm, intl, "DisplayNames", "Intl.DisplayNames", names_make, .Display_Names, METHODS[:]) or_return
	f.arity = 2
	return true
}

// https://402.ecma-international.org/12.0/#sec-Intl.DisplayNames
@(private="file")
names_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto, list := service_begin(vm, .Display_Names, "DisplayNames", arg(args, 0)) or_return
	options := arg(args, 1)
	if !is_object(options) {
		return UNDEFINED, throw_type(vm, "Intl.DisplayNames needs options")
	}
	is_lookup := option_matcher(vm, options) or_return
	style := option_text(vm, options, "style", LIST_STYLES[:], 0) or_return
	type := option_among(vm, options, "type", TYPES[:]) or_return
	if type == 0 {
		return UNDEFINED, throw_type(vm, "Intl.DisplayNames needs the option type")
	}
	is_none := option_is(vm, options, "fallback", FALLBACKS) or_return
	is_standard := option_is(vm, options, "languageDisplay", DISPLAYS) or_return
	d := service_new(vm, Display_Names, .Display_Names, proto) or_return
	d.style, d.type, d.is_none, d.is_standard = List_Style(style), Names_Type(type - 1), is_none, is_standard
	found, _ := locale_find(list, is_lookup)
	d.locale = locale_name(vm, found) or_return
	return object_value(d), true
}

// A name of a table of intl_names_data.odin. If there is none for a style it has that of the one before.
@(private="file")
name_find :: proc "contextless" (table, code: string, style: List_Style) -> (name: string) {
	for rest := table; rest != ""; {
		record := record_next(&rest)
		if record_next(&record, ' ') != code {
			continue
		}
		for _ in 0 ..= int(style) {
			if record == "" {
				break
			}
			name = record_next(&record, '|')
		}
		return
	}
	return ""
}

/*
The name of a language, and in parentheses that of its script and so on, if there is no name for them together.
https://www.unicode.org/reports/tr35/tr35-general.html#locale_display_name_algorithm
*/
@(private="file")
language_put :: proc "contextless" (b: ^Builder, d: ^Display_Names, p: Tag_Parts) -> (has_name: bool) {
	p := p
	name := ""
	if !d.is_standard {
		if p.region != "" && p.script == "" {
			if name = pair_find(p.language, p.region, d.style); name != "" {
				p.region = ""
			}
		}
		if name == "" && p.script != "" {
			// Chinese in Hong Kong is "Chinese (Traditional, Hong Kong)", as with a region both are in the parentheses.
			if p.region == "" {
				if name = pair_find(p.language, p.script, d.style); name != "" {
					p.script = ""
				}
			}
		}
	}
	if name == "" {
		name = name_find(LANGUAGE_NAMES, p.language, d.style)
	}
	has_name = name != ""
	put_text(b, name if has_name else p.language)
	count := 0
	part_put :: proc "contextless" (b: ^Builder, count: ^int, name, code: string) {
		if code == "" {
			return
		}
		put_text(b, " (" if count^ == 0 else ", ")
		count^ += 1
		for c in name if name != "" else code {
			put_rune(b, '[' if c == '(' else ']' if c == ')' else c)
		}
	}
	part_put(b, &count, name_find(SCRIPT_NAMES, p.script, d.style), p.script)
	part_put(b, &count, name_find(REGION_NAMES, p.region, d.style), p.region)
	for rest := p.variants; rest != ""; {
		buffer: [8]u8
		variant := record_next(&rest, '-')
		for c, i in transmute([]u8)variant {
			buffer[i] = c - 32 if c >= 'a' else c
		}
		part_put(b, &count, "", string(buffer[:len(variant)]))
	}
	if count > 0 {
		put_text(b, ")")
	}
	return
}

@(private="file")
pair_find :: proc "contextless" (language, part: string, style: List_Style) -> string {
	buffer: [16]u8 // The longest is a language of 8 letters with a script.
	size := copy(buffer[:], language)
	size += copy(buffer[size:], "-")
	size += copy(buffer[size:], part)
	return name_find(LANGUAGE_NAMES, string(buffer[:size]), style)
}

// "US Dollar", where there is "US dollar" for an amount of them
@(private="file")
currency_put :: proc "contextless" (b: ^Builder, code: string) -> bool {
	record := record_of(CURRENCY_NAMES, code) or_return
	name := record_next(&record, '|')
	if name[len(name) - 1] == '+' {
		name = name[:len(name) - 1]
	}
	is_first := true
	for c in name {
		put_rune(b, c - 32 if is_first && c >= 'a' && c <= 'z' else c)
		is_first = c == ' '
	}
	return true
}

// https://402.ecma-international.org/12.0/#sec-Intl.DisplayNames.prototype.of
// https://402.ecma-international.org/12.0/#sec-canonicalcodefordisplaynames
@(private="file")
names_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := service_this(vm, Display_Names, this, .Display_Names, "DisplayNames") or_return
	keep(vm, object_value(d))
	s := to_string(vm, arg(args, 0)) or_return
	keep(vm, string_value(s))
	burn(vm, 200) or_return // for going through the names
	b := builder(vm)
	has_name: bool

	if d.type == .Language {
		tag := tag_canonical(vm, s) or_return
		keep(vm, tag)
		p := tag_split(string(narrow(as_string(tag))[:as_string(tag).length]))
		if p.rest != "" {
			return UNDEFINED, throw_range(vm, "Invalid code for Intl.DisplayNames")
		}
		has_name = language_put(&b, d, p)
	} else {
		buffer: [64]u8
		code := ""
		if int(s.length) <= len(buffer) && .Wide not_in s.flags {
			code = string(buffer[:copy(buffer[:], narrow(s)[:s.length])])
		}
		is_right := code != ""
		for c in transmute([]u8)code {
			is_right &&= c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' && d.type == .Calendar
		}
		#partial switch d.type {
		case .Region:
			case_change(buffer[:len(code)], true)
			is_right &&= is_part(code, 2, 2, .Letters) || is_part(code, 3, 3, .Digits)
		case .Script:
			case_change(buffer[:len(code)], false)
			is_right &&= is_part(code, 4, 4, .Letters)
			buffer[0] -= 32 if is_right else 0
		case .Currency:
			case_change(buffer[:len(code)], true)
			is_right &&= is_currency(s)
		case .Calendar:
			case_change(buffer[:len(code)], false)
			for rest := code; is_right && rest != ""; {
				is_right = is_part(record_next(&rest, '-'), 3, 8, .Both)
			}
			is_right &&= code[len(code) - 1] != '-'
		case .Field:
			is_right &&= name_find(FIELD_NAMES, code, .Long) != ""
		}
		if !is_right {
			return UNDEFINED, throw_range(vm, "Invalid code for Intl.DisplayNames")
		}
		if d.type == .Currency {
			has_name = currency_put(&b, code)
		} else {
			@(static, rodata)
			TABLES := #partial [Names_Type]string {
				.Region = REGION_NAMES, .Script = SCRIPT_NAMES, .Calendar = CALENDAR_NAMES, .Field = FIELD_NAMES,
			}
			name := name_find(TABLES[d.type], code, d.style)
			has_name = name != ""
			put_text(&b, name)
		}
		if !has_name {
			put_text(&b, code)
		}
	}
	if !has_name && d.is_none {
		return UNDEFINED, true
	}
	return builder_done(&b)
}

@(private="file")
case_change :: proc "contextless" (text: []u8, is_upper: bool) {
	for &c in text {
		if is_upper && c >= 'a' && c <= 'z' {
			c -= 32
		} else if !is_upper && c >= 'A' && c <= 'Z' {
			c += 32
		}
	}
}

// https://402.ecma-international.org/12.0/#sec-Intl.DisplayNames.prototype.resolvedOptions
@(private="file")
names_options :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := service_this(vm, Display_Names, this, .Display_Names, "DisplayNames") or_return
	o := plain_new(vm)
	(o != nil) or_return
	fallbacks, displays := FALLBACKS, DISPLAYS
	value_add(vm, o, "locale", d.locale, PLAIN) or_return
	option_put(vm, o, "style", LIST_STYLES[d.style]) or_return
	option_put(vm, o, "type", TYPES[d.type]) or_return
	option_put(vm, o, "fallback", fallbacks[int(d.is_none)]) or_return
	if d.type == .Language {
		option_put(vm, o, "languageDisplay", displays[int(d.is_standard)]) or_return
	}
	return object_value(o), true
}
