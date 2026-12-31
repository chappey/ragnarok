#+vet !unused-procedures
/*
The language of the prompt and of scripts: commands with pipes, and around them variables, conditions, loops and
procedures that look like those of Odin. A value is never taken apart at its spaces, nor looked at again for signs.

The text itself is what runs, so there is no tree. A first pass with `run` off finds what is wrong with it, before
anything has happened, and the same code passes over what a condition leaves out. Whoever has the machine starts the
programs (Host). The grammar is our own. Services 70
*/
// [doc:services/70#70]
package shell

import "lib:strings"

// All of these are our choice.
SOURCE_BYTES :: 128 * 1024 // of the scripts that run, and of lines that made a procedure
VALUE_BYTES  :: 256 * 1024 // of all variables
TEXT_BYTES   :: 256 * 1024 // of words in use
OUTPUT_BYTES :: 256 * 1024 // that $() can take
WORDS_MOST   :: 1024
VARS_MOST    :: 256
PROCS_MOST   :: 64
NAME_BYTES   :: 32
STAGES_MOST  :: 8 // behind |
DEPTH_MOST   :: 120 // blocks, statements, procedures and $() within each other, as the stack has an end

// Where there is no answer, `false` ends all that runs. Whatever went wrong was then told already.
Host :: struct {
	user_ptr: rawptr,
	run:      proc "contextless" (user_ptr: rawptr, line: ^Line) -> (status: u32),
	output:   proc "contextless" (user_ptr: rawptr, on: bool), // what commands print goes to output_add from now on
	read:     proc "contextless" (user_ptr: rawptr, path: string, into: []u8) -> (count: int, ok: bool), // a script
	look:     proc "contextless" (user_ptr: rawptr, path: string) -> Look,
	stopped:  proc "contextless" (user_ptr: rawptr) -> bool, // asked again and again
	fail:     proc "contextless" (user_ptr: rawptr, name: string, line: int, error: Error, word: string), // line 0: at the prompt
}

Look :: enum u8 {
	None,
	File,
	Folder,
}

// Commands with | between them, as they are to run.
Line :: struct {
	stages:   [][]string, // none if all there is to do is to save `text`
	input:    string, // a path for the first, or ""
	output:   string, // a path from the last, or ""
	append:   bool, // behind what is in there
	errors:   bool, // also what goes wrong is output
	text:     string, // for the first, if `has_text`
	has_text: bool,
	quiet:    bool, // it is not what the person typed, but a part of something larger
}

Error :: enum u8 {
	None,
	Incomplete, // more has to follow
	Quote_Open,
	Word_Missing,
	Block_Missing,
	Unexpected,
	Name_Invalid,
	Unknown_Name,
	Not_A_Number,
	Divided_By_Zero,
	Too_Large,
	Not_In_Loop,
	Not_In_Pipe,
	Wrong_Count,
	Too_Deep,
	Too_Long,
	Too_Many,
	Broken, // the end of a script is missing, or it is no text
}

@(rodata)
error_texts := [Error]string {
	.None            = "",
	.Incomplete      = "Something has to follow",
	.Quote_Open      = "A quote is not closed on its line",
	.Word_Missing    = "Something is missing before",
	.Block_Missing   = "A { is missing before",
	.Unexpected      = "This makes no sense here:",
	.Name_Invalid    = "This cannot be a name:",
	.Unknown_Name    = "Nothing is called",
	.Not_A_Number    = "Not a whole number:",
	.Divided_By_Zero = "Divided by zero",
	.Too_Large       = "More than 18 digits",
	.Not_In_Loop     = "This is not in a loop:",
	.Not_In_Pipe     = "A procedure or script can only come first, and without <:",
	.Wrong_Count     = "Too few or too many arguments for",
	.Too_Deep        = "Too much within each other",
	.Too_Long        = "More text than there is room for",
	.Too_Many        = "Too many words, parts, variables or procedures",
	.Broken          = "Not a script, or its end is missing",
}

@(private)
Variable :: struct {
	name:        [NAME_BYTES]u8,
	name_count:  int,
	from, count: int, // in `values`
}

@(private)
Procedure :: struct {
	name:         string, // these are all in `source`
	params, body: int,
	end:          int,
	script:       string,
}

// Why the rest of a block is only passed over.
@(private)
Flow :: enum u8 {
	None,
	Break,
	Continue,
	Return,
}

// What a procedure or script has for itself.
@(private)
Frame :: struct {
	at, end:             int, // in `source`
	script:              string, // its path, or "" at the prompt
	script_from:         int, // where it begins in `source`
	args:                []string,
	vars_from:           int, // its first variable
	scope:               int, // the first of this block
	top_from, top_to:    int, // the variables of the script around a procedure
	procs_from:          int,
	in_proc:             bool,
	loops, parens:       int, // around this place
	stops:               Stops,
	flow:                Flow,
}

// Signs that end a word only in some places.
@(private)
Stop :: enum u8 {
	Comma,
	Colon,
	Range,
}
@(private)
Stops :: bit_set[Stop; u8]

Machine :: struct {
	host:         Host,
	status:       u32, // that the last command left: 0 is well
	using frame:  Frame,
	run:          bool,
	over:         bool, // an error was told, or the person stopped it
	error:        Error, // of the first pass at the prompt
	depth:        int,
	outputs:      int, // $() within each other
	source:       [SOURCE_BYTES]u8,
	source_count: int,
	values:       [VALUE_BYTES]u8, // without gaps
	value_count:  int,
	vars:         [VARS_MOST]Variable,
	var_count:    int,
	procs:        [PROCS_MOST]Procedure,
	proc_count:   int,
	// These two grow and shrink like a stack
	text:         [TEXT_BYTES]u8,
	text_count:   int,
	words:        [WORDS_MOST]string,
	word_count:   int,
	output:       [OUTPUT_BYTES]u8,
	output_count: int,
}

// Does what was typed. If it is .Incomplete nothing has happened yet, and all of it can be given again with more
// behind it. Anything else that is wrong was told.
do_text :: proc "contextless" (m: ^Machine, text: string) -> Error {
	from, procs := m.source_count, m.proc_count
	m.frame = {at = from, script_from = from, top_to = m.var_count}
	m.over, m.error, m.depth, m.outputs = false, .None, 0, 0
	m.text_count, m.word_count, m.output_count = 0, 0, 0
	if from + len(text) > len(m.source) {
		fail(m, .Too_Long)
		return .Too_Long
	}
	m.source_count += copy(m.source[from:], text)
	m.end = m.source_count
	m.run = false
	if list(m, 0) {
		m.at, m.run = from, true
		list(m, 0)
	}
	if m.proc_count == procs && !replaced(m, from) {
		m.source_count = from
	}
	return m.error
}

// Whether a procedure is made of text from there on.
@(private)
replaced :: proc "contextless" (m: ^Machine, from: int) -> bool {
	for p in m.procs[:m.proc_count] {
		if p.body >= from {
			return true
		}
	}
	return false
}

// Does a script, whose first pass comes before anything of it happens.
do_script :: proc "contextless" (m: ^Machine, path: string, args: []string) -> bool {
	from := m.source_count
	count, ok := m.host.read(m.host.user_ptr, path, m.source[from:])
	if !ok {
		m.status = 1
		return true
	}
	for c in m.source[from:][:count] {
		if c == 0 { // which would end a word for whoever starts a program, and begin another
			return fail(m, .Broken, path)
		}
	}
	was, procs, run := m.frame, m.proc_count, m.run
	m.source_count += count
	m.frame = {
		at = from, end = m.source_count, script = path, script_from = from, args = args,
		vars_from = m.var_count, scope = m.var_count, top_from = m.var_count, top_to = m.var_count, procs_from = procs,
	}
	good := deeper(m)
	if good {
		m.run = false
		good = list(m, 0)
	}
	if good {
		m.at, m.run, m.status = from, true, 0
		good = list(m, 0)
	}
	vars_drop(m, m.vars_from)
	m.frame, m.run, m.source_count, m.proc_count = was, run, from, procs
	m.depth -= 1
	return good
}

// Takes what a command prints while Host.output is on. Without room for all of it nothing goes on, as the end could be
// half of a path. That is told here.
output_add :: proc "contextless" (m: ^Machine, data: []u8) {
	n := copy(m.output[m.output_count:], data)
	m.output_count += n
	if n < len(data) {
		fail(m, .Too_Long)
	}
}

is_script :: proc "contextless" (word: string) -> bool {
	return strings.ends_fold(word, ".rk") || strings.ends_fold(word, ".shell")
}

// -- Errors --

// Tells it once, with the line and what stands there. Always false.
@(private)
fail :: proc "contextless" (m: ^Machine, error: Error, word := "") -> bool {
	if m.over {
		return false
	}
	m.over = true
	// Nobody can add to a script, and commands before it have run already.
	m.error = .Broken if error == .Incomplete && m.script != "" else error
	if m.error == .Incomplete {
		return false
	}
	line := 0
	if m.script != "" {
		line = 1
		for c in m.source[m.script_from:min(m.at, m.end)] {
			line += 1 if c == '\n' else 0
		}
	}
	m.host.fail(m.host.user_ptr, m.script, line, m.error, word)
	return false
}

// The same with what stands at this place.
@(private)
fail_here :: proc "contextless" (m: ^Machine, error: Error) -> bool {
	if m.at >= m.end {
		return fail(m, error, "the end of the line")
	}
	to := m.at + 1
	for to < m.end && to - m.at < 40 && !is_space(m.source[to]) && m.source[to] != '\n' {
		to += 1
	}
	return fail(m, error, "the end of the line" if m.source[m.at] == '\n' else string(m.source[m.at:to]))
}

// Whether the person stopped it. Then what the last command gave may not be whole, and nothing may use it.
@(private)
stopped :: proc "contextless" (m: ^Machine) -> bool {
	m.over ||= m.host.stopped(m.host.user_ptr)
	return m.over
}

// Whoever calls it takes 1 from `depth` again.
@(private)
deeper :: proc "contextless" (m: ^Machine) -> bool {
	m.depth += 1
	return m.depth <= DEPTH_MOST || fail(m, .Too_Deep)
}

// -- Reading the text --

@(private)
is_space :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r'
}

// The sign so far behind this place, or 0 at the end.
@(private)
peek :: proc "contextless" (m: ^Machine, ahead := 0) -> u8 {
	return m.source[m.at + ahead] if m.at + ahead < m.end else 0
}

// Whether a word that is not in quotes ends at a place.
@(private)
ends_at :: proc "contextless" (m: ^Machine, at: int) -> bool {
	if at >= m.end {
		return true
	}
	next := m.source[at + 1] if at + 1 < m.end else 0
	switch c := m.source[at]; c {
	case ' ', '\t', '\r', '\n', ';', '|', '>', '<': return true
	case '&': return next == '&'
	case ')': return m.parens > 0
	case ',': return .Comma in m.stops
	case ':': return .Colon in m.stops && (next == 0 || next == '\n' || next == ';' || is_space(next))
	case '.': return .Range in m.stops && next == '.' && at + 2 < m.end && (m.source[at + 2] == '<' || m.source[at + 2] == '=')
	}
	return false
}

// Whether a sign or word stands here by itself.
@(private)
sees :: proc "contextless" (m: ^Machine, token: string) -> bool {
	return m.end - m.at >= len(token) && string(m.source[m.at:][:len(token)]) == token && ends_at(m, m.at + len(token))
}

@(private)
takes :: proc "contextless" (m: ^Machine, token: string) -> bool {
	if !sees(m, token) {
		return false
	}
	m.at += len(token)
	return true
}

// Passes over spaces, and a comment behind them: // or a # with a space behind it, as #FF8000 is a color.
@(private)
space :: proc "contextless" (m: ^Machine) {
	for is_space(peek(m)) {
		m.at += 1
	}
	next := peek(m, 1)
	if (peek(m) == '/' && next == '/') || (peek(m) == '#' && (next == 0 || next == '\n' || next == '#' || is_space(next))) {
		comment(m)
	}
}

@(private)
comment :: proc "contextless" (m: ^Machine) {
	for m.at < m.end && m.source[m.at] != '\n' {
		m.at += 1
	}
}

// Passes over the ends of lines as well. What begins with # here is always a comment.
@(private)
lines :: proc "contextless" (m: ^Machine) {
	for {
		space(m)
		switch peek(m) {
		case '\n', ';': m.at += 1
		case '#':       comment(m)
		case:           return
		}
	}
}

@(private)
is_name_start :: proc "contextless" (c: u8) -> bool {
	return c == '_' || (c | 0x20 >= 'a' && c | 0x20 <= 'z')
}

// A name at this place, which stays there.
@(private)
name_here :: proc "contextless" (m: ^Machine) -> string {
	to := m.at
	for to < m.end && (is_name_start(m.source[to]) || (to > m.at && m.source[to] >= '0' && m.source[to] <= '9')) {
		to += 1
	}
	return string(m.source[m.at:to])
}

@(private)
is_reserved :: proc "contextless" (name: string) -> bool {
	switch name {
	case "if", "else", "for", "in", "switch", "case", "break", "continue", "return", "proc", "status", "args", "true", "false":
		return true
	}
	return false
}

// -- Statements --

// Goes through statements up to `close`, which it takes, or up to the end if that is 0. With ':' it is a case of a
// switch, and what ends it stays.
@(private)
list :: proc "contextless" (m: ^Machine, close: u8) -> bool {
	run := m.run
	defer m.run = run
	for {
		lines(m)
		if m.at >= m.end {
			return close == 0 || fail(m, .Incomplete)
		}
		switch {
		case close == '}' && takes(m, "}"): return true
		case close == ')' && peek(m) == ')':
			m.at += 1
			return true
		case close == ':' && (sees_case(m) || sees(m, "}")): return true
		}
		if m.run && stopped(m) {
			return false
		}
		statement(m) or_return
		m.run &&= m.flow == .None
		space(m)
		switch c := peek(m); {
		case c == 0 || c == '\n' || c == ';' || sees(m, "}") || (c == ')' && close == ')'):
		case: return fail_here(m, .Unexpected)
		}
	}
}

@(private)
statement :: proc "contextless" (m: ^Machine) -> (ok: bool) {
	text, words := m.text_count, m.word_count
	defer m.text_count, m.word_count = text, words
	defer m.depth -= 1
	deeper(m) or_return
	name := name_here(m)
	if name != "" && ends_at(m, m.at + len(name)) {
		began := m.at
		m.at += len(name)
		switch name {
		case "if":     return if_do(m)
		case "for":    return for_do(m)
		case "switch": return switch_do(m)
		case "break", "continue":
			if m.loops == 0 {
				return fail(m, .Not_In_Loop, name)
			}
			if m.run {
				m.flow = .Break if name == "break" else .Continue
			}
			return true
		case "return": return return_do(m)
		case "else", "case", "in", "proc":
			return fail(m, .Unexpected, name)
		}
		space(m)
		if takes(m, ":=") || takes(m, "=") {
			fresh := m.source[m.at - 2] == ':'
			if is_reserved(name) || len(name) > NAME_BYTES {
				return fail(m, .Name_Invalid, name)
			}
			value := expression(m) or_return
			return !m.run || var_set(m, name, value, fresh)
		}
		if takes(m, "::") {
			return proc_make(m, name)
		}
		m.at = began
	}
	if sees(m, "{") {
		return block(m)
	}
	return chain(m)
}

// Statements in { }, with variables of their own.
@(private)
block :: proc "contextless" (m: ^Machine) -> bool {
	space(m)
	if !takes(m, "{") {
		return fail_here(m, .Block_Missing)
	}
	return scoped(m, '}')
}

@(private)
scoped :: proc "contextless" (m: ^Machine, close: u8) -> bool {
	vars, scope := m.var_count, m.scope
	m.scope = vars
	ok := list(m, close)
	vars_drop(m, vars)
	m.scope = scope
	return ok
}

// The same, passed over unless `run`.
@(private)
block_if :: proc "contextless" (m: ^Machine, run: bool) -> bool {
	was := m.run
	m.run = was && run
	ok := block(m)
	m.run = was
	return ok
}

@(private)
if_do :: proc "contextless" (m: ^Machine) -> bool {
	done := false
	run := m.run
	defer m.run = run
	for {
		m.run = run && !done
		yes := condition(m) or_return
		block_if(m, yes) or_return
		done |= yes
		// An else can stand on the next line
		at := m.at
		lines(m)
		if !takes(m, "else") {
			m.at = at
			return true
		}
		space(m)
		if !takes(m, "if") {
			m.run = run
			return block_if(m, !done)
		}
	}
}

@(private)
for_do :: proc "contextless" (m: ^Machine) -> bool {
	m.loops += 1
	defer m.loops -= 1
	space(m)
	at := m.at
	name := name_here(m)
	m.at += len(name)
	space(m)
	if name != "" && takes(m, "in") {
		if is_reserved(name) || len(name) > NAME_BYTES {
			return fail(m, .Name_Invalid, name)
		}
		return for_in(m, name)
	}
	m.at = at
	for {
		m.at = at
		yes := sees(m, "{")
		if !yes {
			yes = condition(m) or_return
		}
		block_if(m, yes) or_return
		if !m.run || !yes || !loop_goes_on(m) {
			return true
		}
		if stopped(m) {
			return false
		}
	}
}

// Takes in what ended the block of a loop.
@(private)
loop_goes_on :: proc "contextless" (m: ^Machine) -> bool {
	#partial switch m.flow {
	case .Continue: m.flow = .None
	case .Break:
		m.flow = .None
		return false
	case .Return:   return false
	}
	return true
}

// Behind the `in`: a range of numbers, or words, of which each line is one turn.
@(private)
for_in :: proc "contextless" (m: ^Machine, name: string) -> bool {
	first := m.word_count
	was := m.stops
	m.stops = {.Range}
	defer m.stops = was
	space(m)
	if sees(m, "{") || ends_at(m, m.at) {
		return fail_here(m, .Word_Missing)
	}
	word(m, split = true) or_return
	if peek(m) == '.' {
		closed := peek(m, 2) == '='
		m.at += 3
		if ends_at(m, m.at) {
			return fail_here(m, .Word_Missing)
		}
		to := word_one(m) or_return
		m.stops = was
		number, last: i64
		if m.run {
			number = number_of(m, m.words[first] if m.word_count > first else "") or_return
			last = number_of(m, to) or_return
		}
		body := m.at
		for ran := false; ; number += 1 {
			yes := m.run && (number < last || (closed && number == last))
			if !yes && ran {
				return true
			}
			m.at, ran = body, true
			digits: [20]u8
			more := turn(m, name, number_text(&digits, number), yes) or_return
			if !more || number == last {
				return true
			}
		}
	}
	m.stops = was
	for {
		space(m)
		if sees(m, "{") || ends_at(m, m.at) {
			break
		}
		word(m, split = true) or_return
	}
	body, to := m.at, m.word_count
	ran := false
	for i in first ..< to {
		rest := m.words[i]
		for item in line_next(&rest) {
			m.at, ran = body, true
			more := turn(m, name, item, m.run) or_return
			if !more {
				return true
			}
		}
	}
	return ran || block_if(m, false)
}

// One turn of a loop, with its variable.
@(private)
turn :: proc "contextless" (m: ^Machine, name, value: string, run: bool) -> (goes_on, ok: bool) {
	vars, scope := m.var_count, m.scope
	defer m.scope = scope
	defer vars_drop(m, vars)
	m.scope = vars
	if run {
		if stopped(m) { // a block with nothing in it does not ask
			return
		}
		var_set(m, name, value, true) or_return
	}
	block_if(m, run) or_return
	return run && loop_goes_on(m), true
}

@(private)
switch_do :: proc "contextless" (m: ^Machine) -> bool {
	run := m.run
	defer m.run = run
	space(m)
	if sees(m, "{") {
		return fail_here(m, .Word_Missing)
	}
	value := expression(m) or_return
	space(m)
	if !takes(m, "{") {
		return fail_here(m, .Block_Missing)
	}
	done := false
	for {
		lines(m)
		if takes(m, "}") {
			return true
		}
		if m.at >= m.end {
			return fail(m, .Incomplete)
		}
		if !sees_case(m) {
			return fail_here(m, .Unexpected)
		}
		m.at += len("case")
		m.run = run && !done
		yes := case_fits(m, value) or_return
		m.run &&= yes
		scoped(m, ':') or_return
		done |= yes
	}
}

// Also in front of a colon, which is no end of a word elsewhere.
@(private)
sees_case :: proc "contextless" (m: ^Machine) -> bool {
	was := m.stops
	defer m.stops = was
	m.stops += {.Colon}
	return sees(m, "case")
}

// The words up to the colon. None at all fit anything.
@(private)
case_fits :: proc "contextless" (m: ^Machine, value: string) -> (fits, ok: bool) {
	was := m.stops
	m.stops = {.Comma, .Colon}
	defer m.stops = was
	space(m)
	if peek(m) == ':' {
		m.at += 1
		return m.run, true
	}
	for {
		space(m)
		if ends_at(m, m.at) {
			return false, fail_here(m, .Word_Missing)
		}
		one := word_one(m) or_return
		fits |= m.run && compare(value, one) == 0
		space(m)
		switch peek(m) {
		case ',': m.at += 1
		case ':':
			m.at += 1
			return fits, true
		case: return false, fail_here(m, .Unexpected)
		}
	}
}

@(private)
return_do :: proc "contextless" (m: ^Machine) -> bool {
	space(m)
	if c := peek(m); !ends_at(m, m.at) && !sees(m, "}") && c != '#' {
		value := expression(m) or_return
		if m.run {
			m.status = u32(number_of(m, value) or_return)
		}
	}
	if m.run {
		m.flow = .Return
	}
	return true
}

// -- Procedures --

// Behind the `::`: proc(a, b) { }
@(private)
proc_make :: proc "contextless" (m: ^Machine, name: string) -> bool {
	space(m)
	if name_here(m) != "proc" {
		return fail_here(m, .Unexpected)
	}
	m.at += len("proc")
	space(m)
	if peek(m) != '(' {
		return fail_here(m, .Unexpected)
	}
	m.at += 1
	p := Procedure{name = name, params = m.at, end = m.end, script = m.script}
	for {
		_, more := param_next(m) or_return
		if !more {
			break
		}
	}
	p.body = m.at
	loops, run, parens := m.loops, m.run, m.parens
	m.loops, m.run, m.parens = 0, false, 0
	block(m) or_return
	m.loops, m.run, m.parens = loops, run, parens
	if is_reserved(name) {
		return fail(m, .Name_Invalid, name)
	}
	if !m.run {
		return true
	}
	if old := proc_find(m, name); old != nil {
		old^ = p
		return true
	}
	if m.proc_count == len(m.procs) {
		return fail(m, .Too_Many)
	}
	m.procs[m.proc_count] = p
	m.proc_count += 1
	return true
}

// The next name up to the closing bracket, which it takes.
@(private)
param_next :: proc "contextless" (m: ^Machine) -> (name: string, more, ok: bool) {
	space(m)
	if peek(m) == ')' {
		m.at += 1
		return "", false, true
	}
	name = name_here(m)
	if name == "" || is_reserved(name) || len(name) > NAME_BYTES {
		return "", false, fail_here(m, .Name_Invalid)
	}
	m.at += len(name)
	space(m)
	switch peek(m) {
	case ',': m.at += 1
	case ')':
	case: return "", false, fail_here(m, .Unexpected)
	}
	return name, true, true
}

@(private)
proc_find :: proc "contextless" (m: ^Machine, name: string) -> ^Procedure {
	for &p in m.procs[m.procs_from:m.proc_count] {
		if p.name == name {
			return &p
		}
	}
	return nil
}

@(private)
proc_call :: proc "contextless" (m: ^Machine, p: Procedure, args: []string) -> (ok: bool) {
	defer m.depth -= 1
	deeper(m) or_return
	was := m.frame
	defer m.frame = was
	defer vars_drop(m, m.vars_from)
	m.frame = {
		at = p.params, end = p.end, script = p.script, script_from = was.script_from, args = args, in_proc = true,
		vars_from = m.var_count, scope = m.var_count, top_from = was.top_from, top_to = was.top_to if was.in_proc else m.var_count, procs_from = was.procs_from,
	}
	count := 0
	for {
		name, more := param_next(m) or_return
		if !more {
			break
		}
		if count < len(args) {
			var_set(m, name, args[count], true) or_return
		}
		count += 1
	}
	if count != len(args) && count > 0 { // without names it takes any number
		return fail(m, .Wrong_Count, p.name)
	}
	m.status = 0
	return block(m)
}

// -- Commands --

// Pipelines with && and || between them, of which each decides about the next.
@(private)
chain :: proc "contextless" (m: ^Machine) -> bool {
	run := m.run
	defer m.run = run
	pipeline(m) or_return
	for {
		space(m)
		both := peek(m) == '&' && peek(m, 1) == '&'
		if !both && !(peek(m) == '|' && peek(m, 1) == '|') {
			return true
		}
		m.at += 2
		goes_on(m) or_return
		m.run = run && (m.status == 0) == both
		pipeline(m) or_return
	}
}

// Behind a sign that has to have more behind it, which can be on the next line.
@(private)
goes_on :: proc "contextless" (m: ^Machine) -> bool {
	lines(m)
	return m.at < m.end || fail(m, .Incomplete)
}

// Commands with | between them, and where the first reads and the last writes.
@(private)
pipeline :: proc "contextless" (m: ^Machine) -> bool {
	text, first_word := m.text_count, m.word_count
	defer m.text_count, m.word_count = text, first_word
	stages: [STAGES_MOST][]string
	line: Line
	count := 0
	was := m.stops
	m.stops = {}
	defer m.stops = was
	for {
		first, seen := m.word_count, false
		for {
			space(m)
			if string(m.source[m.at:min(m.at + 4, m.end)]) == "2>&1" {
				line.errors = true
				m.at += 4
				continue
			}
			if c := peek(m); c == '>' || c == '<' {
				m.at += 1
				if c == '>' && peek(m) == '>' {
					line.append = true
					m.at += 1
				}
				space(m)
				if ends_at(m, m.at) || sees(m, "}") {
					return fail_here(m, .Word_Missing)
				}
				path := word_one(m) or_return
				m.word_count -= 1 if m.run else 0 // it is no argument
				if m.run && path == "" {
					return fail(m, .Word_Missing, "the end of the line")
				}
				(&line.output if c == '>' else &line.input)^ = path
				continue
			}
			if ends_at(m, m.at) || (sees(m, "{") && seen) || sees(m, "}") {
				break
			}
			word(m, split = true) or_return
			seen = true
		}
		if !seen || (m.run && m.word_count == first) {
			return fail_here(m, .Word_Missing)
		}
		if count == len(stages) {
			return fail(m, .Too_Many)
		}
		stages[count] = m.words[first:m.word_count]
		count += 1
		if peek(m) != '|' || peek(m, 1) == '|' {
			break
		}
		m.at += 1
		goes_on(m) or_return
	}
	if !m.run {
		return true
	}
	line.stages = stages[:count]
	line.quiet = m.script != "" || m.in_proc || m.loops > 0 || m.outputs > 0
	return do_line(m, &line)
}

// Does a line whose words are known already.
do_line :: proc "contextless" (m: ^Machine, line: ^Line) -> bool {
	for words in line.stages[1:] {
		if proc_find(m, words[0]) != nil || is_script(words[0]) || words[0] == "shell" {
			return fail(m, .Not_In_Pipe, words[0])
		}
	}
	words := line.stages[0]
	p := proc_find(m, words[0])
	if p == nil && words[0] == "shell" && len(words) > 1 {
		words = words[1:]
	} else if p == nil && !is_script(words[0]) {
		return line_run(m, line)
	}
	if line.input != "" {
		return fail(m, .Not_In_Pipe, words[0])
	}
	if len(line.stages) == 1 && line.output == "" {
		return proc_call(m, p^, words[1:]) if p != nil else do_script(m, words[0], words[1:])
	}
	from := output_begin(m)
	ok := proc_call(m, p^, words[1:]) if p != nil else do_script(m, words[0], words[1:])
	output_end(m)
	if ok {
		line.text, line.has_text = string(m.output[from:m.output_count]), true
		line.stages = line.stages[1:]
		ok = line_run(m, line)
	}
	m.output_count = from
	return ok
}

// Gives a line to the host, unless the person stopped what came before: that decided whether it runs, or made its words.
@(private)
line_run :: proc "contextless" (m: ^Machine, line: ^Line) -> bool {
	if stopped(m) {
		return false
	}
	m.status = m.host.run(m.host.user_ptr, line)
	return !m.over
}

// What is printed until output_end is kept, from there on in `output`.
@(private)
output_begin :: proc "contextless" (m: ^Machine) -> (from: int) {
	m.outputs += 1
	if m.outputs == 1 {
		m.host.output(m.host.user_ptr, true)
	}
	return m.output_count
}

@(private)
output_end :: proc "contextless" (m: ^Machine) {
	m.outputs -= 1
	if m.outputs == 0 {
		m.host.output(m.host.user_ptr, false)
	}
}
