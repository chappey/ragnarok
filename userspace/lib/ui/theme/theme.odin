#+vet !unused-procedures
/*
How everything on the screen looks, on a grid of 4 pixels: the only place with colors. They are variables, since
the user can choose other ones while a program runs, so no table that lasts may have them in it. Services 5.12
*/
// [doc:services/05#5]
package theme

Name :: enum u32 {
	Dark, // cool slate
	Light, // JetBrains Light
	Contrast, // text of at least 7:1 on black. WCAG 2.2, 1.4.6
}

// 0x00RRGGBB
Palette :: struct {
	bg, hover, surface, border, border_hi, selected, muted, muted_hi, fg, fg_hi: u32,
	border_lo, line, accent, on_accent, ok, warn, err, white, found: u32,
	glass, glass_high, shadow: u32,
	code_keyword, code_string, code_number, code_name, code_constant, code_directive: u32,
}

// Pages for paper take theirs from .Light, whatever the screen has.
@(rodata)
palettes := [Name]Palette {
	.Dark = {
		bg = 0x161920, hover = 0x282D38, surface = 0x20242C, border = 0x313744, border_hi = 0x4A5366, selected = 0x2A4166,
		muted = 0x6B7385, muted_hi = 0x8C95A6, fg = 0xC0C7D4, fg_hi = 0xD8DEE9, border_lo = 0x2E3440, line = 0x343B48, glass = 230, glass_high = 242, shadow = 88,
		accent = 0x62B0FF, on_accent = 0x11151C, ok = 0x5DB075, warn = 0xE5A94C, err = 0xE05D6C, white = 0xFFFFFF, found = 0x2D543F,
		code_keyword = 0xCF8E6D, code_string = 0x6AAB73, code_number = 0x2AACB8,
		code_name = 0x56A8F5, code_constant = 0xC77DBB, code_directive = 0xB3AE60,
	},
	.Light = {
		bg = 0xFFFFFF, hover = 0xEBECF0, surface = 0xF2F3F5, border = 0xD3D5DB, border_hi = 0xA8ADBD, selected = 0xC2D6FC,
		muted = 0x818594, muted_hi = 0x6C707E, fg = 0x27282E, fg_hi = 0x000000,
		border_lo = 0xC9CCD6, line = 0xC9CCD6, glass = 245, glass_high = 250, shadow = 44, accent = 0x3574F0, on_accent = 0xFFFFFF, ok = 0x208A3C, warn = 0xA46704, err = 0xDB3B4B, white = 0xFFFFFF, found = 0xC5E5CC,
		code_keyword = 0x0033B3, code_string = 0x067D17, code_number = 0x1750EB,
		code_name = 0x00627A, code_constant = 0x871094, code_directive = 0x7A6A00,
	},
	.Contrast = {
		bg = 0x000000, hover = 0x202020, surface = 0x101010, border = 0x707070, border_hi = 0xFFFFFF, selected = 0x003C9E,
		muted = 0xA8A8A8, muted_hi = 0xC8C8C8, fg = 0xFFFFFF, fg_hi = 0xFFFFFF,
		border_lo = 0x707070, line = 0xA8A8A8, glass = 255, glass_high = 255, shadow = 88, accent = 0x4C9BFF, on_accent = 0x000000, ok = 0x3FE05A, warn = 0xFFD000, err = 0xFF8080, white = 0xFFFFFF, found = 0x006020,
		code_keyword = 0xFFB070, code_string = 0x80F090, code_number = 0x40E0F0,
		code_name = 0x80C8FF, code_constant = 0xF0A0F0, code_directive = 0xF0E060,
	},
}

g_name: Name // the one in use

BG, HOVER, SURFACE, BORDER, BORDER_HI, SELECTED, MUTED, MUTED_HI, FG, FG_HI: u32
ACCENT, OK, WARN, ERR: u32
ON_ACCENT: u32 // text there
BORDER_LO, LINE: u32 // around windows without the keys, and around what floats above all
GLASS: u32 // of 255: how much the parts of the bar hide of what is behind
GLASS_HIGH: u32 // the same for what hangs from the bar: more, as there is text behind it
SHADOW: u32 // of 256: how dark it is right beside what stands above the rest
WHITE: u32
FOUND: u32 // behind what a search has found
CODE_KEYWORD, CODE_STRING, CODE_NUMBER, CODE_NAME, CODE_CONSTANT, CODE_DIRECTIVE: u32 // text of programs

// Before anything is drawn, and then again for everything.
set :: proc "contextless" (name: Name) {
	g_name = name if name <= max(Name) else .Dark // it may come from outside
	p := &palettes[g_name]
	BG, HOVER, SURFACE, BORDER, BORDER_HI = p.bg, p.hover, p.surface, p.border, p.border_hi
	SELECTED, MUTED, MUTED_HI, FG, FG_HI = p.selected, p.muted, p.muted_hi, p.fg, p.fg_hi
	ACCENT, OK, WARN, ERR, WHITE, FOUND = p.accent, p.ok, p.warn, p.err, p.white, p.found
	ON_ACCENT, BORDER_LO, LINE = p.on_accent, p.border_lo, p.line
	GLASS, GLASS_HIGH, SHADOW = p.glass, p.glass_high, p.shadow
	CODE_KEYWORD, CODE_STRING, CODE_NUMBER = p.code_keyword, p.code_string, p.code_number
	CODE_NAME, CODE_CONSTANT, CODE_DIRECTIVE = p.code_name, p.code_constant, p.code_directive
}

// `part` of 255 of a color over the ground. draw.blend is right for the edges of shapes, but mixes light: over a dark
// ground little of a color would already be much, and over a light one much would be little.
tint :: proc "contextless" (color, part: u32) -> (mixed: u32) {
	for shift := u32(0); shift < 24; shift += 8 {
		mixed |= ((BG >> shift & 0xFF) * (255 - part) + (color >> shift & 0xFF) * part + 127) / 255 << shift
	}
	return
}

GAP_IN      :: 4 // pixels
GAP_OUT     :: 8
BORDER_SIZE :: 2
RADIUS      :: 8 // of round corners
RADIUS_HIGH :: 10 // of windows, and of what stands above them
PADDING     :: 8 // between a window's edge and its text
