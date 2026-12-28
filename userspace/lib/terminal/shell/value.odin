package shell

import "lib:strconv"

// -- Words --

// Reads a word, and puts what it stands for behind the others. $( ) and $args that are a word of their own, without
// quotes, are one for each line or argument with `split`; anything else is always one word, whatever is in it.
@(private)
word :: proc "contextless" (m: ^Machine, split := false) -> bool {
	from := m.text_count
	begin := m.at
	quote: u8
	alone := false // so far it is only one $( ) or $args
	is_args := false
	for {
		c := peek(m)
		if quote == 0 && ends_at(m, m.at) {
			break
		}
		if quote != 0 && (c == 0 || c == '\n') {
			return fail(m, .Quote_Open)
		}
		switch {
		case quote != 0 && c == quote:
			quote = 0
			m.at += 1
		case quote == 0 && (c == '"' || c == '\''):
			quote, alone = c, false
			m.at += 1
		case c == '$' && quote != '\'':
			whole := m.at == begin
			is_args = whole && name_after(m) == "args"
			alone = whole && (is_args || peek(m, 1) == '(')
			dollar(m) or_return
		case:
			alone = false
			text_add(m, m.source[m.at:m.at + 1]) or_return
			m.at += 1
		}
	}
	if !m.run {
		return true
	}
	if !split || !alone {
		return word_add(m, string(m.text[from:m.text_count]))
	}
	if is_args {
		for arg in m.args {
			word_add(m, arg) or_return
		}
		return true
	}
	rest := string(m.text[from:m.text_count])
	for line in line_next(&rest) {
		word_add(m, line) or_return
	}
	return true
}

// A single word, or "" while passing over it.
@(private)
word_one :: proc "contextless" (m: ^Machine) -> (text: string, ok: bool) {
	word(m) or_return
	return m.words[m.word_count - 1] if m.run else "", true
}

// The next line that is not empty.
@(private)
line_next :: proc "contextless" (rest: ^string) -> (line: string, ok: bool) {
	for rest^ != "" {
		to := 0
		for to < len(rest^) && rest[to] != '\n' {
			to += 1
		}
		line = rest[:to]
		rest^ = rest[min(to + 1, len(rest^)):]
		if line != "" {
			return line, true
		}
	}
	return
}

@(private)
word_add :: proc "contextless" (m: ^Machine, text: string) -> bool {
	if m.word_count == len(m.words) {
		return fail(m, .Too_Many)
	}
	m.words[m.word_count] = text
	m.word_count += 1
	return true
}

@(private)
text_add :: proc "contextless" (m: ^Machine, data: []u8) -> bool {
	if !m.run {
		return true
	}
	n := copy(m.text[m.text_count:], data)
	m.text_count += n
	return n == len(data) || fail(m, .Too_Long)
}

// The name behind a $ at this place, if there is one.
@(private)
name_after :: proc "contextless" (m: ^Machine) -> string {
	m.at += 1
	defer m.at -= 1
	return name_here(m)
}

// At a $: puts what it stands for into the text. One with nothing behind it that could be meant is only a sign.
@(private)
dollar :: proc "contextless" (m: ^Machine) -> bool {
	next := peek(m, 1)
	switch {
	case next == '(': return substitute(m)
	case next == '#':
		m.at += 2
		return number_add(m, i64(len(m.args)))
	case next >= '1' && next <= '9':
		m.at += 2
		if !m.run {
			return true
		}
		if place := int(next - '1'); place < len(m.args) {
			return text_add(m, transmute([]u8)m.args[place])
		}
		return fail(m, .Unknown_Name, string(m.source[m.at - 2:m.at]))
	case next != '{' && !is_name_start(next):
		m.at += 1
		return text_add(m, {'$'})
	}
	m.at += 2 if next == '{' else 1
	name := name_here(m)
	m.at += len(name)
	if next == '{' {
		if name == "" || peek(m) != '}' {
			return fail_here(m, .Name_Invalid)
		}
		m.at += 1
	}
	if !m.run {
		return true
	}
	switch name {
	case "status": return number_add(m, i64(m.status))
	case "args":
		for arg, i in m.args {
			text_add(m, transmute([]u8)string(" " if i > 0 else "")) or_return
			text_add(m, transmute([]u8)arg) or_return
		}
		return true
	}
	v := var_find(m, name)
	if v == nil {
		return fail(m, .Unknown_Name, name)
	}
	return text_add(m, m.values[v.from:][:v.count])
}

// At $( : does what is in there, and puts what that prints into the text, without the ends of lines at its end.
@(private)
substitute :: proc "contextless" (m: ^Machine) -> (ok: bool) {
	defer m.depth -= 1
	deeper(m) or_return
	m.at += 2
	loops, stops, vars := m.loops, m.stops, m.var_count
	m.loops, m.stops = 0, {}
	m.parens += 1
	run := m.run
	from := output_begin(m) if run else 0
	ok = list(m, ')')
	m.parens -= 1
	m.loops, m.stops = loops, stops
	if !run {
		return
	}
	output_end(m)
	m.flow = .None
	vars_drop(m, vars)
	if !ok || stopped(m) {
		return false
	}
	// Some signs cannot be a part of any word
	to := from
	for c in m.output[from:m.output_count] {
		if c != 0 && c != '\r' {
			m.output[to] = c
			to += 1
		}
	}
	for to > from && m.output[to - 1] == '\n' {
		to -= 1
	}
	m.output_count = from
	return text_add(m, m.output[from:to])
}

// -- Values --

// A word, or a sum of them. The signs have to stand by themselves: 1:/a*b/c is a path.
@(private)
expression :: proc "contextless" (m: ^Machine) -> (value: string, ok: bool) {
	was := m.stops
	m.stops = {}
	defer m.stops = was
	value = product(m) or_return
	for {
		space(m)
		c := peek(m)
		if !takes(m, "+") && !takes(m, "-") {
			return value, true
		}
		value = calculate(m, value, product(m) or_return, c) or_return
	}
}

@(private)
product :: proc "contextless" (m: ^Machine) -> (value: string, ok: bool) {
	value = value_one(m) or_return
	for {
		space(m)
		c := peek(m)
		if !takes(m, "*") && !takes(m, "/") && !takes(m, "%") {
			return value, true
		}
		value = calculate(m, value, value_one(m) or_return, c) or_return
	}
}

@(private)
value_one :: proc "contextless" (m: ^Machine) -> (value: string, ok: bool) {
	space(m)
	if ends_at(m, m.at) || sees(m, "{") || sees(m, "}") {
		return "", fail_here(m, .Word_Missing)
	}
	return word_one(m)
}

@(private)
calculate :: proc "contextless" (m: ^Machine, left, right: string, sign: u8) -> (value: string, ok: bool) {
	if !m.run {
		return "", true
	}
	a, b := number_of(m, left) or_return, number_of(m, right) or_return
	switch sign {
	case '+': a += b
	case '-': a -= b
	case '*':
		if b != 0 && abs(a) > LARGEST / abs(b) {
			return "", fail(m, .Too_Large)
		}
		a *= b
	case:
		if b == 0 {
			return "", fail(m, .Divided_By_Zero)
		}
		a = a / b if sign == '/' else a % b
	}
	if abs(a) > LARGEST {
		return "", fail(m, .Too_Large)
	}
	from := m.text_count
	number_add(m, a) or_return
	return string(m.text[from:m.text_count]), true
}

@(private)
LARGEST :: 999_999_999_999_999_999 // so that a sum of two always fits

@(private)
parse_number :: proc "contextless" (text: string) -> (value: i64, ok: bool) {
	minus := len(text) > 1 && text[0] == '-'
	digits := text[1:] if minus else text
	if len(digits) > 18 { // which always fit
		return
	}
	number := strconv.parse_u64(digits) or_return
	return -i64(number) if minus else i64(number), true
}

@(private)
number_of :: proc "contextless" (m: ^Machine, text: string) -> (value: i64, ok: bool) {
	value, ok = parse_number(text)
	return value, ok || fail(m, .Not_A_Number, text[:min(len(text), 40)] if text != "" else "(nothing)")
}

@(private)
number_text :: proc "contextless" (digits: ^[20]u8, value: i64) -> string {
	text := strconv.format_u64(digits, u64(abs(value)))
	if value >= 0 {
		return text
	}
	// A number of 19 digits at most leaves a place in front of it
	signed := digits[len(digits) - len(text) - 1:]
	signed[0] = '-'
	return string(signed)
}

@(private)
number_add :: proc "contextless" (m: ^Machine, value: i64) -> bool {
	digits: [20]u8
	return text_add(m, transmute([]u8)number_text(&digits, value))
}

// Below, at or above 0. By value if both are numbers, otherwise by their bytes.
@(private)
compare :: proc "contextless" (a, b: string) -> int {
	if x, ok := parse_number(a); ok {
		if y, good := parse_number(b); good {
			return -1 if x < y else 1 if x > y else 0
		}
	}
	return -1 if a < b else 1 if a > b else 0
}

// -- Conditions --

@(private)
condition :: proc "contextless" (m: ^Machine) -> (yes, ok: bool) {
	run := m.run
	defer m.run = run
	for {
		all := true
		for {
			term := condition_term(m) or_return
			all &&= term
			m.run &&= all
			if peek(m) != '&' || peek(m, 1) != '&' {
				break
			}
			m.at += 2
			goes_on(m) or_return
		}
		yes ||= all && run
		m.run = run && !yes
		if peek(m) != '|' || peek(m, 1) != '|' {
			return yes, true
		}
		m.at += 2
		goes_on(m) or_return
	}
}

// Whether a file is there, how two values compare, whether a value says yes, or whether a command does.
@(private)
condition_term :: proc "contextless" (m: ^Machine) -> (yes, ok: bool) {
	space(m)
	not := false
	for takes(m, "!") {
		not = !not
		space(m)
	}
	text, words := m.text_count, m.word_count
	defer m.text_count, m.word_count = text, words
	defer space(m)
	if sees(m, "-f") || sees(m, "-d") || sees(m, "-e") {
		kind := peek(m, 1)
		m.at += 2
		path := value_one(m) or_return
		if m.run {
			look := m.host.look(m.host.user_ptr, path)
			yes = look == .File if kind == 'f' else look == .Folder if kind == 'd' else look != .None
		}
		return yes != not, true
	}
	if !is_value(m) {
		if sees(m, "{") || ends_at(m, m.at) {
			return false, fail_here(m, .Word_Missing)
		}
		pipeline(m) or_return
		return (m.status == 0) != not, true
	}
	left := expression(m) or_return
	space(m)
	signs := [?]string{"==", "!=", "<=", ">=", "<", ">"}
	for sign, i in signs {
		if m.end - m.at < len(sign) || string(m.source[m.at:][:len(sign)]) != sign {
			continue
		}
		m.at += len(sign)
		right := expression(m) or_return
		if m.run {
			order := compare(left, right)
			switch i {
			case 0: yes = order == 0
			case 1: yes = order != 0
			case 2: yes = order <= 0
			case 3: yes = order >= 0
			case 4: yes = order < 0
			case 5: yes = order > 0
			}
		}
		return yes != not, true
	}
	yes = left != "" && left != "0" && left != "false"
	return yes != not, true
}

// Whether a value stands here, and not a command: something with a $ or a quote in front, a number, true, false, or
// anything with == or != behind it.
@(private)
is_value :: proc "contextless" (m: ^Machine) -> bool {
	if c := peek(m); c == '$' || c == '"' || c == '\'' || sees(m, "true") || sees(m, "false") {
		return true
	}
	to := m.at
	for !ends_at(m, to) {
		to += 1
	}
	if _, ok := parse_number(string(m.source[m.at:to])); ok {
		return true
	}
	at := m.at
	defer m.at = at
	m.at = to
	space(m)
	return sees(m, "==") || sees(m, "!=")
}

// -- Variables --

@(private)
var_find :: proc "contextless" (m: ^Machine, name: string) -> ^Variable {
	in_range :: proc "contextless" (m: ^Machine, name: string, from, to: int) -> ^Variable {
		for i := to - 1; i >= from; i -= 1 {
			if v := &m.vars[i]; string(v.name[:v.name_count]) == name {
				return v
			}
		}
		return nil
	}
	if v := in_range(m, name, m.vars_from, m.var_count); v != nil {
		return v
	}
	return in_range(m, name, m.top_from, m.top_to) if m.in_proc else nil
}

// Gives a variable a value. A `fresh` one hides those of the same name outside of its block. The value may be in
// `text`, but not in `values`.
@(private)
var_set :: proc "contextless" (m: ^Machine, name, value: string, fresh: bool) -> bool {
	v := var_find(m, name)
	if v == nil && !fresh {
		return fail(m, .Unknown_Name, name)
	}
	if fresh && v != nil && uintptr(v) < uintptr(raw_data(m.vars[m.scope:])) { // it is of a block around this one
		v = nil
	}
	if v == nil {
		if m.var_count == len(m.vars) || len(name) > NAME_BYTES {
			return fail(m, .Too_Many)
		}
		v = &m.vars[m.var_count]
		m.var_count += 1
		v^ = {from = m.value_count}
		v.name_count = copy(v.name[:], name)
	}
	if m.value_count - v.count + len(value) > len(m.values) {
		return fail(m, .Too_Long)
	}
	value_cut(m, v)
	v.from = m.value_count
	v.count = copy(m.values[v.from:], value)
	m.value_count += v.count
	return true
}

// Forgets the bytes of a value, and closes the gap.
@(private)
value_cut :: proc "contextless" (m: ^Machine, v: ^Variable) {
	from, count := v.from, v.count
	if count == 0 {
		return
	}
	copy(m.values[from:], m.values[from + count:m.value_count])
	m.value_count -= count
	for &other in m.vars[:m.var_count] {
		if other.from > from {
			other.from -= count
		}
	}
	v.count = 0
}

@(private)
vars_drop :: proc "contextless" (m: ^Machine, to: int) {
	for m.var_count > to {
		value_cut(m, &m.vars[m.var_count - 1])
		m.var_count -= 1
	}
}
