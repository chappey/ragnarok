#+vet !unused-procedures
/*
How everything on the screen looks, on a grid of 4 pixels: the only place with colors. They are variables, since
the user can choose other ones while a program runs, so no table that lasts may have them in it. Services 5.12
*/
package theme

Name :: enum u32 {
	Dark, // JetBrains Dark
	Light, // JetBrains Light
	Contrast, // text of at least 7:1 on black. WCAG 2.2, 1.4.6
}

// 0x00RRGGBB
Palette :: struct {
	bg, hover, surface, border, border_hi, selected, muted, muted_hi, fg, fg_hi: u32,
	accent, ok, warn, err, white, found: u32,
	code_keyword, code_string, code_number, code_name, code_constant, code_directive: u32,
}

@(private, rodata)
palettes := [Name]Palette {
	.Dark = {
		bg = 0x1E1F22, hover = 0x26282E, surface = 0x2B2D30, border = 0x313438, border_hi = 0x4B5059, selected = 0x2E436E,
		muted = 0x6F737A, muted_hi = 0x7A7E85, fg = 0xBCBEC4, fg_hi = 0xCED0D6,
		accent = 0x57AAF7, ok = 0x499C54, warn = 0xC29E4A, err = 0xD64D5B, white = 0xFFFFFF, found = 0x2D543F,
		code_keyword = 0xCF8E6D, code_string = 0x6AAB73, code_number = 0x2AACB8,
		code_name = 0x56A8F5, code_constant = 0xC77DBB, code_directive = 0xB3AE60,
	},
	.Light = {
		bg = 0xFFFFFF, hover = 0xEBECF0, surface = 0xF2F3F5, border = 0xD3D5DB, border_hi = 0xA8ADBD, selected = 0xC2D6FC,
		muted = 0x818594, muted_hi = 0x6C707E, fg = 0x27282E, fg_hi = 0x000000,
		accent = 0x3574F0, ok = 0x208A3C, warn = 0xA46704, err = 0xDB3B4B, white = 0xFFFFFF, found = 0xC5E5CC,
		code_keyword = 0x0033B3, code_string = 0x067D17, code_number = 0x1750EB,
		code_name = 0x00627A, code_constant = 0x871094, code_directive = 0x7A6A00,
	},
	.Contrast = {
		bg = 0x000000, hover = 0x202020, surface = 0x101010, border = 0x707070, border_hi = 0xFFFFFF, selected = 0x003C9E,
		muted = 0xA8A8A8, muted_hi = 0xC8C8C8, fg = 0xFFFFFF, fg_hi = 0xFFFFFF,
		accent = 0x4C9BFF, ok = 0x3FE05A, warn = 0xFFD000, err = 0xFF8080, white = 0xFFFFFF, found = 0x006020,
		code_keyword = 0xFFB070, code_string = 0x80F090, code_number = 0x40E0F0,
		code_name = 0x80C8FF, code_constant = 0xF0A0F0, code_directive = 0xF0E060,
	},
}

g_name: Name // the one in use

BG, HOVER, SURFACE, BORDER, BORDER_HI, SELECTED, MUTED, MUTED_HI, FG, FG_HI: u32
ACCENT, OK, WARN, ERR: u32
WHITE: u32 // on ACCENT
FOUND: u32 // behind what a search has found
CODE_KEYWORD, CODE_STRING, CODE_NUMBER, CODE_NAME, CODE_CONSTANT, CODE_DIRECTIVE: u32 // text of programs

// Before anything is drawn, and then again for everything.
set :: proc "contextless" (name: Name) {
	g_name = name if name <= max(Name) else .Dark // it may come from outside
	p := &palettes[g_name]
	BG, HOVER, SURFACE, BORDER, BORDER_HI = p.bg, p.hover, p.surface, p.border, p.border_hi
	SELECTED, MUTED, MUTED_HI, FG, FG_HI = p.selected, p.muted, p.muted_hi, p.fg, p.fg_hi
	ACCENT, OK, WARN, ERR, WHITE, FOUND = p.accent, p.ok, p.warn, p.err, p.white, p.found
	CODE_KEYWORD, CODE_STRING, CODE_NUMBER = p.code_keyword, p.code_string, p.code_number
	CODE_NAME, CODE_CONSTANT, CODE_DIRECTIVE = p.code_name, p.code_constant, p.code_directive
}

GAP_IN      :: 4 // pixels
GAP_OUT     :: 8
BORDER_SIZE :: 2
RADIUS      :: 8 // of round corners
PADDING     :: 8 // between a window's edge and its text
