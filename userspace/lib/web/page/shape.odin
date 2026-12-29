package page

import "lib:web/css"
import "lib:web/layout"

// Pictures that say how lines run beside a float. https://www.w3.org/TR/css-shapes-1/#shapes-from-image

@(private = "file")
SHAPE_PIXELS :: 2 << 20 // our choice: one that is drawn larger has no shape
@(private)
SHAPES_MOST  :: 16 // our choice: pictures that are asked for as shapes alone

// For each row of pixels where the first and the last one are that are solid enough. See layout.Picture_Edges.
@(private)
picture_edges :: proc "contextless" (user_ptr: rawptr, s: ^css.Style, pick: ^css.Pick, at: layout.Rect, threshold: f32, into: []css.Edge) -> (count: int, ok: bool) {
	p := (^Page)(user_ptr)
	if pick.url.count > 0 && p.shape_count < len(p.shapes) {
		p.shapes[p.shape_count] = pick^
		p.shape_count += 1
	}
	w, h := int(min(at.w, SHAPE_PIXELS) + 0.5), int(min(at.h, SHAPE_PIXELS) + 0.5)
	if w * h > SHAPE_PIXELS {
		return
	}
	if w == 0 || h == 0 {
		return 0, true
	}
	from, is_paint := pick_open(p, s, pick, {w, h}) or_return
	solid :: #force_inline proc "contextless" (p: ^Page, from: ^Picture, is_paint: bool, w, h, x, y: int, least: f32) -> bool {
		color := table_color(p, gradient_at(&p.gradient, x, y)) if is_paint else picture_at(from.surface, {0, 0, w, h}, x, y)
		return f32(color >> 24) > least
	}
	least := threshold * 255
	last := [2]int{0, 0} // of the rows above, which are the same since `top`
	top := 0
	for y in 0 ..= h {
		row := [2]int{0, 0}
		if y < h {
			x := 0
			for x < w && !solid(p, &from, is_paint, w, h, x, y, least) {
				x += 1
			}
			if x < w {
				end := w
				for !solid(p, &from, is_paint, w, h, end - 1, y, least) {
					end -= 1
				}
				row = {x, end}
			}
			if row == last {
				continue
			}
		}
		if last != {} {
			if count + 2 > len(into) {
				return 0, false
			}
			for x, i in last {
				into[count + i] = {{at.x + f32(x), at.y + f32(top)}, {at.x + f32(x), at.y + f32(y)}}
			}
			count += 2
		}
		last, top = row, y
	}
	return count, true
}

// Asks for the pictures that are only shapes, as the program gets those that are painted.
@(private)
shapes_ask :: proc "contextless" (p: ^Page) {
	if !p.has_page {
		return
	}
	for &pick in p.shapes[:p.shape_count] {
		url_picture(p, &pick)
	}
}
