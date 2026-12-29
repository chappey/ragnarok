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
		dense, good := f32(1), true
		has_width, has_height, has_density := false, false, false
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
				start, in_parens := at, false // of which one ) closes any number
				for at < len(text) && (in_parens || !is_space(text[at]) && text[at] != ',') {
					in_parens = text[at] != ')' && (in_parens || text[at] == '(')
					at += 1
				}
				number, is_whole, fits := number_read(text[start:at - 1])
				good &= fits
				switch text[at - 1] {
				case 'x':
					good &= number >= 0 && !has_width && !has_height && !has_density
					dense, has_density = number, true
				case 'w':
					good &= is_whole && number > 0 && !has_width && !has_density
					dense, has_width = number * zoom / max(wide, 1e-3), true
				case 'h': // for later versions of the standard, and only beside a width
					good &= is_whole && number > 0 && !has_height && !has_density
					has_height = true
				case: good = false
				}
			}
		}
		if !good || has_height && !has_width || one == "" {
			continue
		}
		has_plain ||= has_width || dense == 1
		take(one, dense, zoom, &url, &density, &ok)
	}
	if !has_plain && plain != "" {
		take(plain, 1, zoom, &url, &density, &ok)
	}
	return url, max(density, 1e-4) if ok else 0, ok // as some divide by it
}

// `is_whole`: only digits. https://html.spec.whatwg.org/multipage/common-microsyntaxes.html#valid-floating-point-number
@(private)
number_read :: proc "contextless" (text: string) -> (value: f32, is_whole, ok: bool) {
	digits :: proc "contextless" (text: string, at: ^int, value: ^f64) -> (count: int) {
		for ; at^ < len(text) && is_digit(text[at^]); at^ += 1 {
			value^ = min(value^ * 10 + f64(text[at^] - '0'), 1e15)
			count += 1
		}
		return
	}
	at, number := 0, f64(0)
	is_minus := text != "" && text[0] == '-'
	at += int(is_minus)
	count := digits(text, &at, &number)
	is_whole = !is_minus && at == len(text)
	if at < len(text) && text[at] == '.' {
		at += 1
		part := f64(0)
		places := digits(text, &at, &part)
		if places == 0 {
			return
		}
		scale := f64(1)
		for _ in 0 ..< min(places, 15) {
			scale *= 10
		}
		number += part / scale
		count += places
	}
	if count == 0 {
		return
	}
	if at < len(text) && lower(text[at]) == 'e' {
		at += 1
		is_down := at < len(text) && text[at] == '-'
		if at < len(text) && (text[at] == '-' || text[at] == '+') {
			at += 1
		}
		power := f64(0)
		if digits(text, &at, &power) == 0 {
			return
		}
		for _ in 0 ..< int(min(power, 40)) {
			number = number / 10 if is_down else number * 10
		}
	}
	number = min(number, 1e6)
	return f32(-number if is_minus else number), is_whole, at == len(text)
}
