#+vet !unused-procedures
package draw

// Rectangles of whole pixels, and cutting them up into the parts of a window.

Rect :: struct {
	x, y, w, h: int, // nothing is inside if w or h is not above 0
}

// What two have in common.
intersect :: proc "contextless" (a, b: Rect) -> Rect {
	x, y := max(a.x, b.x), max(a.y, b.y)
	return {x, y, max(min(a.x + a.w, b.x + b.w) - x, 0), max(min(a.y + a.h, b.y + b.h) - y, 0)}
}

// Smaller by that much at each side, or larger if it is below 0.
inset :: proc "contextless" (r: Rect, by: int) -> Rect {
	return {r.x + by, r.y + by, max(r.w - 2 * by, 0), max(r.h - 2 * by, 0)}
}

contains :: proc "contextless" (r: Rect, p: [2]int) -> bool {
	return p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h
}

is_empty :: proc "contextless" (r: Rect) -> bool {
	return r.w <= 0 || r.h <= 0
}

// These four take a part off one side and leave the rest in `r`. The part is no larger than what is there.
split_top :: proc "contextless" (r: ^Rect, height: int) -> Rect {
	h := clamp(height, 0, max(r.h, 0))
	part := Rect{r.x, r.y, r.w, h}
	r.y, r.h = r.y + h, r.h - h
	return part
}

split_bottom :: proc "contextless" (r: ^Rect, height: int) -> Rect {
	h := clamp(height, 0, max(r.h, 0))
	r.h -= h
	return {r.x, r.y + r.h, r.w, h}
}

split_left :: proc "contextless" (r: ^Rect, width: int) -> Rect {
	w := clamp(width, 0, max(r.w, 0))
	part := Rect{r.x, r.y, w, r.h}
	r.x, r.w = r.x + w, r.w - w
	return part
}

split_right :: proc "contextless" (r: ^Rect, width: int) -> Rect {
	w := clamp(width, 0, max(r.w, 0))
	r.w -= w
	return {r.x + r.w, r.y, w, r.h}
}
