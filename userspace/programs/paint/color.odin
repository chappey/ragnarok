package paint

import "lib:ui/theme"

// The colors to paint with and to choose from. All are 0x00RRGGBB.

COLORS      :: 24 // in a palette
RECENT_MOST :: 12 // our choice
HUES        :: 6 * 256 // from red over yellow, green, cyan, blue and magenta to red

Palette :: enum u8 {
	Standard,
	Valknut,
	Retro,
}

g_color: u32 // black
g_color_back: u32 = 0xFFFFFF
g_palette: Palette
g_recent: [RECENT_MOST]u32
g_recent_count: int
g_hsv: Hsv // of g_hsv_color. Gray has no hue and black no saturation, so both are kept from before
g_hsv_color: u32

Hsv :: struct {
	hue, saturation, value: int, // below HUES, and up to 255
}

palette_name :: proc "contextless" (palette: Palette) -> string {
	@(static, rodata) NAMES := [Palette]string{.Standard = "Standard", .Valknut = "Valknut", .Retro = "Retro"}
	return NAMES[palette]
}

palette_color :: proc "contextless" (number: int) -> u32 {
	// The 16 of VGA in two rows, first the dark ones. Behind them come some of the theme, which can change.
	@(static, rodata)
	STANDARD := [16]u32{
		0x000000, 0x808080, 0x800000, 0x808000, 0x008000, 0x008080, 0x000080, 0x800080,
		0xFFFFFF, 0xC0C0C0, 0xFF0000, 0xFFFF00, 0x00FF00, 0x00FFFF, 0x0000FF, 0xFF00FF,
	}
	// Six each: slate, Embers, Fire and Ice
	@(static, rodata)
	VALKNUT := [COLORS]u32{
		0x0B0E14, 0x161920, 0x20242C, 0x313744, 0x4A5366, 0x8C95A6,
		0x4A160C, 0x7E2412, 0xB93C1B, 0xF55F2D, 0xF98A62, 0xFDC0A8,
		0x5C3A08, 0x99650F, 0xD8942A, 0xFFBE46, 0xFFD683, 0xFFEDC4,
		0x12384A, 0x1F6481, 0x3C9AC2, 0x6ECDF5, 0xA5E0F9, 0xDDF4FD,
	}
	// Four greens of an early hand-held console, and hues of home computers around 1985
	@(static, rodata)
	RETRO := [COLORS]u32{
		0x0F380F, 0x306230, 0x8BAC0F, 0x9BBC0F, 0x000000, 0x444444, 0x888888, 0xBBBBBB,
		0xFFFFFF, 0x880000, 0xFF7777, 0xCC44CC, 0x5B2A86, 0x0000AA, 0x0088FF, 0xAAFFEE,
		0x00806A, 0x00CC55, 0xAAFF66, 0xEEEE77, 0xFFB000, 0xDD8855, 0x664400, 0x2B1B0E,
	}
	switch g_palette {
	case .Valknut: return VALKNUT[number]
	case .Retro:   return RETRO[number]
	case .Standard:
	}
	switch number {
	case 0 ..< 16: return STANDARD[number]
	case 16:       return theme.ERR
	case 17:       return theme.CODE_KEYWORD
	case 18:       return theme.WARN
	case 19:       return theme.OK
	case 20:       return theme.CODE_NUMBER
	case 21:       return theme.ACCENT
	case 22:       return theme.CODE_CONSTANT
	}
	return theme.MUTED
}

// The next color of the palette, or its first if it does not have this one.
color_step :: proc "contextless" (by: int) {
	at := -1 if by > 0 else 0
	for i in 0 ..< COLORS {
		if palette_color(i) == g_color {
			at = i
			break
		}
	}
	g_color = palette_color((at + by + COLORS) % COLORS)
}

// It was painted with, so it is the first of the recent ones now.
color_used :: proc "contextless" (color: u32) {
	at := 0
	for at < g_recent_count && g_recent[at] != color {
		at += 1
	}
	if at == g_recent_count {
		g_recent_count = min(g_recent_count + 1, RECENT_MOST)
		at = g_recent_count - 1
	}
	for ; at > 0; at -= 1 {
		g_recent[at] = g_recent[at - 1]
	}
	g_recent[0] = color
}

hsv_color :: proc "contextless" (hsv: Hsv) -> u32 {
	v, part := hsv.value, hsv.hue % 256
	low := (v * (255 - hsv.saturation) + 127) / 255
	falling := (v * (255 * 256 - hsv.saturation * part) + 255 * 128) / (255 * 256)
	rising := (v * (255 * 256 - hsv.saturation * (256 - part)) + 255 * 128) / (255 * 256)
	c: [3]int
	switch hsv.hue / 256 {
	case 0:  c = {v, rising, low}
	case 1:  c = {falling, v, low}
	case 2:  c = {low, v, rising}
	case 3:  c = {low, falling, v}
	case 4:  c = {rising, low, v}
	case:    c = {v, low, falling}
	}
	return u32(c.r) << 16 | u32(c.g) << 8 | u32(c.b)
}

// `was` has what a gray or black does not tell.
color_hsv :: proc "contextless" (color: u32, was: Hsv) -> (hsv: Hsv) {
	r, g, b := int(color >> 16 & 255), int(color >> 8 & 255), int(color & 255)
	high, low := max(r, g, b), min(r, g, b)
	hsv = was
	hsv.value = high
	by := high - low
	if high > 0 {
		hsv.saturation = (by * 255 + high / 2) / high
	}
	if by == 0 {
		return
	}
	switch high {
	case r: hsv.hue = (g - b) * 256 / by
	case g: hsv.hue = 2 * 256 + (b - r) * 256 / by
	case:   hsv.hue = 4 * 256 + (r - g) * 256 / by
	}
	hsv.hue = (hsv.hue + HUES) % HUES
	return
}

// What the picker shows: the color in use, however that was chosen.
hsv_follow :: proc "contextless" () {
	if g_hsv_color != g_color {
		g_hsv, g_hsv_color = color_hsv(g_color, g_hsv), g_color
	}
}

hsv_choose :: proc "contextless" (hsv: Hsv) {
	g_hsv = {clamp(hsv.hue, 0, HUES - 1), clamp(hsv.saturation, 0, 255), clamp(hsv.value, 0, 255)}
	g_color = hsv_color(g_hsv)
	g_hsv_color = g_color
}
