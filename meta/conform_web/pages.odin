package conform_web

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "lib:html"
import "lib:url"

/*
Reftests: a page has to look like another one, its reference, or unlike it, in a window of 800 x 600.
https://web-platform-tests.org/writing-tests/reftests.html
*/

WIDTH  :: 800
HEIGHT :: 600
Pixels :: [WIDTH * HEIGHT]u32

SITE :: "http://wpt/" // stands for the suite in the addresses of its files
SITE_SAFE :: "https://wpt/" // and this in those that only work on a safe site

Link :: struct {
	path:      string,
	mismatch:  bool,
	fuzzy:     Fuzzy,
}

// How far two pictures may be apart: in one of the three colors of a pixel, and in how many pixels
Fuzzy :: struct {
	color, count: [2]int, // from, to
}

Test :: struct {
	links:  [dynamic]Link,
	reason: string, // why it cannot run here
	is_script: bool, // it is made of assertions in JavaScript
}

g_pixels: [2]^Pixels // of the test and of a reference

// What a file asks for, without drawing it
test_read :: proc(name: string) -> (t: Test) {
	t.links.allocator = context.temp_allocator
	source, ok := source_read(name)
	if !ok {
		t.reason = "cannot be read"
		return
	}
	page_load(source.text, false)
	d := &g_page.d
	fuzzies: [dynamic][2]string // the address it is for, or "", and what it says
	fuzzies.allocator = context.temp_allocator
	for id := html.ROOT; id != 0; id = html.following(d, id) {
		n := &d.nodes[id]
		if n.kind != .Element {
			continue
		}
		#partial switch n.tag {
		case .Link:
			rel, _ := html.attr(d, id, "rel")
			href, _ := html.attr(d, id, "href")
			is_mismatch := html.same(strings.trim_space(rel), "mismatch")
			if is_mismatch || html.same(strings.trim_space(rel), "match") {
				path := "" if href == "about:blank" else path_from(name, href)
				append(&t.links, Link{path = strings.clone(path, context.temp_allocator), mismatch = is_mismatch})
			}
		case .Meta:
			called, _ := html.attr(d, id, "name")
			content, _ := html.attr(d, id, "content")
			switch {
			case html.same(called, "fuzzy"):
				at := strings.last_index_byte(content, ':')
				path := path_from(name, content[:at]) if at >= 0 else ""
				append(&fuzzies, [2]string{strings.clone(path, context.temp_allocator), strings.clone(content[at + 1:], context.temp_allocator)})
			case html.same(called, "flags"):
				flags := content
				for flag in strings.fields_iterator(&flags) {
					switch flag {
					case "paged", "print": t.reason = "is for paper"
					case "interact":       t.reason = "needs a person"
					}
				}
			}
		case .Script:
			src, _ := html.attr(d, id, "src")
			t.is_script |= strings.contains(src, "testharness")
			t.reason = "needs scripts"
		}
	}
	if strings.contains(name, "-print.") {
		t.reason = "is for paper"
	}
	if strings.contains(name, ".sub.") {
		t.reason = "needs a server"
	}
	for &link in t.links {
		for f in fuzzies {
			if f[0] == link.path || f[0] == "" && link.fuzzy == {} {
				link.fuzzy = fuzzy_read(f[1])
			}
		}
	}
	return
}

// `10-15;200-300`, or `maxDifference=15;totalPixels=300`
fuzzy_read :: proc(text: string) -> (f: Fuzzy) {
	color, _, count := strings.partition(text, ";")
	for part, i in ([2]string{color, count}) {
		_, is_named, value := strings.partition(part, "=")
		from, is_range, to := strings.partition(value if is_named != "" else part, "-")
		range: [2]int
		range[0], _ = strconv.parse_int(strings.trim_space(from))
		range[1] = range[0]
		if is_range != "" {
			range[1], _ = strconv.parse_int(strings.trim_space(to))
		}
		if i == 0 {
			f.color = range
		} else {
			f.count = range
		}
	}
	return
}

page_test :: proc(name: string) -> Outcome {
	t := test_read(name)
	if len(t.links) == 0 {
		return {.Skip, t.reason} if t.is_script else {.None, ""}
	}
	if t.reason != "" {
		return {.Skip, t.reason}
	}
	for link in t.links {
		if reason := reference_check(link.path); reason != "" {
			return {.Skip, reason}
		}
	}
	matches, wants_match, is_blank := false, false, false
	note := ""
	for link in t.links {
		has_ahem := uses_ahem(name) || uses_ahem(link.path)
		page_draw(name, g_pixels_of(0), has_ahem)
		page_draw(link.path, g_pixels_of(1), has_ahem)
		color, count := pixels_differ(g_pixels[0], g_pixels[1])
		same := count == 0 || fits(color, link.fuzzy.color) && fits(count, link.fuzzy.count)
		if link.mismatch {
			if same {
				return {.Fail, fmt.tprintf("looks like %s", link.path)}
			}
			continue
		}
		wants_match = true
		if same {
			matches = true
			is_blank = is_plain(g_pixels[0]) && is_plain(g_pixels[1])
			break
		}
		if note == "" {
			note = fmt.tprintf("%d pixels differ, by up to %d", count, color)
		}
	}
	if wants_match && !matches {
		return {.Fail, note}
	}
	return {.Blank if is_blank else .Pass, ""}
}

fits :: proc(value: int, range: [2]int) -> bool {
	return value >= range[0] && value <= range[1]
}

g_pixels_of :: proc(which: int) -> ^Pixels {
	if g_pixels[which] == nil {
		g_pixels[which] = new(Pixels)
	}
	return g_pixels[which]
}

// Why a reference cannot be drawn here, or "".
reference_check :: proc(path: string) -> string {
	if path == "" {
		return ""
	}
	if strings.has_suffix(path, ".svg") {
		return "is compared with a drawing"
	}
	source, ok := source_read(path)
	if !ok {
		return "has no reference here"
	}
	page_load(source.text, false)
	for id := html.ROOT; id != 0; id = html.following(&g_page.d, id) {
		if g_page.d.nodes[id].tag == .Script {
			return "needs scripts"
		}
	}
	return ""
}

pixels_differ :: proc(a, b: ^Pixels) -> (color, count: int) {
	for i in 0 ..< len(a) {
		if (a[i] ~ b[i]) & 0xFFFFFF == 0 {
			continue
		}
		count += 1
		for shift := uint(0); shift < 24; shift += 8 {
			color = max(color, abs(int(a[i] >> shift & 255) - int(b[i] >> shift & 255)))
		}
	}
	return
}

is_plain :: proc(p: ^Pixels) -> bool {
	for c in p {
		if (c ~ p[0]) & 0xFFFFFF != 0 {
			return false
		}
	}
	return true
}

// The file that an address in another one leads to, or "" if it is not in the suite.
path_from :: proc(base, reference: string) -> string {
	bytes := make([]u8, url.BYTES_MOST, context.temp_allocator)
	whole, ok := url.resolve(bytes, fmt.tprintf("%s%s", SITE, base), reference)
	if !ok || !strings.has_prefix(whole, SITE) {
		return ""
	}
	end := strings.index_any(whole, "?#")
	path := whole[len(SITE):end if end >= 0 else len(whole)]
	if strings.contains_rune(path, '%') {
		b := strings.builder_make(context.temp_allocator)
		for i := 0; i < len(path); i += 1 {
			if path[i] == '%' && i + 2 < len(path) {
				if value, is_hex := strconv.parse_int(path[i + 1:i + 3], 16); is_hex {
					strings.write_byte(&b, u8(value))
					i += 2
					continue
				}
			}
			strings.write_byte(&b, path[i])
		}
		path = strings.to_string(b)
	}
	return path
}

// -- For a person --

show :: proc(name, folder: string) {
	t := test_read(name)
	for link, i in t.links {
		has_ahem := uses_ahem(name) || uses_ahem(link.path)
		page_draw(name, g_pixels_of(0), has_ahem)
		page_draw(link.path, g_pixels_of(1), has_ahem)
		png_write(fmt.tprintf("%s/test.png", folder), g_pixels[0])
		png_write(fmt.tprintf("%s/reference%d.png", folder, i + 1), g_pixels[1])
		color, count := pixels_differ(g_pixels[0], g_pixels[1])
		fmt.printfln("%s %s %s: %d pixels differ, by up to %d", name, "must not look like" if link.mismatch else "must look like", link.path, count, color)
	}
	if len(t.links) == 0 { // a page is worth a look all the same
		page_draw(name, g_pixels_of(0), uses_ahem(name))
		png_write(fmt.tprintf("%s/test.png", folder), g_pixels[0])
	}
	if t.reason != "" {
		fmt.printfln("It is left out: it %s", t.reason)
	}
}

png_write :: proc(path: string, p: ^Pixels) {
	bytes := png_make(p)
	if err := os.write_entire_file(path, bytes); err != nil {
		fmt.eprintln("cannot write", path)
		os.exit(1)
	}
}
