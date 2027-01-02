package page

import "lib:draw"
import "lib:draw/svg"
import "lib:web/css"

// Several pictures at once, each with its part of all. https://www.w3.org/TR/css-images-4/#cross-fade-function

// As large as those with a size of their own are on average, or nothing if none has one
@(private)
fades_size :: proc "contextless" (p: ^Page, fades: []css.Fade, zoom: f32) -> [2]f32 {
	sum: [2]f32
	parts := f32(0)
	for &one in fades {
		if from, own, ok := url_picture(p, &one.pick); ok && !svg.is_shape(from.loose) {
			sum += own * one.part
			parts += one.part
		}
	}
	return sum * zoom / parts if parts > 0 else {}
}

// Adds them up aside, a band of rows at a time, with 16 bits for each part of a color
@(private)
fades_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, fades: []css.Fade) {
	seen := draw.intersect(r, to.clip)
	if seen.w <= 0 || seen.h <= 0 || seen.w > GROUP_PIXELS {
		return
	}
	if p.in_group { // the room aside is taken, so only the strongest one is there
		most := &fades[0]
		for &one in fades {
			most = &one if one.part > most.part else most
		}
		if from, is_paint, ok := pick_open(p, s, &most.pick, {r.w, r.h}); ok && is_paint {
			gradient_paint(p, to, r)
		} else if ok {
			picture_draw(to, r, from)
		}
		return
	}
	WHOLE :: 255 * 256 // what is solid, or as bright as can be
	rows := GROUP_PIXELS / seen.w
	for top := seen.y; top < seen.y + seen.h; top += rows {
		count := min(rows, seen.y + seen.h - top) * seen.w
		alpha_red, green_blue := p.group[0][:count], p.group[1][:count]
		for i in 0 ..< count {
			alpha_red[i], green_blue[i] = 0, 0
		}
		for &one in fades {
			from, is_paint, ok := pick_open(p, s, &one.pick, {r.w, r.h})
			if !ok {
				continue
			}
			for i in 0 ..< count {
				x, y := seen.x + i % seen.w, top + i / seen.w
				color := table_color(p, gradient_at(&p.gradient, x - r.x, y - r.y)) if is_paint else picture_at(from, r, x, y)
				strength := f32(color >> 24) * one.part * 256
				alpha_red[i] += u32(strength) << 16 | u32(f32(color >> 16 & 255) * strength / 255)
				green_blue[i] += u32(f32(color >> 8 & 255) * strength / 255) << 16 | u32(f32(color & 255) * strength / 255)
			}
		}
		for i in 0 ..< count {
			pixel := &to.pixels[(top + i / seen.w) * to.pitch + seen.x + i % seen.w]
			rest := WHOLE - alpha_red[i] >> 16
			mixed := u32(0)
			for above, k in ([3]u32{alpha_red[i] & 0xFFFF, green_blue[i] >> 16, green_blue[i] & 0xFFFF}) {
				below := pixel^ >> uint(16 - 8 * k) & 255
				mixed = mixed << 8 | min((above + below * rest / 255 + 128) >> 8, 255)
			}
			pixel^ = mixed
		}
	}
}
