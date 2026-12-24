#+vet !unused-procedures
package ui

import "lib:draw"
import "lib:theme"

// Parts beside those that nearly every window has.

// Where one is in something longer, at the right of `r`: `shown` of `all` can be seen, from `first` on. Nothing if that is
// all of it. It gets wider and brighter below the pointer.
scrollbar :: proc "contextless" (c: ^Context, r: draw.Rect, first, shown, all: int) {
	if all <= shown || shown <= 0 || draw.is_empty(r) {
		return
	}
	spot_add(c, r, r.h)
	over := draw.contains(r, c.pointer)
	width := min(theme.GAP_IN + 2 if over else theme.GAP_IN, r.w)
	length := clamp(r.h * shown / all, min(line_height(c), r.h), r.h)
	y := r.y + (r.h - length) * clamp(first, 0, all - shown) / (all - shown)
	draw.rounded_rect(c.surface, {r.x + r.w - width, y, width, length}, width / 2, theme.MUTED_HI if over else theme.BORDER_HI)
}
