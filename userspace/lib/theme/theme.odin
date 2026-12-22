/*
How everything on the screen looks: JetBrains Dark, on a grid of 4 pixels. The only place with colors.
*/
package theme

// 0x00RRGGBB
BG        :: u32(0x1E1F22)
HOVER     :: u32(0x26282E)
SURFACE   :: u32(0x2B2D30)
BORDER    :: u32(0x313438)
BORDER_HI :: u32(0x4B5059)
SELECTED  :: u32(0x2E436E)
MUTED     :: u32(0x6F737A)
MUTED_HI  :: u32(0x7A7E85)
FG        :: u32(0xBCBEC4)
FG_HI     :: u32(0xCED0D6)
ACCENT    :: u32(0x57AAF7)
OK        :: u32(0x499C54)
WARN      :: u32(0xC29E4A)
ERR       :: u32(0xD64D5B)
WHITE     :: u32(0xFFFFFF)
FOUND     :: u32(0x2D543F) // behind what a search has found

// Text of programs
CODE_KEYWORD   :: u32(0xCF8E6D)
CODE_STRING    :: u32(0x6AAB73)
CODE_NUMBER    :: u32(0x2AACB8)
CODE_NAME      :: u32(0x56A8F5)
CODE_CONSTANT  :: u32(0xC77DBB)
CODE_DIRECTIVE :: u32(0xB3AE60)

GAP_IN      :: 4 // pixels
GAP_OUT     :: 8
BORDER_SIZE :: 2
RADIUS      :: 8 // of round corners
PADDING     :: 8 // between a window's edge and its text
