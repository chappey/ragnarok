package svg

import "lib:encoding/xml"
import "lib:strings"

// What the elements of a drawing are called, and the sheets in it

@(private)
IDS_MOST   :: 2048 // our choice, like the next one
@(private)
RULES_MOST :: 256

@(private)
Id :: struct {
	name: string,
	hash: u32, // of the name, so that few of them have to be compared
	at:   int, // where the element begins, in the text
}

// https://www.w3.org/TR/SVG2/struct.html#Core.attrib
@(private)
id_add :: proc "contextless" (d: ^Drawing, attributes: string, at: int) {
	if d.id_count < IDS_MOST {
		if name, ok := xml.attribute(attributes, "id"); ok && name != "" {
			d.ids[d.id_count] = {name, name_hash(name), at}
			d.id_count += 1
		}
	}
}

// FNV-1a: http://www.isthe.com/chongo/tech/comp/fnv/
@(private)
name_hash :: proc "contextless" (name: string) -> u32 {
	hash := u32(0x811C9DC5)
	for i in 0 ..< len(name) {
		hash = (hash ~ u32(name[i])) * 0x01000193
	}
	return hash
}

// Each shape can ask for one, so all that is done for it counts.
@(private)
id_find :: proc "contextless" (r: ^Render, name: string) -> ^Id {
	if name == "" {
		return nil
	}
	hash := name_hash(name)
	charge(r, r.d.id_count / 4 + len(name)) // a number is looked at in less time than a pixel is drawn
	for &one in r.d.ids[:r.d.id_count] {
		if one.hash == hash && is_name(r, one.name, name) {
			return &one
		}
	}
	return nil
}

// For two with the same hash: a file can be made so that all of them have it.
@(private)
is_name :: proc "contextless" (r: ^Render, a, b: string) -> bool {
	charge(r, len(b) if len(a) == len(b) else 0)
	return a == b
}

/*
A rule of a <style>, for one of its selectors: a name of an element, a class, an id, or these together. Rules with other
selectors, and all that begins with an @, are passed over.
https://www.w3.org/TR/SVG2/styling.html#StyleElement
*/
@(private)
Rule :: struct {
	tag, class, id: string,
	list:           string, // its declarations
	specificity:    int, // https://www.w3.org/TR/selectors-4/#specificity-rules
}

@(private)
rules_read :: proc "contextless" (d: ^Drawing, text: string) {
	rest := text
	for {
		rest = blank_skip(rest)
		if rest == "" {
			return
		}
		end := 0
		for end < len(rest) && rest[end] != '{' && rest[end] != ';' {
			end += 1
		}
		if end == len(rest) {
			return
		}
		names := rest[:end]
		if names == "" {
			names = "@"
		}
		if rest[end] == ';' {
			rest = rest[end + 1:]
			continue
		}
		first := end + 1
		depth := 1
		for end = first; end < len(rest); end += 1 {
			depth += 1 if rest[end] == '{' else -1 if rest[end] == '}' else 0
			if depth == 0 {
				break
			}
		}
		list := rest[first:end]
		rest = rest[min(end + 1, len(rest)):]
		if names[0] == '@' {
			continue
		}
		for names != "" {
			if rule, ok := selector_read(trimmed(part_take(&names, ','))); ok && d.rule_count < RULES_MOST {
				rule.list = list
				at := d.rule_count
				for at > 0 && d.rules[at - 1].specificity > rule.specificity {
					d.rules[at] = d.rules[at - 1]
					at -= 1
				}
				d.rules[at] = rule
				d.rule_count += 1
			}
		}
	}
}

// White space and comments, and what XML puts around a sheet
@(private = "file")
blank_skip :: proc "contextless" (text: string) -> string {
	rest := text
	for rest != "" {
		if strings.is_space(rest[0]) || rest[0] == '}' {
			rest = rest[1:]
		} else if xml.begins(rest, "/*") {
			none := false
			end := xml.end_find(rest, 2, "*/", &none)
			rest = rest[end:] if end > 0 else ""
		} else {
			break
		}
	}
	return rest
}

@(private = "file")
selector_read :: proc "contextless" (text: string) -> (rule: Rule, ok: bool) {
	for at := 0; at < len(text); {
		sign := text[at]
		first := at
		if sign == '.' || sign == '#' {
			at += 1
			first = at
		} else if at > 0 {
			return
		}
		for at < len(text) && ((strings.lower(text[at]) >= 'a' && strings.lower(text[at]) <= 'z') || text[at] == '-' || text[at] == '_' || text[at] >= 0x80 || (text[at] >= '0' && text[at] <= '9')) {
			at += 1
		}
		name := text[first:at]
		if name == "" {
			if text != "*" {
				return
			}
			at += 1
			continue
		}
		switch {
		case sign == '#' && rule.id == "":    rule.id, rule.specificity = name, rule.specificity + 100
		case sign == '.' && rule.class == "": rule.class, rule.specificity = name, rule.specificity + 10
		case sign == '.', sign == '#':        return
		case:                                 rule.tag, rule.specificity = name, rule.specificity + 1
		}
	}
	return rule, text != ""
}

@(private)
rule_fits :: proc "contextless" (rule: ^Rule, tag, id, classes: string) -> bool {
	if (rule.tag != "" && rule.tag != tag) || (rule.id != "" && rule.id != id) {
		return false
	}
	if rule.class == "" {
		return true
	}
	rest := classes
	for rest != "" {
		if trimmed(part_take(&rest, ' ')) == rule.class {
			return true
		}
	}
	return false
}
