## 15 Fonts: `userspace/lib/draw/font`

- **15.1 Rasterizer:** TrueType outline coverage (0–255) from OpenType files; no GSUB/GPOS shaping or color glyphs.
- **15.2 Determinism:** Integer and fixed-point arithmetic only.
- **15.3 Auto-hinting:** Aligns baseline, x-height, cap-height, descenders, and horizontal stems to pixel rows measured from Latin glyphs, without executing TrueType bytecode instructions. Advance widths remain unhinted.
- **15.4 Blending:** Blends glyph coverage in linear light (18.3) to preserve stroke weight.
- **15.5 Safety:** Composite glyphs cap recursion depth and component count. Drawing one glyph has a limit of steps that grows with its size, about three times what the most intricate glyph seen takes, as a web page brings its own fonts and shows thousands of letters at once. One that needs more is left out.
- **15.6 Monospace grid:** `Renderer` caches recent glyphs for fixed-width terminals/editors (allowing half-cell overhang) in 512 KiB: 512 glyphs at usual sizes, at least 128 at the largest. `Grid` diffs cells per frame, in memory that the caller hands to `grid_open`; `lib:ui/app` allocates it at the first `begin`, so programs that draw with `lib:ui` do without. Bundled font: JetBrains Mono (SIL Open Font License).
- **15.7 Proportional fonts:** Liberation Sans and Serif 2.1.5 (SIL Open Font License) are as wide, letter by letter, as Helvetica and Times, for documents that count on those (2.8). Regular and bold are here, italic is not. `glyph_draw` without `hints` leaves an outline as it is, for text at fractions of a pixel or as on paper.
- **15.8 Outlines as paths:** `face_open` takes TrueType, OpenType with CFF, and bare CFF as documents embed it, and `face_path` adds a glyph to a path of `lib:draw` (18.5) in font units, for text at any size, angle, and color. It is in floating point and not hinted; the desktop keeps 15.1. A font without a character map opens too, as a document may have its own; `cmap_open` finds a certain one. A part of a composite glyph that is placed by matching points is refused, and names of TrueType glyphs (`post`) are not read. `type1_open` is for the older Type 1 fonts, which many documents made with LaTeX have: it decrypts the file where it lies and wants memory for a list of its glyphs. *(Trade-off: they are PostScript programs, and nothing here runs PostScript. It looks for the few words that the Adobe Type 1 Font Format asks each font to write in the same way.)*
- **15.9 CFF:** Adobe Technical Notes #5176 and #5177: all operators of Type 2 charstrings, accented letters of two glyphs, and CID fonts with several dictionaries. Hints are skipped. Names, codes, and CIDs are searched for from the start each time, as that takes no memory: keep a table when there are many. The nesting, the stack, and the steps of one glyph have limits.
- **15.10 WOFF2:** `woff2_unpack` makes the TrueType file again that a [WOFF2](https://www.w3.org/TR/WOFF2/) file was made of, with its transformed `glyf`, `loca` and `hmtx` tables, in memory of the caller. Collections are refused.
- **15.11 Smaller fonts:** `subset_begin` and `subset_write` make a TrueType file with only some glyphs of another, for documents that carry their fonts. Each has the number that its user gives it, and one can be there twice; parts of composite glyphs come after them. The tables are those that ISO 32000-1, 9.9 asks for, without a character map, and `subset_allowed` says what the maker of the font permits (`fsType`).

```
Font :: struct {...} // slices into the font file
open       :: proc(file: []u8) -> (f: Font, ok: bool)
Metrics    :: struct {ascent, descent, line_gap: i32} // 1/64 px
metrics    :: proc(f: ^Font, size: i32) -> Metrics
glyph_find :: proc(f: ^Font, character: rune) -> u16 // 0 if missing
advance    :: proc(f: ^Font, glyph: u16, size: i32) -> i32 // 1/64 px
Bitmap     :: struct {pixels: []u8, width, height: int, left, top: int}
hints_make :: proc(f: ^Font, size: i32, scratch: ^Scratch) -> Hints
glyph_draw :: proc(f: ^Font, glyph: u16, size: i32, hints: ^Hints, scratch: ^Scratch, into: []u8) -> (p: Bitmap, ok: bool)
Face        :: struct {kind: Face_Kind, glyphs: u32, ...} // slices into the font file
face_open   :: proc(file: []u8) -> (f: Face, error: Outline_Error)
face_matrix :: proc(f: ^Face, glyph: u32) -> draw.Mat2D // font units to a size of 1
face_path   :: proc(f: ^Face, glyph: u32, path: ^draw.Path) -> (width: f64, error: Outline_Error)
```
