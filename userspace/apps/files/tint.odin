package files

import "lib:strings"
import "lib:ui/theme"

/*
Colors for the text in the preview. It tells comments, strings, numbers and the commonest keywords apart and nothing
else: `edit` knows the languages. Any bytes have some colors, and each step goes at least one byte on.
*/

Dialect :: enum u8 {
	None,
	Braces, // like C: // and /* */
	Hash, // like Python: #
	Script, // of the shell here: both
	Settings, // sections, keys and values
	Markup,
	Markdown,
	Typst,
}

// What a line begins in.
Tint_State :: enum u8 {
	None,
	Comment,
	Block, // of code, in Markdown and Typst
}

dialect_of :: proc "contextless" (name: string) -> Dialect {
	Ending :: struct {
		ending:  string,
		dialect: Dialect,
	}
	@(static, rodata) ENDINGS := [?]Ending {
		{".odin", .Braces}, {".c", .Braces}, {".h", .Braces}, {".cpp", .Braces}, {".hpp", .Braces}, {".cs", .Braces}, {".java", .Braces},
		{".js", .Braces}, {".ts", .Braces}, {".rs", .Braces}, {".go", .Braces}, {".zig", .Braces}, {".css", .Braces}, {".typ", .Typst}, {".json", .Braces},
		{".rk", .Script}, {".shell", .Script}, {".sh", .Hash}, {".ps1", .Hash}, {".py", .Hash}, {".rb", .Hash}, {".yaml", .Hash}, {".yml", .Hash},
		{".ini", .Settings}, {".toml", .Settings}, {".conf", .Settings}, {".cfg", .Settings},
		{".html", .Markup}, {".htm", .Markup}, {".xml", .Markup}, {".md", .Markdown}, {".markdown", .Markdown},
	}
	for e in ENDINGS {
		if strings.ends_fold(name, e.ending) {
			return e.dialect
		}
	}
	return .None
}

@(private="file")
word_is_key :: proc "contextless" (word: string) -> bool {
	switch word {
	case "if", "else", "elif", "for", "in", "while", "do", "loop", "switch", "case", "match", "default", "break", "continue", "return", "goto",
	     "defer", "when", "where", "import", "from", "package", "use", "using", "include", "foreign", "export", "extern",
	     "struct", "enum", "union", "class", "interface", "trait", "impl", "type", "typedef", "distinct", "bit_set", "map",
	     "proc", "fn", "func", "function", "def", "lambda", "static", "const", "constexpr", "let", "var", "mut", "pub", "public", "private",
	     "protected", "virtual", "new", "delete", "try", "catch", "finally", "throw", "raise", "with", "as", "and", "or", "not", "pass", "yield",
	     "async", "await", "or_return", "or_else", "or_break", "or_continue", "not_in", "cast", "transmute", "auto", "void", "bool", "int", "uint", "char",
	     "string", "float", "double", "long", "short", "unsigned", "signed", "u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64", "f32", "f64", "usize":
		return true
	}
	return false
}

@(private="file")
is_word :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c >= 0x80
}

@(private="file")
starts :: proc "contextless" (text: string, at: int, with: string) -> bool {
	return at + len(with) <= len(text) && text[at:][:len(with)] == with
}

// Behind the next `mark`, or the end of the line.
@(private="file")
behind :: proc "contextless" (text: string, from: int, mark: string) -> (end: int, found: bool) {
	for at in from ..< len(text) {
		if starts(text, at, mark) {
			return at + len(mark), true
		}
	}
	return len(text), false
}

// The part of the line that begins at a place below its end, and its color.
tint_next :: proc "contextless" (dialect: Dialect, line: string, from: int, state: ^Tint_State) -> (end: int, color: u32) {
	c := line[from]
	found: bool
	switch state^ {
	case .None:
	case .Comment:
		end, found = behind(line, from, "-->" if dialect == .Markup else "*/")
		state^ = .None if found else .Comment
		return end, theme.MUTED_HI
	case .Block:
		if starts(line, from, "```") {
			state^ = .None
		}
		return len(line), theme.CODE_STRING
	}
	first := from == 0 || line[from - 1] == ' ' || line[from - 1] == '\t'
	switch dialect {
	case .None:
		return len(line), theme.FG
	case .Braces:
		if starts(line, from, "//") {
			return len(line), theme.MUTED_HI
		}
		if starts(line, from, "/*") {
			end, found = behind(line, from + 2, "*/")
			state^ = .None if found else .Comment
			return end, theme.MUTED_HI
		}
	case .Hash, .Script:
		if first && (c == '#' || (dialect == .Script && starts(line, from, "//"))) {
			return len(line), theme.MUTED_HI
		}
		if dialect == .Script && c == '$' {
			for end = from + 1; end < len(line) && (is_word(line[end]) || line[end] == '#'); {
				end += 1
			}
			return end, theme.CODE_CONSTANT
		}
	case .Typst: // https://typst.app/docs/reference/syntax/
		if starts(line, from, "//") && (from == 0 || line[from - 1] != ':') { // else it is an address
			return len(line), theme.MUTED_HI
		}
		if starts(line, from, "/*") {
			end, found = behind(line, from + 2, "*/")
			state^ = .None if found else .Comment
			return end, theme.MUTED_HI
		}
		if starts(line, from, "```") {
			end, found = behind(line, from + 3, "```")
			state^ = .None if found else .Block
			return end, theme.CODE_STRING
		}
		if from == 0 {
			level := 0
			for level < len(line) && line[level] == '=' {
				level += 1
			}
			if level > 0 && starts(line, level, " ") {
				return len(line), theme.CODE_NAME
			}
		}
		if first && (starts(line, from, "- ") || starts(line, from, "+ ")) {
			return from + 1, theme.CODE_KEYWORD
		}
		if c == '*' || c == '$' {
			if end, found = behind(line, from + 1, line[from:][:1]); found {
				return end, theme.FG_HI if c == '*' else theme.CODE_NUMBER
			}
		}
		if c == '#' || c == '@' {
			for end = from + 1; end < len(line) && (is_word(line[end]) || line[end] == '-'); {
				end += 1
			}
			return end, theme.CODE_DIRECTIVE
		}
		if c == '\'' {
			return from + 1, theme.FG
		}
		if is_word(c) { // mostly prose, where "in" and "for" mean nothing
			for end = from + 1; end < len(line) && is_word(line[end]); {
				end += 1
			}
			return end, theme.CODE_NAME if starts(line, end, ":") && c > '9' else theme.FG
		}
	case .Settings:
		if from == 0 {
			switch c {
			case '#', ';': return len(line), theme.MUTED_HI
			case '[':      return len(line), theme.CODE_NAME
			}
			if end, found = behind(line, 0, "="); found {
				return max(end - 1, 1), theme.CODE_KEYWORD
			}
		}
	case .Markup:
		if starts(line, from, "<!--") {
			end, found = behind(line, from + 4, "-->")
			state^ = .None if found else .Comment
			return end, theme.MUTED_HI
		}
		if c == '<' {
			for end = from + 1; end < len(line) && (is_word(line[end]) || line[end] == '/' || line[end] == '-' || line[end] == '!' || line[end] == '?'); {
				end += 1
			}
			return end, theme.CODE_KEYWORD
		}
		if c == '>' {
			return from + 1, theme.CODE_KEYWORD
		}
		if c != '"' {
			for end = from + 1; end < len(line) && line[end] != '<' && line[end] != '>' && line[end] != '"'; {
				end += 1
			}
			return end, theme.FG
		}
	case .Markdown:
		if from == 0 {
			if starts(line, 0, "```") {
				state^ = .Block
				return len(line), theme.CODE_STRING
			}
			switch c {
			case '#': return len(line), theme.CODE_NAME
			case '>': return len(line), theme.MUTED_HI
			}
			if starts(line, 0, "- ") || starts(line, 0, "* ") {
				return 1, theme.CODE_KEYWORD
			}
		}
		if c == '`' {
			if end, found = behind(line, from + 1, "`"); found {
				return end, theme.CODE_STRING
			}
		}
		for end = from + 1; end < len(line) && line[end] != '`'; {
			end += 1
		}
		return end, theme.FG
	}
	switch {
	case c == '"' || c == '\'' || c == '`':
		for end = from + 1; end < len(line) && line[end] != c; end += 1 {
			end += 1 if line[end] == '\\' && c != '`' else 0
		}
		if end < len(line) || c == '"' { // else it is an apostrophe
			return min(end + 1, len(line)), theme.CODE_STRING
		}
		return from + 1, theme.FG
	case c >= '0' && c <= '9':
		for end = from + 1; end < len(line) && (is_word(line[end]) || line[end] == '.'); {
			end += 1
		}
		return end, theme.CODE_NUMBER
	case is_word(c):
		for end = from + 1; end < len(line) && is_word(line[end]); {
			end += 1
		}
		switch line[from:end] {
		case "true", "false", "nil", "null", "none", "None", "True", "False": return end, theme.CODE_CONSTANT
		}
		if word_is_key(line[from:end]) {
			return end, theme.CODE_KEYWORD
		}
		return end, theme.CODE_NAME if starts(line, end, "(") || starts(line, end, " ::") else theme.FG
	case (c == '@' || c == '#') && dialect == .Braces:
		for end = from + 1; end < len(line) && is_word(line[end]); {
			end += 1
		}
		return end, theme.CODE_DIRECTIVE
	}
	for end = from + 1; end < len(line) && (line[end] == ' ' || line[end] == '\t'); {
		end += 1
	}
	return end, theme.FG
}
