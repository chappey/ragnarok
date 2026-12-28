#+vet !unused-procedures
package css

import "lib:web/html"

// A rule as it stands in a sheet, for those who look at sheets as a list of rules. Nothing in it is understood here.
Rule_Text :: struct {
	all:  string,
	head: string, // up to its block or its `;`, without spaces around it
	body: string, // of its block
	has_block: bool,
	open:  int, // so many } are missing at the end of `all`, as the sheet ended first
	is_cut: bool, // it ended in the middle of a string or a comment
}

/*
Takes the next rule from a sheet, or from the block of a rule that has others in it.
https://www.w3.org/TR/css-syntax-3/#consume-list-of-rules
*/
rule_next :: proc "contextless" (text: ^string) -> (r: Rule_Text, ok: bool) {
	t := text^
	at := 0
	for { // what is between two rules
		for at < len(t) && html.is_space(t[at]) {
			at += 1
		}
		if at + 1 >= len(t) || t[at] != '/' || t[at + 1] != '*' {
			break
		}
		at = comment_end(t, at)
	}
	if at >= len(t) {
		text^ = ""
		return
	}
	from, body := at, 0
	curly, round := 0, 0
	scan: for at < len(t) {
		switch t[at] {
		case '\\':
			at += 1
		case '/':
			if at + 1 < len(t) && t[at + 1] == '*' {
				at = comment_end(t, at)
				r.is_cut = at == len(t) && (len(t) < 2 || t[len(t) - 2:] != "*/")
				continue
			}
		case '"', '\'':
			quote := t[at]
			at += 1
			for at < len(t) && t[at] != quote && t[at] != '\n' {
				at += 2 if t[at] == '\\' else 1
			}
			r.is_cut = at >= len(t)
		case '(', '[':
			round += 1
		case ')', ']':
			round = max(round - 1, 0)
		case '{':
			if curly == 0 && round == 0 {
				r.head, body, r.has_block = trim(t[from:at]), at + 1, true
			}
			curly += 1
		case '}':
			round = 0
			curly -= 1
			if curly == 0 && r.has_block {
				r.body = t[body:at]
				at += 1
				break scan
			}
			curly = max(curly, 0)
		case ';':
			if curly == 0 && round == 0 {
				r.head = trim(t[from:at])
				at += 1
				break scan
			}
		}
		at += 1
	}
	at = min(at, len(t))
	r.all, text^ = t[from:at], t[at:]
	if r.has_block && r.body == "" && t[at - 1] != '}' {
		r.body, r.open = t[body:at], curly
	}
	if !r.has_block && r.head == "" {
		r.head = trim(r.all)
	}
	return r, true
}

@(private = "file")
comment_end :: proc "contextless" (t: string, from: int) -> int {
	for at := from + 2; at + 1 < len(t); at += 1 {
		if t[at] == '*' && t[at + 1] == '/' {
			return at + 2
		}
	}
	return len(t)
}

@(private = "file")
trim :: proc "contextless" (text: string) -> string {
	from, to := 0, len(text)
	for from < to && html.is_space(text[from]) {
		from += 1
	}
	for to > from && html.is_space(text[to - 1]) {
		to -= 1
	}
	return text[from:to]
}
