package edit

/*
The smaller languages. As in syntax.odin, each procedure says where the token at a place ends and what it is. They know
just enough for that: what is wrong in a text gets some color all the same.
*/

@(private="file")
space_end :: proc "contextless" (text: []u8, from: int) -> int {
	at := from
	for at < len(text) && (text[at] == ' ' || text[at] == '\t') {
		at += 1
	}
	return at
}

@(private="file")
is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

// Behind the quote that ends what begins at a place, or the end of the line. ok is false if there is none.
@(private="file")
quote_end :: proc "contextless" (text: []u8, from: int, escapes: bool) -> (end: int, ok: bool) {
	for end = from + 1; end < len(text) && text[end] != text[from]; end += 1 {
		end += 1 if escapes && text[end] == '\\' else 0
	}
	return min(end + 1, len(text)), end < len(text)
}

// The end of a word that may have dashes in it.
@(private="file")
dashed_end :: proc "contextless" (text: []u8, from: int) -> int {
	at := from
	for at < len(text) && (is_name(text[at]) || text[at] == '-') {
		at += 1
	}
	return at
}

// https://www.rfc-editor.org/rfc/rfc8259.html#section-2
json_token :: proc "contextless" (text: []u8, from: int) -> (end: int, token: Token) {
	switch text[from] {
	case '"':
		end, _ = quote_end(text, from, true)
		return end, .Name if starts(text, space_end(text, end), ":") else .String
	case '-', '0' ..= '9':
		for end = from + 1; end < len(text) && (is_name(text[end]) || is_in_number(text[end])); {
			end += 1
		}
		return end, .Number
	}
	if is_name(text[from]) {
		return name_end(text, from), .Constant
	}
	return from + 1, .Plain
}

// Of a number, behind its first digit
@(private="file")
is_in_number :: proc "contextless" (c: u8) -> bool {
	return c == '.' || c == '-' || c == '+'
}

// Services 38
ini_token :: proc "contextless" (l: ^Lexer, text: []u8, from: int) -> (end: int, token: Token) {
	if from > l.start {
		return len(text), .String
	}
	at := space_end(text, from)
	switch {
	case starts(text, at, "#"): return len(text), .Comment
	case starts(text, at, "["): return len(text), .Name
	}
	end = until(text, at, "=")
	return end + 1, .Keyword if end < len(text) else .Plain
}

// https://www.w3.org/TR/css-syntax-3/#tokenization
css_token :: proc "contextless" (l: ^Lexer, text: []u8, from: int) -> (end: int, token: Token) {
	c := text[from]
	switch {
	case l.raw || starts(text, from, "/*"): // a comment
		end = until(text, from if l.raw else from + 2, "*/")
		l.raw = end == len(text)
		return end + 2, .Comment
	case c == '"' || c == '\'':
		end, _ = quote_end(text, from, true)
		return end, .String
	case c == '{':
		l.depth += 1 if l.depth < max(u8) else 0
	case c == '}':
		l.depth -= 1 if l.depth > 0 else 0
	case c == '@':
		return dashed_end(text, from + 1), .Directive
	case c == '!':
		return dashed_end(text, from + 1), .Constant
	case c == '#':
		return dashed_end(text, from + 1), .Number if l.depth > 0 else .Name
	case is_digit(c) || (c == '.' && from + 1 < len(text) && is_digit(text[from + 1])):
		for end = from + 1; end < len(text) && (is_name(text[end]) || text[end] == '.' || text[end] == '%'); {
			end += 1
		}
		return end, .Number
	case c == '.':
		return dashed_end(text, from + 1), .Name
	case is_name(c) || c == '-':
		end = dashed_end(text, from)
		return end, .Name if l.depth == 0 else .Keyword if starts(text, space_end(text, end), ":") else .Plain
	}
	return from + 1, .Plain
}

// https://html.spec.whatwg.org/multipage/syntax.html
html_token :: proc "contextless" (l: ^Lexer, text: []u8, from: int) -> (end: int, token: Token) {
	c := text[from]
	switch l.inside {
	case .Comment:
		end = until(text, from, "-->")
		l.inside = .Comment if end == len(text) else .Text
		return end + 3, .Comment
	case .Tag:
		if l.quote != 0 {
			for end = from; end < len(text) && text[end] != l.quote; {
				end += 1
			}
			l.quote = l.quote if end == len(text) else 0
			return end + 1, .String
		}
		switch {
		case c == '>':
			l.inside, l.element = l.element, .Text
			return from + 1, .Keyword
		case c == '"' || c == '\'':
			l.quote = c
			return from + 1, .String
		case is_name(c) || c == '-':
			return dashed_end(text, from), .Name
		}
		return from + 1, .Keyword if c == '/' else .Plain
	case .Script, .Style:
		close := "</script" if l.inside == .Script else "</style"
		if starts(text, from, close) {
			l.inside, l.raw, l.depth = .Tag, false, 0
			return from + len(close), .Keyword
		}
		if l.inside == .Script {
			return until(text, from + 1, close), .Plain
		}
		return css_token(l, text[:until(text, from, close)], from)
	case .Text:
	}
	switch {
	case starts(text, from, "<!--"):
		l.inside = .Comment
		return from + 4, .Comment
	case starts(text, from, "<!") || starts(text, from, "<?"):
		return until(text, from, ">") + 1, .Directive
	case c == '<':
		closing := starts(text, from, "</")
		name := from + (2 if closing else 1)
		end = dashed_end(text, name)
		if end == name {
			return end, .Plain
		}
		l.inside, l.element = .Tag, .Text
		if !closing {
			switch string(text[name:end]) {
			case "script": l.element = .Script
			case "style":  l.element = .Style
			}
		}
		return end, .Keyword
	case c == '&':
		for end = from + 1; end < len(text) && (is_name(text[end]) || text[end] == '#'); {
			end += 1
		}
		if starts(text, end, ";") {
			return end + 1, .Constant
		}
		return from + 1, .Plain
	}
	for end = from + 1; end < len(text) && text[end] != '<' && text[end] != '&'; {
		end += 1
	}
	return end, .Plain
}

// https://typst.app/docs/reference/syntax/
typst_token :: proc "contextless" (l: ^Lexer, text: []u8, from: int) -> (end: int, token: Token) {
	c := text[from]
	switch {
	case l.comments > 0 || starts(text, from, "/*"):
		return comment_end(l, text, from), .Comment
	case l.raw:
		end = until(text, from, "```")
		l.raw = end == len(text)
		return end + 3, .String
	case starts(text, from, "```"):
		l.raw = true
		return from + 3, .String
	case starts(text, from, "//") && (from == 0 || text[from - 1] != ':'): // else it is an address
		return len(text), .Comment
	}
	if from == l.start {
		at := space_end(text, from)
		level := at
		for level < len(text) && text[level] == '=' {
			level += 1
		}
		if level > at && starts(text, level, " ") {
			return len(text), .Name
		}
		if starts(text, at, "- ") || starts(text, at, "+ ") {
			return at + 1, .Keyword
		}
		if at > from {
			return at, .Plain
		}
	}
	switch c {
	case '"', '`', '$', '*':
		if e, ok := quote_end(text, from, c != '`'); ok {
			return e, .Number if c == '$' else .Strong if c == '*' else .String
		}
	case '#':
		end = dashed_end(text, from + 1)
		return end, word_of_typst(string(text[from + 1:end]), .Directive)
	case '@':
		return dashed_end(text, from + 1), .Constant
	case '<':
		if end = dashed_end(text, from + 1); end > from + 1 && starts(text, end, ">") {
			return end + 1, .Constant
		}
	case '0' ..= '9':
		for end = from + 1; end < len(text) && (is_name(text[end]) || text[end] == '.' || text[end] == '%'); {
			end += 1
		}
		return end, .Number
	}
	if is_name(c) {
		end = dashed_end(text, from)
		return end, .Name if starts(text, end, ":") && !starts(text, end, "::") else .Plain
	}
	return from + 1, .Plain
}

@(private="file")
word_of_typst :: proc "contextless" (word: string, other: Token) -> Token {
	switch word {
	case "let", "set", "show", "import", "include", "if", "else", "for", "in", "while", "return", "break", "continue", "context":
		return .Keyword
	case "none", "auto", "true", "false":
		return .Constant
	}
	return other
}

// Services 70
shell_token :: proc "contextless" (l: ^Lexer, text: []u8, from: int) -> (end: int, token: Token) {
	c := text[from]
	begins := from == l.start || is_break(text[from - 1])
	switch c {
	case '#':
		if begins && (from == l.start || from + 1 == len(text) || text[from + 1] == ' ') {
			return len(text), .Comment
		}
	case '/':
		if begins && starts(text, from, "//") {
			return len(text), .Comment
		}
	case '"', '\'':
		end, _ = quote_end(text, from, false)
		return end, .String
	case '$':
		end = from + 1
		if starts(text, end, "(") || starts(text, end, "#") {
			return end + 1, .Constant
		}
		if starts(text, end, "{") {
			return until(text, end, "}") + 1, .Constant
		}
		return name_end(text, end), .Constant
	case '-':
		if begins {
			return dashed_end(text, from + 1), .Directive
		}
	case '|', '<', '>', '&', ';', '{', '}', ':', '=':
		return from + 1, .Keyword
	}
	if !is_name(c) {
		return from + 1, .Plain
	}
	end = name_end(text, from)
	if !begins {
		return end, .Plain
	}
	switch string(text[from:end]) {
	case "if", "else", "for", "in", "switch", "case", "break", "continue", "return", "proc":
		return end, .Keyword
	}
	if starts(text, space_end(text, end), "::") {
		return end, .Name
	}
	digits := true
	for d in text[from:end] {
		digits &&= is_digit(d)
	}
	return end, .Number if digits else .Plain
}

@(private="file")
is_break :: proc "contextless" (c: u8) -> bool {
	switch c {
	case ' ', '\t', '|', '<', '>', ';', '&', '(', '{', '!':
		return true
	}
	return false
}

// C, and what looks like it. https://en.cppreference.com/w/c/language
c_token :: proc "contextless" (l: ^Lexer, text: []u8, from: int) -> (end: int, token: Token) {
	c := text[from]
	switch {
	case l.raw || starts(text, from, "/*"): // a comment
		end = until(text, from if l.raw else from + 2, "*/")
		l.raw = end == len(text)
		return end + 2, .Comment
	case starts(text, from, "//"):
		return len(text), .Comment
	case c == '"' || c == '\'':
		end, _ = quote_end(text, from, true)
		return end, .String
	case c == '#' && space_end(text, l.start) == from:
		return name_end(text, space_end(text, from + 1)), .Directive
	case c == '<' && c_includes(text[l.start:from]):
		return until(text, from, ">") + 1, .String
	case is_digit(c):
		for end = from + 1; end < len(text) && (is_name(text[end]) || text[end] == '.' || text[end] == '\''); {
			end += 1
		}
		return end, .Number
	case !is_name(c):
		return from + 1, .Plain
	}
	end = name_end(text, from)
	word := string(text[from:end])
	switch word {
	case "auto", "break", "case", "const", "constexpr", "continue", "default", "do", "else", "enum", "extern", "for", "goto", "if", "inline",
	     "register", "restrict", "return", "sizeof", "static", "struct", "switch", "typedef", "typeof", "union", "volatile", "while",
	     "alignas", "alignof", "static_assert", "thread_local", "class", "namespace", "template", "public", "private", "protected", "virtual",
	     "using", "new", "delete", "operator", "this", "void", "char", "short", "int", "long", "float", "double", "signed", "unsigned", "bool":
		return end, .Keyword
	case "true", "false", "nullptr", "NULL":
		return end, .Constant
	}
	if len(word) > 2 && word[len(word) - 2:] == "_t" {
		return end, .Keyword
	}
	if starts(text, space_end(text, end), "(") {
		return end, .Name
	}
	capitals := len(word) > 1
	for i in 0 ..< len(word) {
		capitals &&= word[i] < 'a' || word[i] > 'z'
	}
	return end, .Constant if capitals else .Plain
}

@(private="file")
c_includes :: proc "contextless" (before: []u8) -> bool {
	at := space_end(before, 0)
	return starts(before, at, "#") && starts(before, space_end(before, at + 1), "include")
}
