#+vet !unused-procedures
/*
Style sheets: which look each element of a page has. Services 62

CSS Syntax 3, of December 2021     https://www.w3.org/TR/css-syntax-3/
Selectors 4, of January 2026       https://www.w3.org/TR/selectors-4/
Cascading and Inheritance 5, of January 2022  https://www.w3.org/TR/css-cascade-5/
Conditional Rules 3, of August 2024           https://www.w3.org/TR/css-conditional-3/
Nesting 1, of January 2026                    https://www.w3.org/TR/css-nesting-1/
Environment Variables 1, of September 2025    https://www.w3.org/TR/css-env-1/
Values and Units 4                 https://www.w3.org/TR/css-values-4/
Custom Properties 1                https://www.w3.org/TR/css-variables-1/
Grid Layout 1, of March 2025       https://www.w3.org/TR/css-grid-1/
Media Queries 4                    https://www.w3.org/TR/mediaqueries-4/
Backgrounds and Borders 3          https://www.w3.org/TR/css-backgrounds-3/
Masking 1, for mask-image, and what is clipped away   https://www.w3.org/TR/css-masking-1/
Transforms 1, in the plane         https://www.w3.org/TR/css-transforms-1/
Sizing 4, for aspect-ratio and contain-intrinsic-size  https://www.w3.org/TR/css-sizing-4/
Containment 3, for @container, of August 2022 https://www.w3.org/TR/css-contain-3/
Lists and Counters 3, of November 2020        https://www.w3.org/TR/css-lists-3/
Counter Styles 3, for counter() and counters(), without @counter-style and symbols()   https://www.w3.org/TR/css-counter-styles-3/
Animations 1, of March 2023        https://www.w3.org/TR/css-animations-1/
Anchor Positioning 1, without anchor-center and @position-try   https://drafts.csswg.org/css-anchor-position-1/
Motion Path 1, without the shorthand   https://drafts.csswg.org/motion-1/
Multi-column Layout 1, Fragmentation 3        https://www.w3.org/TR/css-multicol-1/ https://www.w3.org/TR/css-break-3/
Shapes 1, for shape-outside and clip-path https://www.w3.org/TR/css-shapes-1/
Viewport 1, for zoom               https://drafts.csswg.org/css-viewport/
Fonts 4, without what a font has to have itself, as its small capitals and ligatures. For @font-face see face.odin   https://www.w3.org/TR/css-fonts-4/

The parts that pages made of text need. Left out: how an animation moves, fonts from the network,
@scope and revert-layer. A property or value that is not known here is passed over, as the syntax wants it, and what
stood there before it counts.
*/
// [doc:services/62#62]
package css

import "lib:encoding/charset"
import "lib:web/html"

Span :: html.Span // of Sheets.bytes
Id   :: html.Id

// A length, or a word in its place
Len :: struct {
	px:   f32,
	part: i16, // in 1/100 of a percent of something that only the layout knows
	kind: Len_Kind,
	calc: Calc, // whether it came from a calc-size(). See calc_size.odin
}
#assert(size_of(Len) == 8)

Len_Kind :: enum u8 {
	Length,
	Auto,
	None, // no limit
	Min_Content,
	Max_Content,
	Fit_Content,
	Stretch, // as large as there is room, with the margins: all of what part is of
	Stretch_To, // the margin box is as large as `px` and `part` say
	Fit_To, // the same as Fit_Content, but with that instead of the room
	Normal, // a gap that nobody asked for
	Spaces, // as wide as `px` spaces: of tab-size alone
}

Side :: enum u8 {
	Top,
	Right,
	Bottom,
	Left,
}

// Properties are one of these four kinds, and those of the fourth have fields of their own.
Lengths :: enum u8 {
	Width, Height, Min_Width, Min_Height, Max_Width, Max_Height,
	Top, Right, Bottom, Left,
	Margin_Top, Margin_Right, Margin_Bottom, Margin_Left,
	Padding_Top, Padding_Right, Padding_Bottom, Padding_Left,
	Border_Top_Width, Border_Right_Width, Border_Bottom_Width, Border_Left_Width,
	Radius_Top_Left, Radius_Top_Right, Radius_Bottom_Right, Radius_Bottom_Left,
	Flex_Basis, Row_Gap, Column_Gap, Fit_Tolerance,
	Background_X, Background_Y,
	Vertical_Shift, // with the word baseline
	Text_Indent, Letter_Spacing, Word_Spacing, Tab_Size, Spacing_X, Spacing_Y, // the last two: border-spacing
}
LENGTHS_INHERITED :: bit_set[Lengths; u64]{.Text_Indent, .Letter_Spacing, .Word_Spacing, .Tab_Size, .Spacing_X, .Spacing_Y}

Words :: enum u8 {
	Display, Position, Float, Clear, Overflow_X, Overflow_Y, Box_Sizing,
	Border_Top_Style, Border_Right_Style, Border_Bottom_Style, Border_Left_Style,
	Flex_Direction, Flex_Wrap, Justify_Content, Align_Items, Align_Self, Align_Content,
	Table_Layout, Vertical_Align, Background_Repeat, Background_Attachment,
	Visibility, Font_Style, Text_Align, Text_Align_Last, Text_Transform,
	White_Space, // what becomes of spaces, as the word for white-space that also says whether lines are broken: see white_settle
	Text_Wrap_Mode, Text_Wrap_Style, // of the styles only balance changes something
	Overflow_Wrap, Word_Break, Line_Break, Wrap_Inside,
	Text_Justify, // none if a line is never made wider. All others are as inter-word here
	Text_Autospace, // see lib:web/layout/autospace.odin
	Hanging_Punctuation, // last if a bracket or quote at the end of a block hangs. The other values are not known here
	List_Style_Type, List_Style_Position, Border_Collapse, Caption_Side, Justify_Items, Justify_Self, Grid_Flow,
	Lanes_Direction, // which way grid lanes run, and what in them is backwards
	Lanes_Pack, // dense if later items fill the holes that they leave
	Clip, // hidden if it leaves nothing. What leaves something is not cut off
	Text_Overflow,
	Box_Orient, // of a -webkit-box, vertical or horizontal
	Pointer_Events, // none if it lets the pointer through
	Scrollbar_Width,
	Writing_Mode, // see Flow_Axes
	Text_Orientation, // which letters are turned with a line that runs down: see lib:web/layout/axes.odin
	Direction, Unicode_Bidi, // see lib:web/layout/order.odin
	Break_Before, Break_After, Break_Inside, Box_Decoration_Break, Column_Fill, Column_Span, Column_Wrap, Margin_Trim, // see lib:web/layout/columns.odin
	Column_Rule_Break, Row_Rule_Break, Column_Rule_Seen, Row_Rule_Seen, Rule_Overlap, // see lib:web/layout/gaps.odin
	Font_Caps, // font-variant-caps
	Font_Position, // font-variant-position: sub or super if letters are small and lower or higher, without a say in how high a line is
	Ruby_Position, // which side of a text its annotations are at
	Ruby_Align, Ruby_Overhang, // see lib:web/layout/ruby.odin
	Font_Kerning, // letters are never moved towards each other here
	Synthesis_Weight, Synthesis_Style, Synthesis_Caps, Synthesis_Position, // none if a look that the font lacks is not made up
	Transform_Style, Backface_Visibility, Transform_Box, // see move.odin
	Interpolate_Size, // see between.odin
	Text_Box_Trim, Text_Box_Edge, // see text_box.odin
}
WORDS_INHERITED :: bit_set[Words; u128] {
	.Text_Box_Edge, .Interpolate_Size, .Font_Caps, .Font_Position, .Ruby_Position, .Ruby_Align, .Ruby_Overhang, .Font_Kerning, .Synthesis_Weight, .Synthesis_Style, .Synthesis_Caps, .Synthesis_Position,
	.Visibility, .Font_Style, .Text_Align, .Text_Align_Last, .Text_Justify, .Text_Transform, .White_Space, .Text_Wrap_Mode, .Text_Wrap_Style, .Overflow_Wrap, .Word_Break, .Line_Break, .Text_Autospace, .Hanging_Punctuation, .List_Style_Type,
	.List_Style_Position, .Border_Collapse, .Caption_Side, .Pointer_Events, .Writing_Mode, .Text_Orientation, .Direction,
}

Colors :: enum u8 {
	Border_Top_Color, Border_Right_Color, Border_Bottom_Color, Border_Left_Color, Background_Color, Color,
}

Others :: enum u8 {
	Font_Size, Font_Weight, Font_Family, Line_Height, Flex_Grow, Flex_Shrink, Flex_Line_Count, Order, Opacity, Z_Index, Decoration,
	Decoration_Color, Decoration_Style, Decoration_Thickness, Underline_Offset,
	Line_Inset_Start, Line_Inset_End, Skip_Ink, Skip_Spaces, // of the lines at texts: see lib:web/layout/lined.odin and lib:web/page/lines.odin
	Emphasis_Style, Emphasis_Color, Emphasis_Position, // see emphasis.odin
	Background_Image, Mask, Content,
	Grid_Columns, Grid_Rows, Grid_Auto_Columns, Grid_Auto_Rows, Grid_Areas, Column_Start, Column_End, Row_Start, Row_End,
	Background_Size, Mask_Size, Mask_Position, Mask_Repeat, Fill, Stroke, Stroke_Width,
	Transform, Translate, Rotate, Scale, Transform_Origin, Perspective_Origin, Perspective,
	Offset_Path, Offset_Distance, Offset_Position, Offset_Anchor, Offset_Rotate, // see motion.odin
	Box_Shadow, Object_Fit, Object_Position, Background_Origin, Background_Clip,
	Container_Type, Container_Name, Aspect_Ratio, Counter_Reset, Counter_Increment, Counter_Set,
	Outline_Style, Outline_Width, Outline_Offset, Outline_Color, // the style is worked out first
	Quotes,
	Animation_Name, Animation_Duration, Animation_Delay, Animation_Count, Animation_Direction, Animation_Fill, Animation_Timing, Animation_Compose, Animation_Play, // see animate.odin
	Max_Lines, Block_Ellipsis, Continue,
	Text_Shadow,
	Anchor_Name, Position_Anchor, Position_Area, Position_Try_Fallbacks, Position_Try_Order, // see anchor.odin and area.odin
	Filter, Backdrop_Filter, Mix_Blend_Mode, Will_Change, // see filter.odin
	View_Transition_Name, // see move.odin
	Columns_Width, Columns_Count, Columns_Height, Orphans, Widows, // see lib:web/layout/columns.odin
	Rule_Style, Rule_Width, Rule_Color, Row_Rule_Style, Row_Rule_Width, Row_Rule_Color, // the style of each is worked out first
	Column_Inset_Cap_Start, Column_Inset_Cap_End, Column_Inset_Junction_Start, Column_Inset_Junction_End, // see gaps.odin
	Row_Inset_Cap_Start, Row_Inset_Cap_End, Row_Inset_Junction_Start, Row_Inset_Junction_End,
	Contain, Content_Visibility, Intrinsic_Width, Intrinsic_Height,
	Shape_Outside, Shape_Margin, Shape_Threshold, Clip_Path, // see shape.odin
	Corner_Top_Left, Corner_Top_Right, Corner_Bottom_Right, Corner_Bottom_Left, Border_Shape, // see corner.odin
	Border_Image_Source, Border_Image_Slice, Border_Image_Width, Border_Image_Outset, Border_Image_Repeat, // see border_image.odin
	Mask_Border_Source, Mask_Border_Slice, Mask_Border_Width, Mask_Border_Outset, Mask_Border_Repeat, Mask_Border_Mode, // the same
	Clip_Margin, // overflow-clip-margin, see cut_edge
	Zoom, // worked out before all others
	Font_Ligatures, // font-variant-ligatures
	Font_Size_Adjust, // see face.odin
	Font_Variation, // font-variation-settings, see face.odin
	Font_Width, // or font-stretch. No font here has more than one width, so it only has to be told back
	Transition_Property, Transition_Duration, Transition_Delay, Transition_Timing, Transition_Behavior, // see transition.odin
}

// All of them in one row
Property :: distinct u16
@(private)
P_WORDS  :: len(Lengths)
@(private)
P_COLORS :: P_WORDS + len(Words)
@(private)
P_OTHERS :: P_COLORS + len(Colors)
@(private)
PROPERTIES :: P_OTHERS + len(Others)

@(private)
of_length :: #force_inline proc "contextless" (p: Lengths) -> Property {
	return Property(p)
}
@(private)
of_word :: #force_inline proc "contextless" (p: Words) -> Property {
	return Property(P_WORDS + int(p))
}
@(private)
of_color :: #force_inline proc "contextless" (p: Colors) -> Property {
	return Property(P_COLORS + int(p))
}
@(private)
of_other :: #force_inline proc "contextless" (p: Others) -> Property {
	return Property(P_OTHERS + int(p))
}

Family :: enum u8 {
	Sans,
	Serif,
	Mono,
	Icons, // a font of the page that draws one picture for the name of it. We only leave its place
}

Decoration :: enum u8 {
	Underline,
	Overline,
	Through,
}

// How the lines look that an element draws at all texts in it. https://www.w3.org/TR/css-text-decor-4/#line-decoration
Line_Look :: struct {
	lines:         bit_set[Decoration; u8], // {}: there are none from this element
	color:         u32,
	has_color:     bool, // else it is that of the text, until the style is done
	style:         Line_Style,
	is_auto:       bit_set[Line_Measure; u8],
	thick, offset: f32, // in pixels, the latter from the baseline down
	size:          f32, // of the font of that element, if it is in a line itself: see Style.root_size
}

// Where the lines at a text are left out. https://www.w3.org/TR/css-text-decor-4/#text-line-skipping
Line_Skip :: enum u8 {
	Ink, // where a letter crosses them
	Ideographs, // and one of East Asia does
	Start, // spaces at the start of a line
	End,
	Spaces, // all spaces
}
LINE_SKIPS :: bit_set[Line_Skip; u8]{.Ink, .Start, .End} // if the page does not say

Line_Style :: enum u8 {
	Solid,
	Double,
	Dotted,
	Dashed,
	Wavy,
}

Line_Measure :: enum u8 {
	Thick,
	Offset,
}

// Which letters may be drawn as one, or may not. No font here does that, so it only has to be told back. All of them: `none`.
// https://www.w3.org/TR/css-fonts-4/#font-variant-ligatures-prop
Ligature :: enum u8 {
	Common, No_Common, Discretionary, No_Discretionary, Historical, No_Historical, Contextual, No_Contextual,
}
Ligatures :: bit_set[Ligature; u8]
LIGATURES_NONE :: ~Ligatures{}

// How far letters lean that are italic, or oblique without an angle, in degrees. https://www.w3.org/TR/css-fonts-4/#font-style-prop
LEAN_USUAL :: 14

// How one element looks
// What an element is for annotations. https://www.w3.org/TR/css-ruby-1/#ruby-display
Ruby_Role :: enum u8 {
	None,
	Ruby,
	Bases, // ruby-base-container
	Base,
	Notes, // ruby-text-container
	Note, // ruby-text
}

Style :: struct {
	length:      [Lengths]Len,
	color:       [Colors]u32, // 0xAARRGGBB
	tint:        [Colors]u16, // what those were before that, as their places in Sheets.tints, or 0 if it says all
	word:        [Words]Word,
	size:        f32, // of the font, in pixels
	line:        f32, // the height of a line in pixels, if line_factor is 0
	line_factor: f32, // that many times the size, or LINE_NORMAL
	weight:      u16,
	wide:        f32, // font-width, in percent
	lean:        f32, // how far letters lean to the right, in degrees, if Font_Style is .Oblique
	family:      Family,
	own:         Own_Font, // what the page says of it. See letters_size for how large its letters are
	adjust:      Size_Adjust,
	axes:        Axes,
	decoration:  bit_set[Decoration; u8], // the lines at its texts, whichever element they are from
	look:        Line_Look, // of those that it brings itself
	lined:       u32, // the style of the next element around it that brings some to its texts, or 0. That one has more of them
	skips:       bit_set[Line_Skip; u8],
	ligatures:   Ligatures,
	risen:       f32, // by lib:web/layout, if there are lines: how far its baseline is above that of the line that it is in, or, if it is
	root_size:   f32, // the size of the font of the block that its lines are in: what a block brings looks as if that did it
	apart:       bool, // in something at the top or the bottom of the line, above the baseline of that
	under:       f32, // text-underline-offset for the lines of this element and those in it, or UNDER_AUTO
	grow, shrink, opacity: f32,
	order, z:    i16,
	z_auto:      bool,
	ruby:        Ruby_Role, // what `display` says of that, which itself is .Inline then, or .Block for a ruby that is a block
	in_ruby:     bool, // what it has in it is in the lines of a ruby, so nothing there is a block
	flowing:    bit_set[Lengths; u64], // sizes and edges that were said for the way that it runs: see flow_named
	was_inline: bool, // it would be in a line if it was not positioned, did not float and was in no flex container or grid
	quotes:      u8, // its place in Sheets.quotes, or 0
	max_lines:   u8, // for `clamps`: the lines that it shows, or 0 if only its height says so
	max_auto:    bool, // both do
	dots:        Dots, // at the end of the last of those
	continues:   Continue, // as the page says it
	clamps:      bool, // what is behind some line or box in it is not shown. Worked out from the others
	orphans, widows: u8, // so many lines stay together before and behind a break
	letter:      u8, // how much further on the style of its ::first-letter is, or 0
	marker:      u8, // and that of its ::marker, if a sheet has one for it
	picture:     Span, // all layers of the background, for grounds_of
	shadowed:    bool,
	text_shadow: Span, // for text_shadows_of
	emphasis:    Emphasis,
	masked:      bool, // the background is only to be seen through a picture, that of Rare.mask
	clips:       Clips, // what Rare.clip leaves of it
	content:     Span, // for ::before and ::after, with \" \" around texts, as it stands in the sheet
	before, after: u32, // the styles of those two, or 0
	scope:       u32, // of custom properties
	rare:        u32, // its place in Sheets.rares, or 0
	transitions: u16, // its place in Sheets.transitions, or 0
	near:        [2]u16, // the containers around it whose width and whose height is known, or 0
	own_zoom:    f32, // how much larger it is than what is around it: https://drafts.csswg.org/css-viewport/#zoom-property
	zoom:        f32, // and that of all around it with it. All lengths here have it in them, as they have Sheets.zoom
}

// What shows that there is more. https://drafts.csswg.org/css-overflow-4/#block-ellipsis
Dots :: enum u8 {
	None,
	Three,
	Text, // Rare.block_ellipsis
}

// What becomes of what a box has no room for. https://drafts.csswg.org/css-overflow-4/#continue
Continue :: enum u8 {
	Normal,
	Discard,
	Collapse,
	Legacy, // as Collapse, but only in a -webkit-box
}

LINE_NORMAL :: f32(-1) // the height of a line is what the font wants
UNDER_AUTO  :: f32(-1e6) // a line under a text is where the font wants it

// What few elements have. All of it is as in a sheet, and empty if that says nothing.
Rare :: struct {
	columns, rows, auto_columns, auto_rows, areas: Span, // of a grid, for tracks_read and areas_read
	lines: [4]Span, // in a grid, for line_read: first and last column, first and last row
	ground_size, ground_origin, mask, mask_size, mask_at, mask_repeat: Span, // see ground.odin
	ground_places, ground_repeats: Span, // background-position and background-repeat, if they have one for each of several pictures
	fill, stroke, stroke_width: Span, // of a part of an SVG drawing
	transform, translate, rotate, scale, origin, view_at: Span, // see move.odin. The last one is perspective-origin
	offset_path, offset_distance, offset_position, offset_anchor, offset_rotate: Span, // see motion.odin
	shadow, fit, fit_at, ground_clip: Span, // see shine.odin
	counter_reset, counter_increment, counter_set: Span, // see counters.odin
	anchor_name, position_anchor, fallbacks, try_order: Span, // see anchor.odin
	area:       Span, // position-area, for area_of
	block_ellipsis: Span, // the text for Dots.Text
	filter, backdrop_filter: Span, // for filters_of
	blend, will_change: Span, // mix-blend-mode and will-change, for effects_of
	view_name:  Span, // view-transition-name, for effects_of
	shape:      Span, // shape-outside, for shape_of
	clip:       Span, // clip-path, for clip_of
	corners:    [4]Span, // corner-shape, for corner_curve
	border_shape: Span, // for border_shapes
	border_image: [BORDER_IMAGE_PARTS]Span, // see border_image.odin
	mask_border: [MASK_BORDER_PARTS]Span, // the same
	moving:     Span, // the variables that `transition-property` names, for custom_moving
	anchored:   [int(Lengths.Margin_Left) + 1]Span, // by Lengths: the texts of those that go by an anchor
	rule_lists: [2][3]Span, // for rules_open: the styles, widths and colors of the lines between columns and rows, if there are several
	ratio:      f32, // aspect-ratio: how wide it is for its height, or 0
	ratio_auto: b32, // a picture keeps its own, if it has one
	flex_lines: u32, // flex-line-count, or 0 if that was not asked for
	outline:    Outline,
	rules:      [2]Outline, // the line between two columns, and that between two rows. They have no offset
	rule_insets: [2][4]Len, // where those begin and end: Cap_Start, Cap_End, Junction_Start, Junction_End. .Auto is overlap-join
	column_width: f32, // how wide a column wants to be at least, or 0
	column_count: u16, // or 0
	column_height: f32, // how high a row of columns is at most, or 0
	container_name: Span, // see container.odin
	container:  u16, // its place in Sheets.containers, or 0
	contains:   Contain,
	keeps:      Keeps, // as `contain` says it: see keeps_of
	seen:       Seen, // content-visibility
	intrinsic:  [2]Intrinsic, // width and height
	clip_margin: Clip_Margin,
	shape_margin: Len, // how far around the shape its lines stay away
	line_inset:  [2]Len, // text-decoration-inset, at the start and at the end
	perspective: f32, // how far away the eye is from what is in it, if `has_view`
	has_view:   b32,
	shape_threshold: f32, // how solid a pixel of its picture has to be more than, of 1
	radii_down: [4]Len, // how far round corners reach down, for those in `has_down`: see radius_down
	has_down:   bit_set[0 ..< 4; u32],
}

// What of a box has nothing to do with what is around it. https://www.w3.org/TR/css-contain-2/#contain-property
Keeps :: bit_set[Keep; u8]

Keep :: enum u8 {
	Width, Height, Layout, Style, Paint,
}

// https://www.w3.org/TR/css-contain-2/#content-visibility. Our choice: with `auto`, all is near enough to be shown.
Seen :: enum u8 {
	Visible, Auto, Hidden,
}

// How large what is in a box counts as if its size has nothing to do with that. https://www.w3.org/TR/css-sizing-4/#intrinsic-size-override
Intrinsic :: struct {
	size:      f32,
	known:     b16, // else it is as if nothing was in it
	remembers: b16, // the size that it had the last time counts before this one
}

// Where a box cuts off what is in it: so far outside of one of its boxes. https://www.w3.org/TR/css-overflow-3/#overflow-clip-margin
Clip_Margin :: struct {
	box: Word, // Border_Box, Padding_Box or Content_Box, or .None_Such if the page does not say
	out: f32,
}

// The same as it counts. What can be scrolled never shows more than its padding box, see Frame.cut in lib:web/layout.
cut_edge :: proc "contextless" (c: ^Sheets, s: ^Style) -> Clip_Margin {
	m := rare_of(c, s).clip_margin
	scrolls := s.word[.Overflow_X] != .Visible && s.word[.Overflow_X] != .Clip // on both axes then
	if m.box == .None_Such || scrolls && m.box == .Border_Box {
		return {.Padding_Box, 0 if m.box == .Border_Box else m.out}
	}
	return m
}

// All that a box keeps to itself, whichever property says so
keeps_of :: proc "contextless" (c: ^Sheets, s: ^Style) -> Keeps {
	r := rare_of(c, s)
	switch r.seen {
	case .Visible:
	case .Auto:   return r.keeps + {.Layout, .Style, .Paint}
	case .Hidden: return {.Width, .Height, .Layout, .Style, .Paint}
	}
	return r.keeps
}

// A line around a box that takes no room. https://www.w3.org/TR/css-ui-4/#outline-props
Outline :: struct {
	width, offset: f32,
	color: u32,
	style: Word, // .None, also if none was asked for
}

rare_of :: #force_inline proc "contextless" (c: ^Sheets, s: ^Style) -> ^Rare {
	return &c.rares[s.rare]
}

NONE :: Span{} // `content: none`, and no picture

// Memory of the caller for all style sheets of a page and the styles of its elements
Sheets :: struct {
	bytes:        []u8,
	used:         int,
	selectors:    []Selector,
	selector_count: int,
	parts:        []Part,
	signs:        []u64, // what each selector speaks of, see sign.odin
	sign_count:   int, // so many are made
	sign_names:   [64]u64, // a bit for each name that any of them has, by its hash
	sign_all:     bool, // one of them is too deep to look into
	part_count:   int,
	decls:        []Decl,
	decl_count:   int,
	styles:       []Style, // 0 is what the root inherits
	style_count:  int,
	made_count:   int, // those of elements. Behind them are the ones that lib:web/layout adds, which begin again each time
	rares:        []Rare, // 0 is empty
	rare_count:   int,
	tints:        []Tint, // from 1 on, each where its hash says. See tint_keep
	tint_count:   int,
	calcs:        []Calc_Text, // from 1 on, each where its hash says. See calc_size.odin
	calcs_bytes:  []u8,
	calcs_count, calcs_used: int,
	scopes:       []Scope,
	scope_count:  int,
	customs:      []Custom,
	custom_count: int,
	shared:       [SHARED]u32, // scopes by a hash of what is in them: see scope_share
	imports:      [IMPORTS_MOST]Import,
	import_count: int,
	sheet_ends:   [SHEETS_MOST]Sheet_End, // where the text of each ends in `bytes`
	sheet_count:  int,
	cut:          bool, // there was no room for all of it
	width, height: f32, // of the window
	screen:       [2]f32, // by the caller: what the window is on, for `device-width` and its like. {}: it is as large
	zoom:         f32, // how large a pixel of a sheet is
	origin:       Origin, // of what is being read
	layer:        u16, // and its layer, or 0
	layers:       [LAYERS_MOST]Layer, // 0 is for all that is in none
	layer_count:  int,
	nest:         Nest, // the rule around the one that is being read
	queries:      [QUERIES_MOST]Query, // from 1 on
	query_count:  int,
	query:        u16, // the @container around the rule that is being read, or 0
	containers:   [CONTAINERS_MOST]Container, // from 1 on
	container_count: int,
	quotes:       [QUOTES_MOST]Span, // the marks for each depth in turn; 0 is for ours, and 1 is without any
	quotes_count: int,
	has_near:     bool, // a length is a part of one of them
	has_border_shapes: bool, // perhaps: a sheet speaks of them
	namespaces:   [NAMESPACES_MOST]Namespace, // that the sheet which is being read has given a prefix
	namespace_count: int,
	namespaces_end: bool, // a rule came in it behind which no @namespace counts
	in_has:       bool, // a :has() is being read
	strict:       bool, // no list of selectors is forgiving: see selector_known
	scope:        Id, // of the Question that is being asked, or 0
	scripts:      bool, // of the page are run. For the caller to set
	local:        u16, // the sheet for shadow trees that is being read, or 0. See shadow.odin
	locals:       [LOCALS_MOST]u64, // the keys of those
	local_count:  int,
	uses:         [USES_MOST]Use,
	use_count:    int,
	has_context:  bool, // some rule has a :host-context()
	root, host:   Id, // of the shadow tree whose rules are held against an element, or 0
	passed_over:  bool, // a value had something in it that is not known here
	asked:        [ASKED_MOST]Asked, // the media queries that the sheets have, and what came out
	asked_count:  int, // or more
	buckets:      [BUCKETS]u32,
	above:        Above, // while styles are made
	marks:        Marks, // by marks_open: what has to be made again
	has_letters:  bool, // some element has a ::first-letter
	has_anchored: bool, // and some a length that goes by an anchor
	has_insets:   bool, // and some a text-decoration-inset
	shows_attrs:  bool, // the text of some ::before or ::after has an attr()
	registered:   [REGISTERED_MOST]Registered,
	registered_count: int,
	font_faces:   [FONT_FACES_MOST]Font_Face,
	font_face_count: int,
	keyframes:    [KEYFRAMES_MOST]Keyframes,
	keyframes_count: int,
	taints:       [TAINTS_MOST]u32, // variables that no picture is made of, by the hash of the name: see taint_add
	taint_count, starting_taints: int, // the first ones are for all elements, and the others for the one whose style is made
	has_taint:    bool, // one of them is in the value that was read last, or an attr()
	takes_attrs:  bool, // attr() is worked out in the value that is read now
	frames_taint: bool, // some keyframe gives a variable an attr()
	own_scope:    u32, // the variables that the element itself sets, while its style is made, or 0
	d:            ^html.Document,
	plain:        bool, // by the caller: what the elements say about their own looks does not count
	is_visited:   Visited,
	names:        []u64, // see sift.odin. Empty: all rules are kept
	missed:       []u64,
	misses, sifts, lacks: bool, // one bit of `missed` is set; rules are left out now; and one of those is needed
	repeats:      bool, // this sheet comes again, so only the order of its layers counts
	is_state:     Is_State, // nil: nothing is, but what the page says is checked
	has_state:    proc "contextless" (user_ptr: rawptr, id: Id, name: string) -> bool, // one that a script gave its element
	letters:      Letters, // nil: a letter is half as high and as wide as its font is large
	user_ptr:     rawptr,
	animated:     proc "contextless" (user_ptr: rawptr, id: Id, index: int) -> Animated, // the animations that a script made for an element, each in its turn, and none after the last
	animated_user_ptr: rawptr,
	root_font:    Root_Font,
	transitions:  []Transitions, // from 1 on. This and the next two are empty if nothing is to move, see transition.odin
	transitions_count: int,
	starts:       []Start, // what is about to move, in the order in which that was found
	starts_bytes: []u8, // and its texts
	starts_count, starts_used: int,
	transitioned: Transitioned, // nil: nothing moves, and all is at once as it will be
	transitioned_user_ptr: rawptr,
	quiet:        bool, // nothing that changes now begins to move
	bare:         bool, // and a style is made as if nothing did
	is_styled:    bool, // all elements have the styles of the last time
	before:       Before, // those, while all are made again
	steps:        int, // of selectors, for this element
	all_steps:    int,
	work:         int, // grows with all that is looked at for selectors, so that a caller can say what something cost
	has_left:     int, // how much more :has() can look at
	animate_left: int, // and how much more animations can
	find_left:    int, // how many more variables are looked at
	anchor:       Id, // the element that a :has() is looked at for
	is_made:      bool, // the styles were, since `begin`
	sheets_used, sheets_decls: int, // `used` and `decl_count` before that
	winners:      [PROPERTIES]^Decl,
	winner_steps: [PROPERTIES]u32, // when each was put there
	winner_step:  u32,
	betweens:     [BETWEENS_MOST]Between, // for the style that is made now, see between.odin
	between_count: int,
	moving_from, moving_to: int, // the declarations that moves_take has made for it
	flowing:      [PROPERTIES]^Decl, // the winners with Decl.flows, until flows_settle
	flowing_steps: [PROPERTIES]u32,
	has_flowing:  bool,
	turns:        bool, // the element whose winners these are begins at its right. Known once those are settled
	expanded:     ^Decl, // whose longhands are at the end of `decls`
	expanded_at, expanded_count: int,
	replaced:     int, // variables of it
	made_for:     Id, // the element whose style is made
	has_places:   bool, // a value has the place of its element among those beside it, or how many they are
}

Is_State :: #type proc "contextless" (user_ptr: rawptr, id: Id, state: State) -> bool
Letters :: #type proc "contextless" (user_ptr: rawptr, family: Family, own: Own_Font, size: f32) -> Letter_Sizes

// What the units ex, cap, ch, ic and lh are for a font, in pixels. https://www.w3.org/TR/css-values-4/#font-relative-lengths
Letter_Sizes :: struct {
	high:    f32, // of an x
	capital: f32, // how high a capital letter is
	wide:    f32, // of a 0
	full:    f32, // how wide a sign of East Asia is
	line:    f32, // how high a line is that is as the font wants it
	is_come: bool, // it is a font of the page that is there
}

// The font of the root element, for the units rem, rex, rcap, rch and rlh
@(private)
Root_Font :: struct {
	size:   f32,
	zoom:   f32, // Style.zoom of that element
	line:   f32, // as Sizes.line
	family: Family,
	own:    Own_Font,
}

QUOTES_MOST :: 32 // our choice

Visited :: #type proc "contextless" (user_ptr: rawptr, id: Id) -> bool

IMPORTS_MOST :: 32 // our choice
ASKED_MOST   :: 1024 // our choice: with more, a window of another size reads all sheets again
LAYERS_MOST  :: 128 // our choice. Those beyond count as the layer around them
SHEETS_MOST  :: 128 // our choice: whose pictures are found. There can be more
@(private)
BUCKETS      :: 1024
@(private)
SHARED       :: 512

@(private)
Asked :: struct {
	media: Span,
	fits:  bool,
}

@(private)
Sheet_End :: struct {
	end, number: u32,
}

// A sheet that has to come before the one that asked for it
Import :: struct {
	url:   Span,
	sheet: u32, // the number that the caller gave the sheet
	layer: Span, // the name of the layer it goes into, for sheet_add
	layered: bool, // it goes into one, which has no name if that is empty
}

// https://www.w3.org/TR/css-cascade-5/#layering
@(private)
Layer :: struct {
	name:   Span,
	parent: u16,
	rank:   u16, // what is in a higher one wins
}

@(private)
NAMESPACES_MOST :: 32 // our choice: in one sheet

// https://www.w3.org/TR/css-namespaces-3/#declaration
@(private)
Namespace :: struct {
	prefix, uri: Span,
}

// What & stands for. https://www.w3.org/TR/css-nesting-1/#nest-selector
@(private)
Nest :: struct {
	inside:      bool,
	list:        u32, // selectors as in :is()
	specificity: u32,
}

@(private)
Origin :: enum u8 {
	Browser,
	Author,
}

Scope :: struct {
	parent, first, count: u32,
}

// One variable that an element sets, or all of a rule that it takes them from
Custom :: struct {
	name, value:  Span, // of one from the element itself, whose declarations are not kept
	first, count: u32, // or where they are among the declarations. There can be others between them
	important:    bool, // of those only the ones that are, or only the others
}

REGISTERED_MOST :: 256 // our choice: Tailwind 4 has some 80 of them

// What an @property says of a variable
@(private)
Registered :: struct {
	name, initial: Span,
	inherits:      bool,
	has_initial:   bool, // which can be empty
}

text_of :: proc "contextless" (c: ^Sheets, s: Span) -> string {
	return string(c.bytes[s.at:][:s.count])
}

@(private)
span :: proc "contextless" (from, to: int) -> Span {
	return {u32(from), u32(to - from)}
}

// Adds text behind all other.
@(private)
keep :: proc "contextless" (c: ^Sheets, text: string) -> Span {
	if c.used + len(text) > len(c.bytes) {
		c.cut = true
		return {}
	}
	at := c.used
	copy(c.bytes[at:], text)
	c.used += len(text)
	return span(at, c.used)
}

// Without any sheet or style: all that `question_begin` needs
empty :: proc "contextless" (c: ^Sheets, d: ^html.Document) {
	c.d = d
	c.used, c.selector_count, c.part_count = 1, 1, 0
	c.sign_count, c.sign_names, c.sign_all = 1, {}, false
	c.cut, c.is_made, c.is_styled, c.before = false, false, false, {}
	c.local, c.root, c.host = 0, 0, 0
}

// Begins anew, for a window of that size.
begin :: proc "contextless" (c: ^Sheets, d: ^html.Document, width, height: f32, zoom := f32(1)) {
	if c.is_styled {
		before_keep(c)
	}
	before := c.before
	empty(c, d)
	c.before = before
	c.zoom = zoom
	c.decl_count, c.style_count = 0, 0
	c.scope_count, c.custom_count, c.import_count, c.sheet_count = 1, 0, 0, 0
	c.shows_attrs = false
	c.layer, c.layer_count, c.layers[0], c.nest = 0, 1, {}, {}
	c.query, c.query_count, c.container_count, c.has_near = 0, 1, 1, false
	c.has_border_shapes = false
	c.quotes_count, c.asked_count, c.registered_count, c.font_face_count = 2, 0, 0, 0
	c.keyframes_count = 0
	c.taint_count, c.starting_taints, c.frames_taint = 0, 0, false
	c.in_has, c.anchor, c.has_left = false, 0, HAS_ALL_STEPS_MOST
	trees_forget(c)
	c.animate_left = ANIMATE_STEPS_MOST
	c.buckets = {}
	c.width, c.height = width, height
	sift_begin(c)
	c.origin = .Browser
	sheet_read(c, DEFAULTS, 0)
	if d.quirks {
		sheet_read(c, DEFAULTS_QUIRKS, 0)
	}
	if c.scripts {
		sheet_read(c, "noscript { display: none !important }", 0)
	}
	c.origin = .Author
}

/*
Another size of the window or of all that is in it. False if the sheets have to be read again, from `begin` on, as another
part of them counts now. If not, it is enough to make the styles.
*/
resize :: proc "contextless" (c: ^Sheets, width, height: f32, zoom := f32(1)) -> bool {
	if c.width == width && c.height == height && c.zoom == zoom {
		return true
	}
	if c.asked_count > len(c.asked) {
		return false
	}
	c.width, c.height, c.zoom = width, height, zoom
	for one in c.asked[:c.asked_count] {
		if media_fits(c, int(one.media.at), int(one.media.at + one.media.count)) != one.fits {
			return false
		}
	}
	c.container_count = 1 // how large they are now is not known
	return true
}

// Adds a sheet of the page, behind the others. `number` is only for its imports and pictures, and `layer` for a sheet
// that was imported into one. For one with a file of its own `said` is what the server says about it, or .Unknown.
// `comes_again`: the same one follows once more, in the same layer, so that all of its rules win over those of this one.
// `is_part`: it is only some of the rules of a sheet, and the caller calls `namespaces_forget` before the first and behind the last.
sheet_add :: proc "contextless" (c: ^Sheets, text: string, number := 0, layer := "", layered := false, said := charset.Encoding.Utf8, comes_again := false, is_part := false) {
	if c.sheet_count == 0 {
		c.sheet_ends[0] = {u32(c.used), 0} // our own
		c.sheet_count = 1
	}
	if layered {
		at := c.used
		name := keep(c, layer)
		c.layer = layer_of(c, at, at + int(name.count))
	}
	c.repeats = comes_again
	if !is_part {
		namespaces_forget(c)
	}
	sheet_read(c, text, u32(number), said)
	if !is_part {
		namespaces_forget(c)
	}
	c.repeats = false
	c.layer = 0
	if last := &c.sheet_ends[c.sheet_count - 1]; int(last.number) == number { // as when each rule comes on its own
		last.end = u32(c.used)
	} else if c.sheet_count < SHEETS_MOST {
		c.sheet_ends[c.sheet_count] = {u32(c.used), u32(number)}
		c.sheet_count += 1
	}
}

// Prefixes are only for the sheet that gives them: https://www.w3.org/TR/css-namespaces-3/#scope
namespaces_forget :: proc "contextless" (c: ^Sheets) {
	c.namespace_count, c.namespaces_end = 0, false
}

// The number of the sheet that a text stands in, as its URLs are relative to that. 0 for what is not from a sheet,
// and for what came together from variables.
sheet_of :: proc "contextless" (c: ^Sheets, s: Span) -> int {
	for sheet in c.sheet_ends[:c.sheet_count] {
		if s.at < sheet.end {
			return int(sheet.number)
		}
	}
	return 0
}

// Whether a sheet with that attribute `media` counts now. Ask it when that is to be added.
sheet_fits :: proc "contextless" (c: ^Sheets, media: string) -> bool {
	kept := keep(c, media)
	return media_asked(c, int(kept.at), int(kept.at + kept.count))
}

// Whether a list of media queries, as an attribute has it, fits this window.
media_matches :: proc "contextless" (c: ^Sheets, text: string) -> bool {
	at := c.used
	keep(c, text)
	fits := media_fits(c, at, c.used)
	c.used = at
	return fits
}
