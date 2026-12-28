#+vet !unused-procedures
package css

import "lib:web/html"

// How wide the picture of an element will be, as its attribute `sizes` says it, in pixels of the window: the first
// length whose condition fits, or else the whole window.
// https://html.spec.whatwg.org/multipage/images.html#parse-a-sizes-attribute
source_width :: proc "contextless" (c: ^Sheets, sizes: string) -> f32 {
	used := c.used
	defer c.used = used
	all := keep(c, sizes)
	r := Reader{c, int(all.at), int(all.at + all.count)}
	font := Sizes{font = 16 * c.zoom, root = 16 * c.zoom, line = 18 * c.zoom}
	for {
		from, last := r.at, r.at
		value, ok := f32(0), false
		t: Token
		for {
			t = next_solid(&r)
			if t.kind == .End || t.kind == .Comma {
				break
			}
			last, ok = int(t.at), false
			#partial switch t.kind {
			case .Dimension:
				if unit, known := unit_find(text_of(c, t.text)); known {
					value, ok = in_pixels(c, t.number, unit, &font), true
				}
			case .Number: value, ok = 0, t.number == 0
			case .Open:   block_skip(&r)
			case .Function:
				if name := text_of(c, t.text); math_is(name) {
					sum := function_read(&r, &font, name, 0)
					value, ok = sum.px, sum.ok && sum.type == .Length && sum.percent == 0
				} else {
					block_skip(&r)
				}
			}
		}
		if ok && value >= 0 && media_fits(c, from, last) {
			return value
		}
		if t.kind == .End {
			return c.width
		}
	}
}

// Whether a type of a <source> is one that can be shown. The parameters behind a ; are not looked at.
// https://html.spec.whatwg.org/multipage/images.html#update-the-source-set
source_type_fits :: proc "contextless" (type: string) -> bool {
	name := type
	for i in 0 ..< len(type) {
		if type[i] == ';' || html.is_space(type[i]) {
			name = type[:i]
			break
		}
	}
	for known in ([?]string{"image/jpeg", "image/jpg", "image/png", "image/gif", "image/webp", "image/svg+xml", "image/x-icon", ""}) {
		if html.same(name, known) {
			return true
		}
	}
	return false
}
