package edit

import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:ui/theme"

/*
Colors for programs and other texts; languages.odin has the smaller ones. This only takes a text apart into words,
strings and comments, line by line, and does not understand it. What a line begins in, such as a comment, is remembered every few KiB, so a
picture never needs all that is above it. Nothing here can fail: any bytes have some colors.
*/

LEXED_BYTES :: 4096 // our choice: of a line. The rest has no colors, and changes nothing for the next one
MARK_BYTES  :: 4096 // our choice: between two places whose state is known

Language :: enum u8 {
	None,
	Odin,
	Markdown,
	Typst,
	Shell,
	Json,
	Ini,
	Css,
	Html,
	C,
}

Token :: enum u8 {
	Plain,
	Keyword,
	String,
	Number,
	Comment,
	Name, // where something gets its name
	Constant,
	Directive,
	Strong,
}

token_color :: proc "contextless" (token: Token) -> u32 {
	switch token {
	case .Plain:
	case .Keyword:   return theme.CODE_KEYWORD
	case .String:    return theme.CODE_STRING
	case .Number:    return theme.CODE_NUMBER
	case .Comment:   return theme.MUTED_HI
	case .Name:      return theme.CODE_NAME
	case .Constant:  return theme.CODE_CONSTANT
	case .Directive: return theme.CODE_DIRECTIVE
	case .Strong:    return theme.FG_HI
	}
	return theme.FG
}

// What a line begins in.
State :: struct {
	comments: u16, // that are open, one in the other
	raw:      bool, // a string in backquotes
	fence:    u8, // the sign that opened a block of code, or 0
	quote:    u8, // of a value of HTML that goes on
	inside:   Inside, // for HTML
	element:  Inside, // what the tag that is open begins
	depth:    u8, // blocks of CSS
}

Inside :: enum u8 {
	Text,
	Comment,
	Tag,
	Script,
	Style,
}

Lexer :: struct {
	using state: State,
	text:        []u8,
	language:    Language,
	start, end:  int, // of the line, as far as it is looked at
	at:          int, // the end of the current token
	token:       Token, // and what it is
	unclosed:    bool, // no more backquotes in this line,
	unstrong:    bool, // and no more **
}

language_of :: proc "contextless" (path: string) -> Language {
	Ending :: struct {
		ending:   string,
		language: Language,
	}
	@(static, rodata) ENDINGS := [?]Ending {
		{".odin", .Odin}, {".md", .Markdown}, {".typ", .Typst}, {".rk", .Shell}, {".shell", .Shell}, {".json", .Json}, {".ini", .Ini},
		{".css", .Css}, {".html", .Html}, {".htm", .Html}, {".svg", .Html}, {".xml", .Html},
		{".c", .C}, {".h", .C}, {".cc", .C}, {".cpp", .C}, {".hpp", .C}, {".glsl", .C},
	}
	for e in ENDINGS {
		if strings.ends_fold(path, e.ending) {
			return e.language
		}
	}
	return .None
}

// What a comment begins with, and ends with if not with its line. Nothing: there are none.
comment_marks :: proc "contextless" (language: Language) -> (open, close: string) {
	switch language {
	case .Odin, .Typst, .C: return "//", ""
	case .Shell, .Ini:     return "#", ""
	case .Css:             return "/*", "*/"
	case .Html, .Markdown: return "<!--", "-->"
	case .Json, .None:
	}
	return "", ""
}

// The text changes from here on.
known_forget :: proc "contextless" (from: int) {
	for g.known_count > 1 && g.known[g.known_count - 1].at > from {
		g.known_count -= 1
	}
	if g.last_lex.at >= from {
		g.last_lex.valid = false
	}
}

// Begins at the start of a line, with all that is known of what is above.
lexer_open :: proc "contextless" (line: int) -> (l: Lexer) {
	l.text, l.language = g.text[:g.count], g.language
	if g.language == .None {
		return
	}
	if g.last_lex.valid && g.last_lex.at == line {
		l.state = g.last_lex.state
		return
	}
	mark := min(line / MARK_BYTES, g.known_count - 1)
	for g.known[mark].at > line {
		mark -= 1
	}
	at := g.known[mark].at
	l.state = g.known[mark].state
	if g.last_lex.valid && g.last_lex.at > at && g.last_lex.at < line {
		at, l.state = g.last_lex.at, g.last_lex.state
	}
	for at < line {
		lexer_line(&l, at)
		lexer_finish(&l)
		at = line_end(at) + 1
		for g.known_count < len(g.known) && g.known_count * MARK_BYTES <= at {
			g.known[g.known_count] = {at, l.state}
			g.known_count += 1
		}
	}
	g.last_lex = {true, line, l.state}
	return
}

lexer_line :: proc "contextless" (l: ^Lexer, start: int) {
	end := start
	for end < min(len(l.text), start + LEXED_BYTES) && l.text[end] != '\n' {
		end += 1
	}
	l^ = {state = l.state, text = l.text, language = l.language, start = start, end = end, at = start}
}

// Goes through the rest of the line, for what it leaves open.
lexer_finish :: proc "contextless" (l: ^Lexer) {
	for l.language != .None && l.at < l.end {
		token_next(l)
	}
	if l.end - l.start == LEXED_BYTES && l.inside == .Tag { // most likely it is closed in what was not looked at
		l.inside, l.quote = .Text, 0
	}
}

// The color of a place in the line. Ask from left to right.
lexer_color :: proc "contextless" (l: ^Lexer, at: int) -> u32 {
	if l.language == .None || at >= l.end {
		return theme.FG
	}
	for at >= l.at {
		token_next(l)
	}
	return token_color(l.token)
}

@(private="file")
token_next :: proc "contextless" (l: ^Lexer) {
	was := l.at
	line := l.text[:l.end]
	switch l.language {
	case .Odin:     l.at, l.token = odin_token(l, line, was)
	case .Markdown: l.at, l.token = markdown_token(l, line, was)
	case .Typst:    l.at, l.token = typst_token(l, line, was)
	case .Shell:    l.at, l.token = shell_token(l, line, was)
	case .Json:     l.at, l.token = json_token(line, was)
	case .Ini:      l.at, l.token = ini_token(l, line, was)
	case .Css:      l.at, l.token = css_token(l, line, was)
	case .Html:     l.at, l.token = html_token(l, line, was)
	case .C:        l.at, l.token = c_token(l, line, was)
	case .None:     l.at, l.token = l.end, .Plain
	}
	l.at = clamp(l.at, was + 1, l.end)
}

is_name :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c >= 0x80
}

starts :: proc "contextless" (text: []u8, at: int, with: string) -> bool {
	return at + len(with) <= len(text) && string(text[at:][:len(with)]) == with
}

// Where `mark` is next, or the end.
until :: proc "contextless" (text: []u8, from: int, mark: string) -> int {
	for at in from ..< len(text) {
		if starts(text, at, mark) {
			return at
		}
	}
	return len(text)
}

name_end :: proc "contextless" (text: []u8, from: int) -> int {
	at := from
	for at < len(text) && is_name(text[at]) {
		at += 1
	}
	return at
}

// -- Odin. https://odin-lang.org/docs/overview/#lexical-elements-and-literals --

odin_token :: proc "contextless" (l: ^Lexer, text: []u8, from: int) -> (end: int, token: Token) {
	switch {
	case l.comments > 0:                                return comment_end(l, text, from), .Comment
	case l.raw:
		end = until(text, from, "`")
		l.raw = end == len(text)
		return end + 1, .String
	case starts(text, from, "//"):                      return len(text), .Comment
	case starts(text, from, "/*"):                      return comment_end(l, text, from), .Comment
	}
	c := text[from]
	switch c {
	case '`':
		l.raw = true
		return from + 1, .String
	case '"', '\'':
		for end = from + 1; end < len(text) && text[end] != c; end += 1 {
			end += 1 if text[end] == '\\' else 0
		}
		return end + 1, .String
	case '0' ..= '9':
		for end = from; end < len(text) && (is_name(text[end]) || (text[end] == '.' && !starts(text, end, ".."))); {
			end += 1
		}
		return end, .Number
	case '#', '@':
		end = from + 1
		if end < len(text) && (text[end] == '(' || text[end] == '+') {
			end += 1
		}
		return name_end(text, end), .Directive
	}
	if !is_name(c) {
		return from + 1, .Plain
	}
	end = name_end(text, from)
	token = word_token(string(text[from:end]))
	if token == .Plain {
		behind := end
		for behind < len(text) && text[behind] == ' ' {
			behind += 1
		}
		token = .Name if starts(text, behind, "::") else .Plain
	}
	return
}

// Comments can be in comments. https://odin-lang.org/docs/overview/#comments
comment_end :: proc "contextless" (l: ^Lexer, text: []u8, from: int) -> int {
	for at := from; at < len(text); at += 1 {
		if starts(text, at, "/*") {
			l.comments += 1 if l.comments < max(u16) else 0
			at += 1
		} else if starts(text, at, "*/") {
			l.comments -= 1
			at += 1
			if l.comments == 0 {
				return at + 1
			}
		}
	}
	return len(text)
}

@(private="file")
word_token :: proc "contextless" (word: string) -> Token {
	switch word {
	case "asm", "auto_cast", "bit_field", "bit_set", "break", "case", "cast", "context", "continue", "defer", "distinct", "do", "dynamic",
	     "else", "enum", "fallthrough", "for", "foreign", "if", "import", "in", "map", "matrix", "not_in", "or_break", "or_continue",
	     "or_else", "or_return", "package", "proc", "return", "struct", "switch", "transmute", "typeid", "union", "using", "when", "where":
		return .Keyword
	case "bool", "b8", "b16", "b32", "b64", "int", "i8", "i16", "i32", "i64", "i128", "uint", "u8", "u16", "u32", "u64", "u128", "uintptr",
	     "f16", "f32", "f64", "rune", "string", "cstring", "rawptr", "any":
		return .Keyword
	case "true", "false", "nil":
		return .Constant
	}
	return .Plain
}

// -- Markdown. https://spec.commonmark.org/0.31.2/ --

markdown_token :: proc "contextless" (l: ^Lexer, text: []u8, from: int) -> (end: int, token: Token) {
	if from == l.start {
		at := from
		for at < len(text) && (text[at] == ' ' || text[at] == '\t') {
			at += 1
		}
		if starts(text, at, "```") || starts(text, at, "~~~") {
			if l.fence == 0 || l.fence == text[at] {
				l.fence = text[at] if l.fence == 0 else 0
			}
			return len(text), .String
		}
		if l.fence != 0 {
			return len(text), .String
		}
		level := at
		for level < len(text) && text[level] == '#' {
			level += 1
		}
		if level > at && level - at <= 6 && (level == len(text) || text[level] == ' ') {
			return len(text), .Name
		}
		if starts(text, at, ">") {
			return len(text), .Comment
		}
		if starts(text, at, "- ") || starts(text, at, "* ") || starts(text, at, "+ ") {
			return at + 1, .Keyword
		}
		_, digits := strconv.read_u64(string(text[at:]))
		if digits > 0 && (starts(text, at + digits, ". ") || starts(text, at + digits, ") ")) {
			return at + digits + 1, .Keyword
		}
	}
	switch text[from] {
	case '`':
		if !l.unclosed {
			end = until(text, from + 1, "`")
			l.unclosed = end == len(text)
			if !l.unclosed {
				return end + 1, .String
			}
		}
	case '*':
		if !l.unstrong && starts(text, from, "**") {
			end = until(text, from + 2, "**")
			l.unstrong = end == len(text)
			if !l.unstrong {
				return end + 2, .Strong
			}
		}
	case '[': // a link; the first [ inside of it begins anew, so no part is looked at twice
		for end = from + 1; end < len(text) && text[end] != ']' && text[end] != '['; {
			end += 1
		}
		if starts(text, end, "](") {
			return end + 1, .Name
		}
	case '(':
		if from > l.start && text[from - 1] == ']' {
			for end = from + 1; end < len(text) && text[end] != ')' && text[end] != '('; {
				end += 1
			}
			return end + 1, .Comment
		}
	case '|':
		return from + 1, .Comment
	}
	for end = from + 1; end < len(text) && !ipc.has("`*[(|", text[end]); {
		end += 1
	}
	return end, .Plain
}
