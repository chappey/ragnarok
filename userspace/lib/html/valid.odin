#+vet !unused-procedures
package html

/*
Whether what a control holds can be sent. https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#constraints

Scripts, styles and the program that sends a form all ask here, so they always agree.

Left out: `minlength` and `maxlength`, which only count for what the user has typed; `min`, `max` and `step` of dates and times;
several addresses in one <input type=email multiple>; and `pattern`, for which `flaws_of` says that there is one, as whoever
has a machine for regular expressions has to ask it.
*/

Flaw :: enum u8 {
	Missing,
	Type,
	Pattern,
	Too_Long,
	Too_Short,
	Too_Small,
	Too_Large,
	Step,
	Bad,
	Custom,
}
Flaws :: bit_set[Flaw; u32]

// Whether anybody looks at what it holds. https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#candidate-for-constraint-validation
is_checked_for_flaws :: proc "contextless" (d: ^Document, id: Id) -> bool {
	switch control_of(d, id) {
	case .None, .Hidden, .Reset, .Button: return false
	case .Text, .Password, .Checkbox, .Radio, .Submit, .Image, .File, .Area, .Select, .Custom:
	}
	if _, fixed := attr(d, id, "readonly"); fixed && takes_readonly(d, id) {
		return false
	}
	for up := d.nodes[id].parent; up != 0; up = d.nodes[up].parent {
		if d.nodes[up].tag == .Datalist {
			return false
		}
	}
	return !is_disabled(d, id)
}

// https://html.spec.whatwg.org/multipage/input.html#the-readonly-attribute
takes_readonly :: proc "contextless" (d: ^Document, id: Id) -> bool {
	#partial switch control_of(d, id) {
	case .Text, .Password, .Area, .Custom:
		type, _ := attr(d, id, "type")
		return !same(type, "range") && !same(type, "color")
	}
	return false
}

// https://html.spec.whatwg.org/multipage/input.html#the-required-attribute
takes_required :: proc "contextless" (d: ^Document, id: Id) -> bool {
	#partial switch control_of(d, id) {
	case .Text:
		type, _ := attr(d, id, "type")
		return !same(type, "range") && !same(type, "color")
	case .Password, .Checkbox, .Radio, .File, .Area, .Select: return true
	}
	return false
}

is_required :: proc "contextless" (d: ^Document, id: Id) -> bool {
	_, is := attr(d, id, "required")
	return is && takes_required(d, id)
}

// What is wrong with it, for one that is checked at all. `pattern` is what it has to fit as a whole, or "".
flaws_of :: proc "contextless" (d: ^Document, id: Id, values: Value, user_ptr: rawptr) -> (flaws: Flaws, pattern: string) {
	kind := control_of(d, id)
	value, on := "", false
	if values != nil {
		value, on = values(user_ptr, id)
	}
	switch kind {
	case .None, .Hidden, .Reset, .Button, .Submit, .Image, .Custom: return
	case .Checkbox: return {.Missing} if is_required(d, id) && !on else {}, ""
	case .Radio:    return {.Missing} if !on && group_needs_one(d, id) && radio_on(d, id, values, user_ptr) == 0 else {}, ""
	case .Select:   return {.Missing} if is_required(d, id) && (!on || value == "") else {}, ""
	case .Text, .Password, .File, .Area:
	}
	if value == "" {
		return {.Missing} if is_required(d, id) else {}, ""
	}
	if kind != .Text && kind != .Password {
		return
	}
	type, _ := attr(d, id, "type")
	switch {
	case same(type, "email"):
		if !is_mail(value) {
			flaws += {.Type}
		}
	case same(type, "url"):
		if !has_scheme(value) {
			flaws += {.Type}
		}
	case same(type, "number"), same(type, "range"): return number_flaws(d, id, value), ""
	case same(type, "date"), same(type, "month"), same(type, "week"), same(type, "time"), same(type, "datetime-local"), same(type, "color"): return
	}
	pattern, _ = attr(d, id, "pattern")
	return
}

// What to tell the user, if the page has nothing to say itself
flaw_text :: proc "contextless" (d: ^Document, id: Id, flaws: Flaws) -> string {
	type, _ := attr(d, id, "type")
	switch {
	case .Missing in flaws:
		#partial switch control_of(d, id) {
		case .Checkbox:        return "Check this box to go on"
		case .Radio, .Select:  return "Choose one of these"
		case .File:            return "Choose a file"
		}
		return "Fill in this field"
	case .Type in flaws:      return "This is not an email address" if same(type, "email") else "This is not a full address, such as https://example.com"
	case .Bad in flaws:       return "This is not a number"
	case .Too_Small in flaws: return "This number is too small"
	case .Too_Large in flaws: return "This number is too large"
	case .Step in flaws:      return "This number is between two that can be chosen"
	case .Pattern in flaws:   return "This does not have the form that the page asks for"
	case flaws != {}:         return "This cannot be sent"
	}
	return ""
}

// The first control of a form that cannot be sent, or 0. `also` says what else is wrong with one, if it is not nil.
flawed_first :: proc "contextless" (d: ^Document, form: Id, values: Value, user_ptr: rawptr) -> (id: Id, flaws: Flaws) {
	top := root_of(d, form)
	for at := following(d, top, top); at != 0; at = following(d, at, top) {
		if control_of(d, at) != .None && is_checked_for_flaws(d, at) && form_of(d, at) == form {
			if found, _ := flaws_of(d, at, values, user_ptr); found != {} {
				return at, found
			}
		}
	}
	return
}

// https://html.spec.whatwg.org/multipage/input.html#radio-button-state-(type=radio):suffering-from-being-missing
@(private = "file")
group_needs_one :: proc "contextless" (d: ^Document, id: Id) -> bool {
	if is_required(d, id) {
		return true
	}
	name, _ := attr(d, id, "name")
	if name == "" {
		return false
	}
	form, top := form_of(d, id), root_of(d, id)
	for at := top; at != 0; at = following(d, at, top) {
		if d.nodes[at].tag == .Input && control_of(d, at) == .Radio && is_required(d, at) {
			if other, _ := attr(d, at, "name"); other == name && form_of(d, at) == form {
				return true
			}
		}
	}
	return false
}

@(private = "file")
is_letter_or_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9' || c | 0x20 >= 'a' && c | 0x20 <= 'z'
}

// https://html.spec.whatwg.org/multipage/input.html#valid-e-mail-address
@(private)
is_mail :: proc "contextless" (text: string) -> bool {
	at := 0
	for at < len(text) && text[at] != '@' {
		switch c := text[at]; c {
		case '.', '!', '#', '$', '%', '&', '\'', '*', '+', '/', '=', '?', '^', '_', '`', '{', '|', '}', '~', '-':
		case: is_letter_or_digit(c) or_return
		}
		at += 1
	}
	if at == 0 || at + 1 >= len(text) {
		return false
	}
	host := text[at + 1:]
	from := 0
	for i in 0 ..= len(host) {
		if i < len(host) && host[i] != '.' {
			if host[i] != '-' {
				is_letter_or_digit(host[i]) or_return
			}
			continue
		}
		if i == from || i - from > 63 || host[from] == '-' || host[i - 1] == '-' {
			return false
		}
		from = i + 1
	}
	return true
}

// Whether an address stands for itself. https://url.spec.whatwg.org/#absolute-url-string
@(private = "file")
has_scheme :: proc "contextless" (text: string) -> bool {
	for i in 0 ..< len(text) {
		switch c := text[i]; {
		case c == ':': return i > 0 && i + 1 < len(text)
		case c == '+', c == '-', c == '.', c >= '0' && c <= '9': (i > 0) or_return
		case: is_letter_or_digit(c) or_return
		}
	}
	return false
}

@(private = "file")
number_flaws :: proc "contextless" (d: ^Document, id: Id, value: string) -> (flaws: Flaws) {
	number, ok := float_read(value)
	if !ok {
		return {.Bad}
	}
	limit :: proc "contextless" (d: ^Document, id: Id, name: string) -> (f64, bool) {
		text, _ := attr(d, id, name)
		return float_read(text)
	}
	least, has_least := limit(d, id, "min")
	if has_least && number < least {
		flaws += {.Too_Small}
	}
	if most, has := limit(d, id, "max"); has && number > most {
		flaws += {.Too_Large}
	}
	step_text, _ := attr(d, id, "step")
	if same(step_text, "any") {
		return
	}
	step, has_step := float_read(step_text)
	if !has_step || step <= 0 {
		step = 1
	}
	base := least
	if !has_least {
		base, _ = limit(d, id, "value")
	}
	steps := (number - base) / step
	if abs(steps) < 1 << 52 { // else all of them are whole
		rest := abs(steps - f64(i64(steps + (0.5 if steps >= 0 else -0.5))))
		if rest > 1e-7 { // 0.3 is not three times 0.1 in here
			flaws += {.Step}
		}
	}
	return
}

// https://html.spec.whatwg.org/multipage/common-microsyntaxes.html#valid-floating-point-number
@(private)
float_read :: proc "contextless" (text: string) -> (number: f64, ok: bool) {
	at := 0
	is_minus := text != "" && text[0] == '-'
	at += int(is_minus)
	digits, places := 0, 0
	for ; at < len(text) && text[at] >= '0' && text[at] <= '9'; at += 1 {
		number = number * 10 + f64(text[at] - '0')
		digits += 1
	}
	if at < len(text) && text[at] == '.' {
		at += 1
		for ; at < len(text) && text[at] >= '0' && text[at] <= '9'; at += 1 {
			number = number * 10 + f64(text[at] - '0')
			places += 1
		}
		(places > 0) or_return
	}
	(digits + places > 0) or_return
	power := 0
	if at < len(text) && text[at] | 0x20 == 'e' {
		at += 1
		is_less := at < len(text) && text[at] == '-'
		if at < len(text) && (text[at] == '-' || text[at] == '+') {
			at += 1
		}
		(at < len(text)) or_return
		for ; at < len(text) && text[at] >= '0' && text[at] <= '9'; at += 1 {
			power = min(power * 10 + int(text[at] - '0'), 1000)
		}
		power = -power if is_less else power
	}
	(at == len(text)) or_return
	scale := f64(1)
	power -= places
	for _ in 0 ..< min(abs(power), 400) {
		scale *= 10
	}
	number = number * scale if power >= 0 else number / scale
	return -number if is_minus else number, number - number == 0 // or it is too large
}
