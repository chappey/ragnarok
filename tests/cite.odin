package tests

import "core:testing"
import "lib:cite"

@(test)
cite_marks :: proc(t: ^testing.T) {
	Case :: struct {
		line: string,
		mark: cite.Mark,
		ok:   bool,
	}
	cases := []Case {
		{"# Services", {title = "Services", level = 1}, true},
		{"## 22 Tools: `lib/tool`", {{22, 0}, "Tools: `lib/tool`", "", 2}, true},
		{"### 2.1 Spawning", {{2, 1}, "Spawning", "", 3}, true},
		{"## 3D graphics", {title = "3D graphics", level = 2}, true},
		{"- **22.13 What a tool looks at:** Files.", {{22, 13}, "What a tool looks at", " Files.", 0}, true},
		{"- **8.10 Errors** in the log", {{8, 10}, "Errors", " in the log", 0}, true},
		{"- **1.2** `init` is first", {{1, 2}, "", " `init` is first", 0}, true},
		{"- **1.2*", {}, false},
		{"- **Explicit bounds.** Capacities", {}, false},
		{"- **22 of them:** no", {}, false},
		{"- **1.2 never ends", {}, false},
		{"- **1.2", {}, false},
		{"#", {}, false},
		{"##22 No blank", {}, false},
		{"", {}, false},
	}
	for c in cases {
		mark, ok := cite.mark_read(c.line)
		testing.expectf(t, ok == c.ok, "%s", c.line)
		if ok {
			testing.expect_value(t, mark, c.mark)
		}
	}
}

@(test)
cite_citations :: proc(t: ^testing.T) {
	Case :: struct {
		text:  string,
		cites: []string,
	}
	cases := []Case {
		{"Services 22.13", {"Services 22.13"}},
		{"(Services 22.2, 22.5 and Security 3).", {"Services 22.2", "22.5", "Security 3"}},
		{"Services 12.1–12.3, https://a.example/9", {"Services 12.1", "12.3"}},
		{"Services 3.7, 512 bytes, ABI 5.", {"Services 3.7", "ABI 5"}},
		{"Services 3.7 and 4, or 5", {"Services 3.7", "4"}},
		{"services 3.7, Webservices 2, MyServices 4, Services, Services x, Services 0", {}},
		{"Program 2.10. Drivers", {"Program 2.10"}},
		{"Services 12345", {}},
	}
	for c in cases {
		r := cite.Reader{text = c.text}
		count := 0
		for found in cite.next(&r) {
			if testing.expectf(t, count < len(c.cites), "too many in %s", c.text) {
				testing.expect_value(t, c.text[found.from:found.to], c.cites[count])
			}
			count += 1
		}
		testing.expectf(t, count == len(c.cites), "%d in %s", count, c.text)
	}

	own := cite.Reader{text = "(5.30) of Services 3 (2, 3.1), (4.1, 4.2 and Security 6.1, 6.2) (7.1 s) (8) 9.1 (9.2", has_own = true}
	numbers := []cite.Citation{{cite.OWN, {5, 30}, 0, 0}, {7, {3, 0}, 0, 0}, {cite.OWN, {4, 1}, 0, 0}, {cite.OWN, {4, 2}, 0, 0}, {6, {6, 1}, 0, 0}, {6, {6, 2}, 0, 0}}
	for wanted in numbers {
		found, ok := cite.next(&own)
		testing.expect(t, ok)
		testing.expect_value(t, found.document, wanted.document)
		testing.expect_value(t, found.number, wanted.number)
	}
	_, more := cite.next(&own)
	testing.expect(t, !more)

	// Whatever a text holds, it ends, and all that is found lies within it, one behind the other.
	dice: Dice
	parts := []string{"Services ", "ABI", " ", "3", ".", "12", ", ", " and ", "–", "x", "- **", "**", "#", "\xE2", "(", ")"}
	for _ in 0 ..< 20_000 {
		text: [64]u8
		count := 0
		for _ in 0 ..< roll(&dice, 12) {
			count += copy(text[count:], parts[roll(&dice, len(parts))])
		}
		cite.mark_read(string(text[:count]))
		r := cite.Reader{text = string(text[:count]), has_own = roll(&dice, 2) == 0}
		last := 0
		for found in cite.next(&r) {
			testing.expect(t, found.from >= last && found.to > found.from && found.to <= count && found.number.section > 0)
			last = found.to
		}
	}
}
