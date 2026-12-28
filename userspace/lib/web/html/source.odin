#+vet !unused-procedures
package html

/*
Which of the pictures in a `srcset` to take: the smallest that has a pixel for each one of the window, or else the
largest. `wide` is how wide it will be, in pixels of the window, of which a pixel of the page takes `zoom`. `plain` is
what `src` has, or "". `density` is how many pixels of the picture make one of the page.
https://html.spec.whatwg.org/multipage/images.html#parse-a-srcset-attribute
*/
srcset_pick :: proc "contextless" (text, plain: string, wide, zoom: f32) -> (url: string, density: f32, ok: bool) {
	take :: proc "contextless" (one: string, dense, zoom: f32, url: ^string, density: ^f32, ok: ^bool) {
		enough := zoom * 0.999
		if !ok^ || (dense >= enough && dense < density^ if density^ >= enough else dense > density^) {
			url^, density^, ok^ = one, dense, true
		}
	}
	has_plain := false // whether `src` counts as one more: not beside widths, or beside another that is as large
	for at := 0; at < len(text); {
		if is_space(text[at]) || text[at] == ',' {
			at += 1
			continue
		}
		from := at
		for at < len(text) && !is_space(text[at]) {
			at += 1
		}
		one := text[from:at]
		dense, count, good := f32(1), 0, true
		if one[len(one) - 1] == ',' {
			for one != "" && one[len(one) - 1] == ',' {
				one = one[:len(one) - 1]
			}
		} else {
			for at < len(text) && text[at] != ',' {
				if is_space(text[at]) {
					at += 1
					continue
				}
				start, depth := at, 0
				for at < len(text) && (depth > 0 || !is_space(text[at]) && text[at] != ',') {
					depth += 1 if text[at] == '(' else -1 if text[at] == ')' else 0
					at += 1
				}
				number, fits := number_read(text[start:at - 1])
				good &= fits
				switch text[at - 1] {
				case 'x':
					dense = number
					count += 1
				case 'w':
					good &= number >= 1 && wide > 0
					dense = number * zoom / max(wide, 1)
					has_plain = true
					count += 1
				case 'h': // for later versions of the standard, and only beside a width
				case: good = false
				}
			}
		}
		if !good || count > 1 || one == "" || dense <= 0 {
			continue
		}
		has_plain ||= dense == 1
		take(one, dense, zoom, &url, &density, &ok)
	}
	if !has_plain && plain != "" {
		take(plain, 1, zoom, &url, &density, &ok)
	}
	return
}

@(private)
number_read :: proc "contextless" (text: string) -> (value: f32, ok: bool) {
	part := f32(0)
	for i in 0 ..< len(text) {
		switch c := text[i]; c {
		case '0' ..= '9':
			ok = true
			if part == 0 {
				value = min(value * 10 + f32(c - '0'), 1e6)
			} else {
				value += f32(c - '0') * part
				part /= 10
			}
		case '.':
			if part != 0 {
				return 0, false
			}
			part = 0.1
		case: return 0, false
		}
	}
	return
}
