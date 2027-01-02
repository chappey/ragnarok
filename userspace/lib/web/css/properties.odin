package css

import "lib:web/html"

// Properties that set several others
@(private)
Short :: enum u8 {
	None,
	Margin, Margin_Block, Margin_Inline, Padding, Padding_Block, Padding_Inline, Inset,
	Border, Border_Top, Border_Right, Border_Bottom, Border_Left, Border_Width, Border_Style, Border_Color, Border_Radius,
	Border_Spacing, Background, Background_Position, Font, List_Style, Flex, Flex_Flow, Gap, Overflow, Text_Decoration, Decoration_Inset,
	Vertical_Align, Place_Content, Place_Items, Place_Self, Grid, Grid_Template, Grid_Column, Grid_Row, Grid_Area, Mask, Container, Outline, All,
	Inset_Block, Inset_Inline, Border_Block, Border_Inline, Border_Block_Width, Border_Inline_Width, Border_Block_Style, Border_Inline_Style,
	Border_Block_Color, Border_Inline_Color, Animation, Columns, Column_Rule, Page_Break_Before, Page_Break_After, Page_Break_Inside,
	Line_Clamp, Webkit_Line_Clamp, Intrinsic_Size, Font_Variant, Font_Synthesis,
	Row_Rule, Both_Rules, Both_Styles, Both_Widths, Both_Colors, Both_Breaks, Both_Seen, // from here on see gaps.odin
	Column_Insets, Column_Insets_Start, Column_Insets_End, Column_Insets_Cap, Column_Insets_Junction,
	Row_Insets, Row_Insets_Start, Row_Insets_End, Row_Insets_Cap, Row_Insets_Junction,
	Both_Insets, Both_Insets_Start, Both_Insets_End, Both_Insets_Cap, Both_Insets_Junction,
	Both_Cap_Start, Both_Cap_End, Both_Junction_Start, Both_Junction_End,
	Transition, Baseline_Shift, Text_Emphasis, Corner_Shape, Border_Image, Mask_Border, White_Space, Text_Wrap, Text_Box,
}

@(private)
Known :: struct {
	name:     string,
	property: Property,
	short:    Short,
}

// In the order of their names. For those with -webkit- see https://compat.spec.whatwg.org/#css-simple-aliases. What is said of
// the start of a line is under its left side here: see sides.odin.
@(private, rodata)
KNOWN := [?]Known {
	{"-webkit-animation", 0, .Animation},
	{"-webkit-animation-delay", Property(P_OTHERS + int(Others.Animation_Delay)), .None},
	{"-webkit-animation-direction", Property(P_OTHERS + int(Others.Animation_Direction)), .None},
	{"-webkit-animation-duration", Property(P_OTHERS + int(Others.Animation_Duration)), .None},
	{"-webkit-animation-fill-mode", Property(P_OTHERS + int(Others.Animation_Fill)), .None},
	{"-webkit-animation-iteration-count", Property(P_OTHERS + int(Others.Animation_Count)), .None},
	{"-webkit-animation-name", Property(P_OTHERS + int(Others.Animation_Name)), .None},
	{"-webkit-animation-play-state", Property(P_OTHERS + int(Others.Animation_Play)), .None},
	{"-webkit-animation-timing-function", Property(P_OTHERS + int(Others.Animation_Timing)), .None},
	{"-webkit-backface-visibility", Property(P_WORDS + int(Words.Backface_Visibility)), .None},
	{"-webkit-background-clip", Property(P_OTHERS + int(Others.Background_Clip)), .None},
	{"-webkit-box-orient", Property(P_WORDS + int(Words.Box_Orient)), .None},
	{"-webkit-line-clamp", 0, .Webkit_Line_Clamp},
	{"-webkit-mask", 0, .Mask},
	{"-webkit-mask-image", Property(P_OTHERS + int(Others.Mask)), .None},
	{"-webkit-mask-position", Property(P_OTHERS + int(Others.Mask_Position)), .None},
	{"-webkit-mask-repeat", Property(P_OTHERS + int(Others.Mask_Repeat)), .None},
	{"-webkit-mask-size", Property(P_OTHERS + int(Others.Mask_Size)), .None},
	{"-webkit-perspective", Property(P_OTHERS + int(Others.Perspective)), .None},
	{"-webkit-perspective-origin", Property(P_OTHERS + int(Others.Perspective_Origin)), .None},
	{"-webkit-text-fill-color", Property(P_COLORS + int(Colors.Color)), .None},
	{"-webkit-transform-style", Property(P_WORDS + int(Words.Transform_Style)), .None},
	{"-webkit-transition", 0, .Transition},
	{"-webkit-transition-delay", Property(P_OTHERS + int(Others.Transition_Delay)), .None},
	{"-webkit-transition-duration", Property(P_OTHERS + int(Others.Transition_Duration)), .None},
	{"-webkit-transition-property", Property(P_OTHERS + int(Others.Transition_Property)), .None},
	{"-webkit-transition-timing-function", Property(P_OTHERS + int(Others.Transition_Timing)), .None},
	{"align-content", Property(P_WORDS + int(Words.Align_Content)), .None},
	{"align-items", Property(P_WORDS + int(Words.Align_Items)), .None},
	{"align-self", Property(P_WORDS + int(Words.Align_Self)), .None},
	{"all", 0, .All},
	{"anchor-name", Property(P_OTHERS + int(Others.Anchor_Name)), .None},
	{"animation", 0, .Animation},
	{"animation-composition", Property(P_OTHERS + int(Others.Animation_Compose)), .None},
	{"animation-delay", Property(P_OTHERS + int(Others.Animation_Delay)), .None},
	{"animation-direction", Property(P_OTHERS + int(Others.Animation_Direction)), .None},
	{"animation-duration", Property(P_OTHERS + int(Others.Animation_Duration)), .None},
	{"animation-fill-mode", Property(P_OTHERS + int(Others.Animation_Fill)), .None},
	{"animation-iteration-count", Property(P_OTHERS + int(Others.Animation_Count)), .None},
	{"animation-name", Property(P_OTHERS + int(Others.Animation_Name)), .None},
	{"animation-play-state", Property(P_OTHERS + int(Others.Animation_Play)), .None},
	{"animation-timing-function", Property(P_OTHERS + int(Others.Animation_Timing)), .None},
	{"aspect-ratio", Property(P_OTHERS + int(Others.Aspect_Ratio)), .None},
	{"backdrop-filter", Property(P_OTHERS + int(Others.Backdrop_Filter)), .None},
	{"backface-visibility", Property(P_WORDS + int(Words.Backface_Visibility)), .None},
	{"background", 0, .Background},
	{"background-attachment", Property(P_WORDS + int(Words.Background_Attachment)), .None},
	{"background-clip", Property(P_OTHERS + int(Others.Background_Clip)), .None},
	{"background-color", Property(P_COLORS + int(Colors.Background_Color)), .None},
	{"background-image", Property(P_OTHERS + int(Others.Background_Image)), .None},
	{"background-origin", Property(P_OTHERS + int(Others.Background_Origin)), .None},
	{"background-position", 0, .Background_Position},
	{"background-position-x", Property(Lengths.Background_X), .None},
	{"background-position-y", Property(Lengths.Background_Y), .None},
	{"background-repeat", Property(P_WORDS + int(Words.Background_Repeat)), .None},
	{"background-size", Property(P_OTHERS + int(Others.Background_Size)), .None},
	{"baseline-shift", 0, .Baseline_Shift},
	{"block-ellipsis", Property(P_OTHERS + int(Others.Block_Ellipsis)), .None},
	{"block-size", Property(Lengths.Height), .None},
	{"border", 0, .Border},
	{"border-block", 0, .Border_Block},
	{"border-block-color", 0, .Border_Block_Color},
	{"border-block-end", 0, .Border_Bottom},
	{"border-block-end-color", Property(P_COLORS + int(Colors.Border_Bottom_Color)), .None},
	{"border-block-end-style", Property(P_WORDS + int(Words.Border_Bottom_Style)), .None},
	{"border-block-end-width", Property(Lengths.Border_Bottom_Width), .None},
	{"border-block-start", 0, .Border_Top},
	{"border-block-start-color", Property(P_COLORS + int(Colors.Border_Top_Color)), .None},
	{"border-block-start-style", Property(P_WORDS + int(Words.Border_Top_Style)), .None},
	{"border-block-start-width", Property(Lengths.Border_Top_Width), .None},
	{"border-block-style", 0, .Border_Block_Style},
	{"border-block-width", 0, .Border_Block_Width},
	{"border-bottom", 0, .Border_Bottom},
	{"border-bottom-color", Property(P_COLORS + int(Colors.Border_Bottom_Color)), .None},
	{"border-bottom-left-radius", Property(Lengths.Radius_Bottom_Left), .None},
	{"border-bottom-right-radius", Property(Lengths.Radius_Bottom_Right), .None},
	{"border-bottom-style", Property(P_WORDS + int(Words.Border_Bottom_Style)), .None},
	{"border-bottom-width", Property(Lengths.Border_Bottom_Width), .None},
	{"border-collapse", Property(P_WORDS + int(Words.Border_Collapse)), .None},
	{"border-color", 0, .Border_Color},
	{"border-end-end-radius", Property(Lengths.Radius_Bottom_Right), .None},
	{"border-end-start-radius", Property(Lengths.Radius_Bottom_Left), .None},
	{"border-image", 0, .Border_Image},
	{"border-image-outset", Property(P_OTHERS + int(Others.Border_Image_Outset)), .None},
	{"border-image-repeat", Property(P_OTHERS + int(Others.Border_Image_Repeat)), .None},
	{"border-image-slice", Property(P_OTHERS + int(Others.Border_Image_Slice)), .None},
	{"border-image-source", Property(P_OTHERS + int(Others.Border_Image_Source)), .None},
	{"border-image-width", Property(P_OTHERS + int(Others.Border_Image_Width)), .None},
	{"border-inline", 0, .Border_Inline},
	{"border-inline-color", 0, .Border_Inline_Color},
	{"border-inline-end", 0, .Border_Right},
	{"border-inline-end-color", Property(P_COLORS + int(Colors.Border_Right_Color)), .None},
	{"border-inline-end-style", Property(P_WORDS + int(Words.Border_Right_Style)), .None},
	{"border-inline-end-width", Property(Lengths.Border_Right_Width), .None},
	{"border-inline-start", 0, .Border_Left},
	{"border-inline-start-color", Property(P_COLORS + int(Colors.Border_Left_Color)), .None},
	{"border-inline-start-style", Property(P_WORDS + int(Words.Border_Left_Style)), .None},
	{"border-inline-start-width", Property(Lengths.Border_Left_Width), .None},
	{"border-inline-style", 0, .Border_Inline_Style},
	{"border-inline-width", 0, .Border_Inline_Width},
	{"border-left", 0, .Border_Left},
	{"border-left-color", Property(P_COLORS + int(Colors.Border_Left_Color)), .None},
	{"border-left-style", Property(P_WORDS + int(Words.Border_Left_Style)), .None},
	{"border-left-width", Property(Lengths.Border_Left_Width), .None},
	{"border-radius", 0, .Border_Radius},
	{"border-right", 0, .Border_Right},
	{"border-right-color", Property(P_COLORS + int(Colors.Border_Right_Color)), .None},
	{"border-right-style", Property(P_WORDS + int(Words.Border_Right_Style)), .None},
	{"border-right-width", Property(Lengths.Border_Right_Width), .None},
	{"border-shape", Property(P_OTHERS + int(Others.Border_Shape)), .None},
	{"border-spacing", 0, .Border_Spacing},
	{"border-start-end-radius", Property(Lengths.Radius_Top_Right), .None},
	{"border-start-start-radius", Property(Lengths.Radius_Top_Left), .None},
	{"border-style", 0, .Border_Style},
	{"border-top", 0, .Border_Top},
	{"border-top-color", Property(P_COLORS + int(Colors.Border_Top_Color)), .None},
	{"border-top-left-radius", Property(Lengths.Radius_Top_Left), .None},
	{"border-top-right-radius", Property(Lengths.Radius_Top_Right), .None},
	{"border-top-style", Property(P_WORDS + int(Words.Border_Top_Style)), .None},
	{"border-top-width", Property(Lengths.Border_Top_Width), .None},
	{"border-width", 0, .Border_Width},
	{"bottom", Property(Lengths.Bottom), .None},
	{"box-decoration-break", Property(P_WORDS + int(Words.Box_Decoration_Break)), .None},
	{"box-shadow", Property(P_OTHERS + int(Others.Box_Shadow)), .None},
	{"box-sizing", Property(P_WORDS + int(Words.Box_Sizing)), .None},
	{"break-after", Property(P_WORDS + int(Words.Break_After)), .None},
	{"break-before", Property(P_WORDS + int(Words.Break_Before)), .None},
	{"break-inside", Property(P_WORDS + int(Words.Break_Inside)), .None},
	{"caption-side", Property(P_WORDS + int(Words.Caption_Side)), .None},
	{"clear", Property(P_WORDS + int(Words.Clear)), .None},
	{"clip", Property(P_WORDS + int(Words.Clip)), .None},
	{"clip-path", Property(P_OTHERS + int(Others.Clip_Path)), .None},
	{"color", Property(P_COLORS + int(Colors.Color)), .None},
	{"column-count", Property(P_OTHERS + int(Others.Columns_Count)), .None},
	{"column-fill", Property(P_WORDS + int(Words.Column_Fill)), .None},
	{"column-gap", Property(Lengths.Column_Gap), .None},
	{"column-height", Property(P_OTHERS + int(Others.Columns_Height)), .None},
	{"column-rule", 0, .Column_Rule},
	{"column-rule-break", Property(P_WORDS + int(Words.Column_Rule_Break)), .None},
	{"column-rule-color", Property(P_OTHERS + int(Others.Rule_Color)), .None},
	{"column-rule-inset", 0, .Column_Insets},
	{"column-rule-inset-cap", 0, .Column_Insets_Cap},
	{"column-rule-inset-cap-end", Property(P_OTHERS + int(Others.Column_Inset_Cap_End)), .None},
	{"column-rule-inset-cap-start", Property(P_OTHERS + int(Others.Column_Inset_Cap_Start)), .None},
	{"column-rule-inset-end", 0, .Column_Insets_End},
	{"column-rule-inset-junction", 0, .Column_Insets_Junction},
	{"column-rule-inset-junction-end", Property(P_OTHERS + int(Others.Column_Inset_Junction_End)), .None},
	{"column-rule-inset-junction-start", Property(P_OTHERS + int(Others.Column_Inset_Junction_Start)), .None},
	{"column-rule-inset-start", 0, .Column_Insets_Start},
	{"column-rule-style", Property(P_OTHERS + int(Others.Rule_Style)), .None},
	{"column-rule-visibility-items", Property(P_WORDS + int(Words.Column_Rule_Seen)), .None},
	{"column-rule-width", Property(P_OTHERS + int(Others.Rule_Width)), .None},
	{"column-span", Property(P_WORDS + int(Words.Column_Span)), .None},
	{"column-width", Property(P_OTHERS + int(Others.Columns_Width)), .None},
	{"column-wrap", Property(P_WORDS + int(Words.Column_Wrap)), .None},
	{"columns", 0, .Columns},
	{"contain", Property(P_OTHERS + int(Others.Contain)), .None},
	{"contain-intrinsic-block-size", Property(P_OTHERS + int(Others.Intrinsic_Height)), .None},
	{"contain-intrinsic-height", Property(P_OTHERS + int(Others.Intrinsic_Height)), .None},
	{"contain-intrinsic-inline-size", Property(P_OTHERS + int(Others.Intrinsic_Width)), .None},
	{"contain-intrinsic-size", 0, .Intrinsic_Size},
	{"contain-intrinsic-width", Property(P_OTHERS + int(Others.Intrinsic_Width)), .None},
	{"container", 0, .Container},
	{"container-name", Property(P_OTHERS + int(Others.Container_Name)), .None},
	{"container-type", Property(P_OTHERS + int(Others.Container_Type)), .None},
	{"content", Property(P_OTHERS + int(Others.Content)), .None},
	{"content-visibility", Property(P_OTHERS + int(Others.Content_Visibility)), .None},
	{"continue", Property(P_OTHERS + int(Others.Continue)), .None},
	{"corner-bottom-left-shape", Property(P_OTHERS + int(Others.Corner_Bottom_Left)), .None},
	{"corner-bottom-right-shape", Property(P_OTHERS + int(Others.Corner_Bottom_Right)), .None},
	{"corner-end-end-shape", Property(P_OTHERS + int(Others.Corner_Bottom_Right)), .None},
	{"corner-end-start-shape", Property(P_OTHERS + int(Others.Corner_Bottom_Left)), .None},
	{"corner-shape", 0, .Corner_Shape},
	{"corner-start-end-shape", Property(P_OTHERS + int(Others.Corner_Top_Right)), .None},
	{"corner-start-start-shape", Property(P_OTHERS + int(Others.Corner_Top_Left)), .None},
	{"corner-top-left-shape", Property(P_OTHERS + int(Others.Corner_Top_Left)), .None},
	{"corner-top-right-shape", Property(P_OTHERS + int(Others.Corner_Top_Right)), .None},
	{"counter-increment", Property(P_OTHERS + int(Others.Counter_Increment)), .None},
	{"counter-reset", Property(P_OTHERS + int(Others.Counter_Reset)), .None},
	{"counter-set", Property(P_OTHERS + int(Others.Counter_Set)), .None},
	{"direction", Property(P_WORDS + int(Words.Direction)), .None},
	{"display", Property(P_WORDS + int(Words.Display)), .None},
	{"fill", Property(P_OTHERS + int(Others.Fill)), .None},
	{"filter", Property(P_OTHERS + int(Others.Filter)), .None},
	{"fit-tolerance", Property(Lengths.Fit_Tolerance), .None},
	{"flex", 0, .Flex},
	{"flex-basis", Property(Lengths.Flex_Basis), .None},
	{"flex-direction", Property(P_WORDS + int(Words.Flex_Direction)), .None},
	{"flex-flow", 0, .Flex_Flow},
	{"flex-grow", Property(P_OTHERS + int(Others.Flex_Grow)), .None},
	{"flex-line-count", Property(P_OTHERS + int(Others.Flex_Line_Count)), .None},
	{"flex-shrink", Property(P_OTHERS + int(Others.Flex_Shrink)), .None},
	{"flex-wrap", Property(P_WORDS + int(Words.Flex_Wrap)), .None},
	{"float", Property(P_WORDS + int(Words.Float)), .None},
	{"font", 0, .Font},
	{"font-family", Property(P_OTHERS + int(Others.Font_Family)), .None},
	{"font-kerning", Property(P_WORDS + int(Words.Font_Kerning)), .None},
	{"font-size", Property(P_OTHERS + int(Others.Font_Size)), .None},
	{"font-size-adjust", Property(P_OTHERS + int(Others.Font_Size_Adjust)), .None},
	{"font-stretch", Property(P_OTHERS + int(Others.Font_Width)), .None}, // https://www.w3.org/TR/css-fonts-4/#font-stretch-prop
	{"font-style", Property(P_WORDS + int(Words.Font_Style)), .None},
	{"font-synthesis", 0, .Font_Synthesis},
	{"font-synthesis-position", Property(P_WORDS + int(Words.Synthesis_Position)), .None},
	{"font-synthesis-small-caps", Property(P_WORDS + int(Words.Synthesis_Caps)), .None},
	{"font-synthesis-style", Property(P_WORDS + int(Words.Synthesis_Style)), .None},
	{"font-synthesis-weight", Property(P_WORDS + int(Words.Synthesis_Weight)), .None},
	{"font-variant", 0, .Font_Variant},
	{"font-variant-caps", Property(P_WORDS + int(Words.Font_Caps)), .None},
	{"font-variant-ligatures", Property(P_OTHERS + int(Others.Font_Ligatures)), .None},
	{"font-variant-position", Property(P_WORDS + int(Words.Font_Position)), .None},
	{"font-variation-settings", Property(P_OTHERS + int(Others.Font_Variation)), .None},
	{"font-weight", Property(P_OTHERS + int(Others.Font_Weight)), .None},
	{"font-width", Property(P_OTHERS + int(Others.Font_Width)), .None},
	{"gap", 0, .Gap},
	{"grid", 0, .Grid},
	{"grid-area", 0, .Grid_Area},
	{"grid-auto-columns", Property(P_OTHERS + int(Others.Grid_Auto_Columns)), .None},
	{"grid-auto-flow", Property(P_WORDS + int(Words.Grid_Flow)), .None},
	{"grid-auto-rows", Property(P_OTHERS + int(Others.Grid_Auto_Rows)), .None},
	{"grid-column", 0, .Grid_Column},
	{"grid-column-end", Property(P_OTHERS + int(Others.Column_End)), .None},
	{"grid-column-gap", Property(Lengths.Column_Gap), .None},
	{"grid-column-start", Property(P_OTHERS + int(Others.Column_Start)), .None},
	{"grid-gap", 0, .Gap},
	{"grid-lanes-direction", Property(P_WORDS + int(Words.Lanes_Direction)), .None},
	{"grid-lanes-pack", Property(P_WORDS + int(Words.Lanes_Pack)), .None},
	{"grid-row", 0, .Grid_Row},
	{"grid-row-end", Property(P_OTHERS + int(Others.Row_End)), .None},
	{"grid-row-gap", Property(Lengths.Row_Gap), .None},
	{"grid-row-start", Property(P_OTHERS + int(Others.Row_Start)), .None},
	{"grid-template", 0, .Grid_Template},
	{"grid-template-areas", Property(P_OTHERS + int(Others.Grid_Areas)), .None},
	{"grid-template-columns", Property(P_OTHERS + int(Others.Grid_Columns)), .None},
	{"grid-template-rows", Property(P_OTHERS + int(Others.Grid_Rows)), .None},
	{"hanging-punctuation", Property(P_WORDS + int(Words.Hanging_Punctuation)), .None},
	{"height", Property(Lengths.Height), .None},
	{"inline-size", Property(Lengths.Width), .None},
	{"inset", 0, .Inset},
	{"inset-block", 0, .Inset_Block},
	{"inset-block-end", Property(Lengths.Bottom), .None},
	{"inset-block-start", Property(Lengths.Top), .None},
	{"inset-inline", 0, .Inset_Inline},
	{"inset-inline-end", Property(Lengths.Right), .None},
	{"inset-inline-start", Property(Lengths.Left), .None},
	{"interpolate-size", Property(P_WORDS + int(Words.Interpolate_Size)), .None},
	{"justify-content", Property(P_WORDS + int(Words.Justify_Content)), .None},
	{"justify-items", Property(P_WORDS + int(Words.Justify_Items)), .None},
	{"justify-self", Property(P_WORDS + int(Words.Justify_Self)), .None},
	{"left", Property(Lengths.Left), .None},
	{"letter-spacing", Property(Lengths.Letter_Spacing), .None},
	{"line-break", Property(P_WORDS + int(Words.Line_Break)), .None},
	{"line-clamp", 0, .Line_Clamp},
	{"line-height", Property(P_OTHERS + int(Others.Line_Height)), .None},
	{"list-style", 0, .List_Style},
	{"list-style-position", Property(P_WORDS + int(Words.List_Style_Position)), .None},
	{"list-style-type", Property(P_WORDS + int(Words.List_Style_Type)), .None},
	{"margin", 0, .Margin},
	{"margin-block", 0, .Margin_Block},
	{"margin-block-end", Property(Lengths.Margin_Bottom), .None},
	{"margin-block-start", Property(Lengths.Margin_Top), .None},
	{"margin-bottom", Property(Lengths.Margin_Bottom), .None},
	{"margin-inline", 0, .Margin_Inline},
	{"margin-inline-end", Property(Lengths.Margin_Right), .None},
	{"margin-inline-start", Property(Lengths.Margin_Left), .None},
	{"margin-left", Property(Lengths.Margin_Left), .None},
	{"margin-right", Property(Lengths.Margin_Right), .None},
	{"margin-top", Property(Lengths.Margin_Top), .None},
	{"margin-trim", Property(P_WORDS + int(Words.Margin_Trim)), .None},
	{"mask", 0, .Mask},
	{"mask-border", 0, .Mask_Border},
	{"mask-border-mode", Property(P_OTHERS + int(Others.Mask_Border_Mode)), .None},
	{"mask-border-outset", Property(P_OTHERS + int(Others.Mask_Border_Outset)), .None},
	{"mask-border-repeat", Property(P_OTHERS + int(Others.Mask_Border_Repeat)), .None},
	{"mask-border-slice", Property(P_OTHERS + int(Others.Mask_Border_Slice)), .None},
	{"mask-border-source", Property(P_OTHERS + int(Others.Mask_Border_Source)), .None},
	{"mask-border-width", Property(P_OTHERS + int(Others.Mask_Border_Width)), .None},
	{"mask-image", Property(P_OTHERS + int(Others.Mask)), .None},
	{"mask-position", Property(P_OTHERS + int(Others.Mask_Position)), .None},
	{"mask-repeat", Property(P_OTHERS + int(Others.Mask_Repeat)), .None},
	{"mask-size", Property(P_OTHERS + int(Others.Mask_Size)), .None},
	{"max-block-size", Property(Lengths.Max_Height), .None},
	{"max-height", Property(Lengths.Max_Height), .None},
	{"max-inline-size", Property(Lengths.Max_Width), .None},
	{"max-lines", Property(P_OTHERS + int(Others.Max_Lines)), .None},
	{"max-width", Property(Lengths.Max_Width), .None},
	{"min-block-size", Property(Lengths.Min_Height), .None},
	{"min-height", Property(Lengths.Min_Height), .None},
	{"min-inline-size", Property(Lengths.Min_Width), .None},
	{"min-width", Property(Lengths.Min_Width), .None},
	{"mix-blend-mode", Property(P_OTHERS + int(Others.Mix_Blend_Mode)), .None},
	{"object-fit", Property(P_OTHERS + int(Others.Object_Fit)), .None},
	{"object-position", Property(P_OTHERS + int(Others.Object_Position)), .None},
	{"offset-anchor", Property(P_OTHERS + int(Others.Offset_Anchor)), .None},
	{"offset-distance", Property(P_OTHERS + int(Others.Offset_Distance)), .None},
	{"offset-path", Property(P_OTHERS + int(Others.Offset_Path)), .None},
	{"offset-position", Property(P_OTHERS + int(Others.Offset_Position)), .None},
	{"offset-rotate", Property(P_OTHERS + int(Others.Offset_Rotate)), .None},
	{"opacity", Property(P_OTHERS + int(Others.Opacity)), .None},
	{"order", Property(P_OTHERS + int(Others.Order)), .None},
	{"orphans", Property(P_OTHERS + int(Others.Orphans)), .None},
	{"outline", 0, .Outline},
	{"outline-color", Property(P_OTHERS + int(Others.Outline_Color)), .None},
	{"outline-offset", Property(P_OTHERS + int(Others.Outline_Offset)), .None},
	{"outline-style", Property(P_OTHERS + int(Others.Outline_Style)), .None},
	{"outline-width", Property(P_OTHERS + int(Others.Outline_Width)), .None},
	{"overflow", 0, .Overflow},
	{"overflow-clip-margin", Property(P_OTHERS + int(Others.Clip_Margin)), .None},
	{"overflow-wrap", Property(P_WORDS + int(Words.Overflow_Wrap)), .None},
	{"overflow-x", Property(P_WORDS + int(Words.Overflow_X)), .None},
	{"overflow-y", Property(P_WORDS + int(Words.Overflow_Y)), .None},
	{"padding", 0, .Padding},
	{"padding-block", 0, .Padding_Block},
	{"padding-block-end", Property(Lengths.Padding_Bottom), .None},
	{"padding-block-start", Property(Lengths.Padding_Top), .None},
	{"padding-bottom", Property(Lengths.Padding_Bottom), .None},
	{"padding-inline", 0, .Padding_Inline},
	{"padding-inline-end", Property(Lengths.Padding_Right), .None},
	{"padding-inline-start", Property(Lengths.Padding_Left), .None},
	{"padding-left", Property(Lengths.Padding_Left), .None},
	{"padding-right", Property(Lengths.Padding_Right), .None},
	{"padding-top", Property(Lengths.Padding_Top), .None},
	{"page-break-after", 0, .Page_Break_After},
	{"page-break-before", 0, .Page_Break_Before},
	{"page-break-inside", 0, .Page_Break_Inside},
	{"perspective", Property(P_OTHERS + int(Others.Perspective)), .None},
	{"perspective-origin", Property(P_OTHERS + int(Others.Perspective_Origin)), .None},
	{"place-content", 0, .Place_Content},
	{"place-items", 0, .Place_Items},
	{"place-self", 0, .Place_Self},
	{"pointer-events", Property(P_WORDS + int(Words.Pointer_Events)), .None},
	{"position", Property(P_WORDS + int(Words.Position)), .None},
	{"position-anchor", Property(P_OTHERS + int(Others.Position_Anchor)), .None},
	{"position-area", Property(P_OTHERS + int(Others.Position_Area)), .None},
	{"position-try-fallbacks", Property(P_OTHERS + int(Others.Position_Try_Fallbacks)), .None},
	{"position-try-order", Property(P_OTHERS + int(Others.Position_Try_Order)), .None},
	{"quotes", Property(P_OTHERS + int(Others.Quotes)), .None},
	{"right", Property(Lengths.Right), .None},
	{"rotate", Property(P_OTHERS + int(Others.Rotate)), .None},
	{"row-gap", Property(Lengths.Row_Gap), .None},
	{"row-rule", 0, .Row_Rule},
	{"row-rule-break", Property(P_WORDS + int(Words.Row_Rule_Break)), .None},
	{"row-rule-color", Property(P_OTHERS + int(Others.Row_Rule_Color)), .None},
	{"row-rule-inset", 0, .Row_Insets},
	{"row-rule-inset-cap", 0, .Row_Insets_Cap},
	{"row-rule-inset-cap-end", Property(P_OTHERS + int(Others.Row_Inset_Cap_End)), .None},
	{"row-rule-inset-cap-start", Property(P_OTHERS + int(Others.Row_Inset_Cap_Start)), .None},
	{"row-rule-inset-end", 0, .Row_Insets_End},
	{"row-rule-inset-junction", 0, .Row_Insets_Junction},
	{"row-rule-inset-junction-end", Property(P_OTHERS + int(Others.Row_Inset_Junction_End)), .None},
	{"row-rule-inset-junction-start", Property(P_OTHERS + int(Others.Row_Inset_Junction_Start)), .None},
	{"row-rule-inset-start", 0, .Row_Insets_Start},
	{"row-rule-style", Property(P_OTHERS + int(Others.Row_Rule_Style)), .None},
	{"row-rule-visibility-items", Property(P_WORDS + int(Words.Row_Rule_Seen)), .None},
	{"row-rule-width", Property(P_OTHERS + int(Others.Row_Rule_Width)), .None},
	{"ruby-align", Property(P_WORDS + int(Words.Ruby_Align)), .None},
	{"ruby-overhang", Property(P_WORDS + int(Words.Ruby_Overhang)), .None},
	{"ruby-position", Property(P_WORDS + int(Words.Ruby_Position)), .None},
	{"rule", 0, .Both_Rules},
	{"rule-break", 0, .Both_Breaks},
	{"rule-color", 0, .Both_Colors},
	{"rule-inset", 0, .Both_Insets},
	{"rule-inset-cap", 0, .Both_Insets_Cap},
	{"rule-inset-cap-end", 0, .Both_Cap_End},
	{"rule-inset-cap-start", 0, .Both_Cap_Start},
	{"rule-inset-end", 0, .Both_Insets_End},
	{"rule-inset-junction", 0, .Both_Insets_Junction},
	{"rule-inset-junction-end", 0, .Both_Junction_End},
	{"rule-inset-junction-start", 0, .Both_Junction_Start},
	{"rule-inset-start", 0, .Both_Insets_Start},
	{"rule-overlap", Property(P_WORDS + int(Words.Rule_Overlap)), .None},
	{"rule-style", 0, .Both_Styles},
	{"rule-visibility-items", 0, .Both_Seen},
	{"rule-width", 0, .Both_Widths},
	{"scale", Property(P_OTHERS + int(Others.Scale)), .None},
	{"scrollbar-width", Property(P_WORDS + int(Words.Scrollbar_Width)), .None},
	{"shape-image-threshold", Property(P_OTHERS + int(Others.Shape_Threshold)), .None},
	{"shape-margin", Property(P_OTHERS + int(Others.Shape_Margin)), .None},
	{"shape-outside", Property(P_OTHERS + int(Others.Shape_Outside)), .None},
	{"stroke", Property(P_OTHERS + int(Others.Stroke)), .None},
	{"stroke-width", Property(P_OTHERS + int(Others.Stroke_Width)), .None},
	{"tab-size", Property(Lengths.Tab_Size), .None},
	{"table-layout", Property(P_WORDS + int(Words.Table_Layout)), .None},
	{"text-align", Property(P_WORDS + int(Words.Text_Align)), .None},
	{"text-align-last", Property(P_WORDS + int(Words.Text_Align_Last)), .None},
	{"text-autospace", Property(P_WORDS + int(Words.Text_Autospace)), .None},
	{"text-box", 0, .Text_Box},
	{"text-box-edge", Property(P_WORDS + int(Words.Text_Box_Edge)), .None},
	{"text-box-trim", Property(P_WORDS + int(Words.Text_Box_Trim)), .None},
	{"text-decoration", 0, .Text_Decoration},
	{"text-decoration-color", Property(P_OTHERS + int(Others.Decoration_Color)), .None},
	{"text-decoration-inset", 0, .Decoration_Inset},
	{"text-decoration-line", Property(P_OTHERS + int(Others.Decoration)), .None},
	{"text-decoration-skip-ink", Property(P_OTHERS + int(Others.Skip_Ink)), .None},
	{"text-decoration-skip-spaces", Property(P_OTHERS + int(Others.Skip_Spaces)), .None},
	{"text-decoration-style", Property(P_OTHERS + int(Others.Decoration_Style)), .None},
	{"text-decoration-thickness", Property(P_OTHERS + int(Others.Decoration_Thickness)), .None},
	{"text-emphasis", 0, .Text_Emphasis},
	{"text-emphasis-color", Property(P_OTHERS + int(Others.Emphasis_Color)), .None},
	{"text-emphasis-position", Property(P_OTHERS + int(Others.Emphasis_Position)), .None},
	{"text-emphasis-style", Property(P_OTHERS + int(Others.Emphasis_Style)), .None},
	{"text-indent", Property(Lengths.Text_Indent), .None},
	{"text-justify", Property(P_WORDS + int(Words.Text_Justify)), .None},
	{"text-orientation", Property(P_WORDS + int(Words.Text_Orientation)), .None},
	{"text-overflow", Property(P_WORDS + int(Words.Text_Overflow)), .None},
	{"text-shadow", Property(P_OTHERS + int(Others.Text_Shadow)), .None},
	{"text-transform", Property(P_WORDS + int(Words.Text_Transform)), .None},
	{"text-underline-offset", Property(P_OTHERS + int(Others.Underline_Offset)), .None},
	{"text-wrap", 0, .Text_Wrap},
	{"text-wrap-mode", Property(P_WORDS + int(Words.Text_Wrap_Mode)), .None},
	{"text-wrap-style", Property(P_WORDS + int(Words.Text_Wrap_Style)), .None},
	{"top", Property(Lengths.Top), .None},
	{"transform", Property(P_OTHERS + int(Others.Transform)), .None},
	{"transform-box", Property(P_WORDS + int(Words.Transform_Box)), .None},
	{"transform-origin", Property(P_OTHERS + int(Others.Transform_Origin)), .None},
	{"transform-style", Property(P_WORDS + int(Words.Transform_Style)), .None},
	{"transition", 0, .Transition},
	{"transition-behavior", Property(P_OTHERS + int(Others.Transition_Behavior)), .None},
	{"transition-delay", Property(P_OTHERS + int(Others.Transition_Delay)), .None},
	{"transition-duration", Property(P_OTHERS + int(Others.Transition_Duration)), .None},
	{"transition-property", Property(P_OTHERS + int(Others.Transition_Property)), .None},
	{"transition-timing-function", Property(P_OTHERS + int(Others.Transition_Timing)), .None},
	{"translate", Property(P_OTHERS + int(Others.Translate)), .None},
	{"unicode-bidi", Property(P_WORDS + int(Words.Unicode_Bidi)), .None},
	{"vertical-align", 0, .Vertical_Align},
	{"view-transition-name", Property(P_OTHERS + int(Others.View_Transition_Name)), .None},
	{"visibility", Property(P_WORDS + int(Words.Visibility)), .None},
	{"white-space", 0, .White_Space},
	{"white-space-collapse", Property(P_WORDS + int(Words.White_Space)), .None},
	{"widows", Property(P_OTHERS + int(Others.Widows)), .None},
	{"width", Property(Lengths.Width), .None},
	{"will-change", Property(P_OTHERS + int(Others.Will_Change)), .None},
	{"word-break", Property(P_WORDS + int(Words.Word_Break)), .None},
	{"word-spacing", Property(Lengths.Word_Spacing), .None},
	{"word-wrap", Property(P_WORDS + int(Words.Overflow_Wrap)), .None},
	{"wrap-inside", Property(P_WORDS + int(Words.Wrap_Inside)), .None},
	{"writing-mode", Property(P_WORDS + int(Words.Writing_Mode)), .None},
	{"z-index", Property(P_OTHERS + int(Others.Z_Index)), .None},
	{"zoom", Property(P_OTHERS + int(Others.Zoom)), .None},
}

@(private)
property_find :: proc "contextless" (name: string) -> (property: Property, short: Short, ok: bool) {
	folded: [40]u8
	if len(name) > len(folded) {
		return
	}
	for i in 0 ..< len(name) {
		folded[i] = html.lower(name[i])
	}
	key := string(folded[:len(name)])
	from, to := 0, len(KNOWN)
	for from < to {
		middle := (from + to) / 2
		if KNOWN[middle].name < key {
			from = middle + 1
		} else {
			to = middle
		}
	}
	if from == len(KNOWN) || KNOWN[from].name != key {
		return
	}
	return KNOWN[from].property, KNOWN[from].short, true
}

@(private)
word_find :: proc "contextless" (name: string) -> Word {
	folded: [32]u8
	if len(name) > len(folded) {
		return .None_Such
	}
	for i in 0 ..< len(name) {
		folded[i] = html.lower(name[i])
	}
	key := string(folded[:len(name)])
	from, to := 1, len(word_names)
	for from < to {
		middle := (from + to) / 2
		if word_names[Word(middle)] < key {
			from = middle + 1
		} else {
			to = middle
		}
	}
	return Word(from) if from < len(word_names) && word_names[Word(from)] == key else .None_Such
}

// The words that a property can have
@(private)
word_fits :: proc "contextless" (p: Words, w: Word) -> bool {
	switch p {
	case .Display:
		#partial switch w {
		case .None, .Block, .Inline, .Inline_Block, .Flex, .Inline_Flex, .List_Item, .Table, .Inline_Table, .Table_Row, .Table_Cell,
		     .Table_Caption, .Table_Column, .Table_Column_Group, .Table_Row_Group, .Table_Header_Group, .Table_Footer_Group,
		     .Contents, .Flow_Root, .Grid, .Inline_Grid, .Grid_Lanes, .Inline_Grid_Lanes, .Webkit_Box, .Webkit_Inline_Box, .Layout,
		     .Ruby, .Block_Ruby, .Ruby_Base, .Ruby_Text, .Ruby_Base_Container, .Ruby_Text_Container: return true
		}
	case .Position:  return w == .Static || w == .Relative || w == .Absolute || w == .Fixed || w == .Sticky
	case .Float:     return w == .None || w == .Left || w == .Right
	case .Clear:     return w == .None || w == .Left || w == .Right || w == .Both
	case .Overflow_X, .Overflow_Y: return w == .Visible || w == .Hidden || w == .Clip || w == .Scroll || w == .Auto
	case .Box_Sizing: return w == .Content_Box || w == .Border_Box
	case .Border_Top_Style, .Border_Right_Style, .Border_Bottom_Style, .Border_Left_Style:
		#partial switch w {
		case .None, .Hidden, .Dotted, .Dashed, .Solid, .Double, .Groove, .Ridge, .Inset, .Outset: return true
		}
	case .Flex_Direction: return w == .Row || w == .Row_Reverse || w == .Column || w == .Column_Reverse
	case .Flex_Wrap: return w == .Nowrap || w == .Wrap || w == .Wrap_Reverse || w == .Balance || w == .Wrap_Reverse_Balance
	case .Grid_Flow: return w == .Row || w == .Column || w == .Dense || w == .Column_Dense
	case .Lanes_Direction:
		#partial switch w {
		case .Normal, .Row, .Row_Fill_Reverse, .Row_Both_Reverse, .Row_Track_Reverse,
		     .Column, .Column_Fill_Reverse, .Column_Both_Reverse, .Column_Track_Reverse: return true
		}
	case .Justify_Content, .Align_Items, .Align_Self, .Align_Content, .Justify_Items, .Justify_Self:
		#partial switch w {
		case .Normal, .Stretch, .Start, .End, .Flex_Start, .Flex_End, .Center, .Left, .Right, .Baseline, .Space_Between,
		     .Space_Around, .Space_Evenly, .Self_Start, .Self_End, .Safe_Center, .Safe_End, .Safe_Flex_Start, .Flow_Start, .Flow_End: return true
		case .Unsafe_Center, .Unsafe_End: return p == .Align_Content
		case .Auto: return p == .Align_Self || p == .Justify_Self
		}
	case .Table_Layout: return w == .Auto || w == .Fixed
	case .Vertical_Align:
		#partial switch w {
		case .Baseline, .Sub, .Super, .Top, .Text_Top, .Middle, .Bottom, .Text_Bottom: return true
		}
	case .Background_Repeat: return w == .Repeat || w == .Repeat_X || w == .Repeat_Y || w == .No_Repeat || w == .Space || w == .Round
	case .Background_Attachment: return w == .Scroll || w == .Fixed || w == .Local
	case .Clip: return false // clip_read
	case .Visibility: return w == .Visible || w == .Hidden || w == .Collapse
	case .Font_Style: return w == .Normal || w == .Italic || w == .Oblique
	case .Text_Align_Last: return w == .Auto || word_fits(.Text_Align, w)
	case .Text_Align: return w == .Left || w == .Right || w == .Center || w == .Justify || w == .Start || w == .End
	case .Text_Transform: return w == .None || w == .Capitalize || w == .Uppercase || w == .Lowercase
	case .White_Space: return w == .Normal || w == .Pre || w == .Nowrap || w == .Pre_Wrap || w == .Pre_Line || w == .Break_Spaces
	case .Text_Wrap_Mode: return w == .Wrap || w == .Nowrap
	case .Text_Wrap_Style: return w == .Auto || w == .Balance || w == .Stable || w == .Pretty
	case .Overflow_Wrap: return w == .Normal || w == .Break_Word || w == .Anywhere
	case .Word_Break: return w == .Normal || w == .Break_All || w == .Keep_All || w == .Break_Word
	case .Wrap_Inside: return w == .Auto || w == .Avoid
	case .Text_Justify: return w == .Auto || w == .None || w == .Inter_Word || w == .Inter_Character
	case .Text_Autospace: return w == .Normal || w == .Auto || w == .No_Autospace || w == .Ideograph_Alpha || w == .Ideograph_Numeric || w == .Ideograph_Alpha_Numeric
	case .Hanging_Punctuation: return w == .None || w == .Last
	case .Line_Break: return w == .Auto || w == .Loose || w == .Normal || w == .Strict || w == .Anywhere
	case .List_Style_Type:
		#partial switch w {
		case .None, .Disc, .Circle, .Square, .Disclosure_Closed, .Disclosure_Open, .Decimal, .Decimal_Leading_Zero,
		     .Lower_Roman, .Upper_Roman, .Lower_Alpha,
		     .Upper_Alpha, .Lower_Latin, .Upper_Latin, .Lower_Greek: return true
		}
	case .List_Style_Position: return w == .Inside || w == .Outside
	case .Border_Collapse: return w == .Collapse || w == .Separate
	case .Caption_Side: return w == .Top || w == .Bottom
	case .Text_Overflow: return w == .Clip || w == .Ellipsis
	case .Box_Orient: return w == .Horizontal || w == .Vertical || w == .Inline_Axis || w == .Block_Axis
	case .Pointer_Events: // most are for drawings. https://www.w3.org/TR/SVG2/interact.html#PointerEventsProperty
		#partial switch w {
		case .Auto, .None, .All, .Bounding_Box, .Visible_Painted, .Visible_Fill, .Visible_Stroke, .Visible, .Painted, .Fill, .Stroke: return true
		}
	case .Scrollbar_Width: return w == .Auto || w == .Thin || w == .None
	case .Writing_Mode: return w == .Horizontal_Tb || w == .Vertical_Lr || w == .Vertical_Rl || w == .Sideways_Lr || w == .Sideways_Rl
	case .Text_Orientation: return w == .Mixed || w == .Upright || w == .Sideways
	case .Direction: return w == .Ltr || w == .Rtl
	case .Unicode_Bidi:
		#partial switch w {
		case .Normal, .Embed, .Isolate, .Bidi_Override, .Isolate_Override, .Plaintext: return true
		}
	case .Break_Before, .Break_After: // https://www.w3.org/TR/css-break-3/#break-between
		#partial switch w {
		case .Auto, .Avoid, .Avoid_Page, .Avoid_Column, .Avoid_Region, .Always, .All, .Page, .Left, .Right, .Recto, .Verso, .Column, .Region: return true
		}
	case .Break_Inside: return w == .Auto || w == .Avoid || w == .Avoid_Page || w == .Avoid_Column || w == .Avoid_Region
	case .Box_Decoration_Break: return w == .Slice || w == .Clone
	case .Column_Fill: return w == .Auto || w == .Balance || w == .Balance_All
	case .Column_Span: return w == .None || w == .All
	case .Column_Wrap: return w == .Auto || w == .Nowrap || w == .Wrap
	case .Margin_Trim: return w == .None || w == .Block || w == .Block_Start || w == .Block_End
	case .Text_Box_Trim: return w == .None || w == .Trim_Both || w == .Trim_End || w == .Trim_Start
	case .Text_Box_Edge: return false // text_edge_read
	case .Lanes_Pack: return w == .Normal || w == .Dense
	case .Column_Rule_Break, .Row_Rule_Break: return w == .None || w == .Normal || w == .Intersection
	case .Column_Rule_Seen, .Row_Rule_Seen: return w == .Normal || w == .All || w == .Around || w == .Between
	case .Rule_Overlap: return w == .Row_Over_Column || w == .Column_Over_Row
	case .Font_Caps:
		#partial switch w {
		case .Normal, .Small_Caps, .All_Small_Caps, .Petite_Caps, .All_Petite_Caps, .Unicase, .Titling_Caps: return true
		}
	case .Font_Position: return w == .Normal || w == .Sub || w == .Super
	case .Ruby_Align: return w == .Start || w == .Center || w == .Space_Between || w == .Space_Around
	case .Ruby_Overhang: return w == .Auto || w == .Spaces
	case .Ruby_Position: return w == .Alternate || w == .Over || w == .Under || w == .Inter_Character
	case .Font_Kerning: return w == .Auto || w == .None // `normal` would want it to be done
	case .Synthesis_Weight, .Synthesis_Caps, .Synthesis_Position: return w == .Auto || w == .None
	case .Synthesis_Style: return w == .Auto || w == .None || w == .Oblique_Only
	case .Interpolate_Size: return w == .Numeric_Only || w == .Allow_Keywords
	case .Transform_Style: return w == .Flat || w == .Preserve_3d
	case .Backface_Visibility: return w == .Visible || w == .Hidden
	case .Transform_Box: return w == .Content_Box || w == .Border_Box || w == .Fill_Box || w == .Stroke_Box || w == .View_Box
	}
	return false
}
