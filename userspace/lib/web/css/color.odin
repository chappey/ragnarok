#+vet !unused-procedures
package css

import "lib:math"
import "lib:web/html"

/*
Colors that are written as functions, in all spaces that a page can name, and what is made of other colors.

https://www.w3.org/TR/css-color-4/ https://www.w3.org/TR/css-color-5/
What is painted is a color of the screen, and what that cannot show is cut off at its limits. A script reads it as it was before. Left out: @color-profile.
*/

Space :: enum u8 {
	Srgb, // 0 to 1, as in all spaces of color()
	Hsl, // degrees, and up to 100
	Hwb,
	Lab,
	Lch,
	Oklab,
	Oklch,
	Srgb_Linear,
	Display_P3,
	Display_P3_Linear,
	A98,
	Prophoto,
	Rec2020,
	Xyz_D50,
	Xyz,
}

@(private, rodata)
space_names := [Space]string {
	.Srgb = "srgb", .Hsl = "hsl", .Hwb = "hwb", .Lab = "lab", .Lch = "lch", .Oklab = "oklab", .Oklch = "oklch",
	.Srgb_Linear = "srgb-linear", .Display_P3 = "display-p3", .Display_P3_Linear = "display-p3-linear", .A98 = "a98-rgb",
	.Prophoto = "prophoto-rgb", .Rec2020 = "rec2020", .Xyz_D50 = "xyz-d50", .Xyz = "xyz-d65",
}

// What the three parts of a color are called in it, a letter for each
@(private, rodata)
space_parts := [Space]string {
	.Srgb = "rgb", .Hsl = "hsl", .Hwb = "hwb", .Lab = "lab", .Lch = "lch", .Oklab = "lab", .Oklch = "lch",
	.Srgb_Linear = "rgb", .Display_P3 = "rgb", .Display_P3_Linear = "rgb", .A98 = "rgb", .Prophoto = "rgb",
	.Rec2020 = "rgb", .Xyz_D50 = "xyz", .Xyz = "xyz",
}

@(private)
ALPHA :: 3 // where it is in Tint.parts

Parts :: bit_set[0 ..< 4; u8]

// A color before it is one of the screen
Tint :: struct {
	space:   Space,
	parts:   [4]f32,
	missing: Parts, // those that are `none`, and 0 in `parts`: https://www.w3.org/TR/css-color-4/#missing
	modern:  bool, // not in one of the forms that were there first: #color-syntax-legacy
}

// How two colors become one. https://www.w3.org/TR/css-color-4/#color-interpolation-method
@(private)
Blend :: struct {
	space: Space,
	hue:   Hue_Way,
}

// https://www.w3.org/TR/css-color-4/#hue-interpolation
@(private)
Hue_Way :: enum u8 {
	Shorter,
	Longer,
	Increasing,
	Decreasing,
}

@(private)
MIX_MOST :: 8 // our choice: colors in one color-mix()

// -- From one space to another --

@(private = "file")
Rows :: [3][3]f32

// https://www.w3.org/TR/css-color-4/#color-conversion-code
@(private = "file", rodata)
srgb_to_xyz := Rows{
	{506752.0 / 1228815, 87881.0 / 245763, 12673.0 / 70218}, {87098.0 / 409605, 175762.0 / 245763, 12673.0 / 175545},
	{7918.0 / 409605, 87881.0 / 737289, 1001167.0 / 1053270},
}
@(private = "file", rodata)
srgb_from_xyz := Rows{
	{12831.0 / 3959, -329.0 / 214, -1974.0 / 3959}, {-851781.0 / 878810, 1648619.0 / 878810, 36519.0 / 878810},
	{705.0 / 12673, -2585.0 / 12673, 705.0 / 667},
}
@(private = "file", rodata)
p3_to_xyz := Rows{
	{608311.0 / 1250200, 189793.0 / 714400, 198249.0 / 1000160}, {35783.0 / 156275, 247089.0 / 357200, 198249.0 / 2500400},
	{0, 32229.0 / 714400, 5220557.0 / 5000800},
}
@(private = "file", rodata)
p3_from_xyz := Rows{
	{446124.0 / 178915, -333277.0 / 357830, -72051.0 / 178915}, {-14852.0 / 17905, 63121.0 / 35810, 423.0 / 17905},
	{11844.0 / 330415, -50337.0 / 660830, 316169.0 / 330415},
}
@(private = "file", rodata)
a98_to_xyz := Rows{
	{573536.0 / 994567, 263643.0 / 1420810, 187206.0 / 994567}, {591459.0 / 1989134, 6239551.0 / 9945670, 374412.0 / 4972835},
	{53769.0 / 1989134, 351524.0 / 4972835, 4929758.0 / 4972835},
}
@(private = "file", rodata)
a98_from_xyz := Rows{
	{1829569.0 / 896150, -506331.0 / 896150, -308931.0 / 896150}, {-851781.0 / 878810, 1648619.0 / 878810, 36519.0 / 878810},
	{16779.0 / 1248040, -147721.0 / 1248040, 1266979.0 / 1248040},
}
@(private = "file", rodata)
rec2020_to_xyz := Rows{
	{63426534.0 / 99577255, 20160776.0 / 139408157, 47086771.0 / 278816314},
	{26158966.0 / 99577255, 472592308.0 / 697040785, 8267143.0 / 139408157}, {0, 19567812.0 / 697040785, 295819943.0 / 278816314},
}
@(private = "file", rodata)
rec2020_from_xyz := Rows{
	{30757411.0 / 17917100, -6372589.0 / 17917100, -4539589.0 / 17917100},
	{-19765991.0 / 29648200, 47925759.0 / 29648200, 467509.0 / 29648200},
	{792561.0 / 44930125, -1921689.0 / 44930125, 42328811.0 / 44930125},
}
@(private = "file", rodata)
prophoto_to_d50 := Rows{{0.7977666, 0.1351813, 0.0313477}, {0.2880748, 0.7118352, 0.0000899}, {0, 0, 0.8251046}}
@(private = "file", rodata)
prophoto_from_d50 := Rows{{1.3457869, -0.2555721, -0.0511019}, {-0.5446307, 1.5082477, 0.0205274}, {0, 0, 1.2119675}}
@(private = "file", rodata)
d65_to_d50 := Rows{{1.0479298, 0.0229469, -0.0501923}, {0.0296278, 0.9904344, -0.0170738}, {-0.0092430, 0.0150552, 0.7518743}}
@(private = "file", rodata)
d50_to_d65 := Rows{{0.9554734, -0.0230985, 0.0632592}, {-0.0283697, 1.0099954, 0.0210414}, {0.0123140, -0.0205076, 1.3303659}}

@(private = "file", rodata)
white_d50 := [3]f32{0.9642957, 1, 0.8251046}

@(private = "file")
turned :: proc "contextless" (m: ^Rows, v: [3]f32) -> (to: [3]f32) {
	for row, i in m {
		to[i] = row[0] * v[0] + row[1] * v[1] + row[2] * v[2]
	}
	return
}

// Below 0 a curve goes on as its mirror image, as a color can lie outside of a space.
@(private = "file")
raised :: proc "contextless" (v: [3]f32, power: f32) -> (to: [3]f32) {
	for x, i in v {
		to[i] = 0 if x == 0 else math.sign(x) * math.pow(abs(x), power)
	}
	return
}

@(private = "file")
screen_to_light :: proc "contextless" (v: [3]f32) -> (to: [3]f32) {
	for x, i in v {
		to[i] = x / 12.92 if abs(x) <= 0.04045 else math.sign(x) * math.pow((abs(x) + 0.055) / 1.055, 2.4)
	}
	return
}

@(private = "file")
light_to_screen :: proc "contextless" (v: [3]f32) -> (to: [3]f32) {
	for x, i in v {
		to[i] = 12.92 * x if abs(x) <= 0.0031308 else math.sign(x) * (1.055 * math.pow(abs(x), 1 / 2.4) - 0.055)
	}
	return
}

@(private = "file")
hue_turned :: proc "contextless" (hue: f32) -> f32 { // from 0 up to 360 degrees
	return hue - 360 * math.floor(hue / 360)
}

@(private = "file")
is_polar :: proc "contextless" (space: Space) -> bool {
	return space == .Hsl || space == .Hwb || space == .Lch || space == .Oklch
}

@(private = "file")
hue_at :: proc "contextless" (space: Space) -> int {
	return 0 if space == .Hsl || space == .Hwb else 2
}

// https://www.w3.org/TR/css-color-4/#hsl-to-rgb
@(private = "file")
hsl_to_screen :: proc "contextless" (hue, saturation, lightness: f32) -> (to: [3]f32) {
	h, s, l := hue_turned(hue) / 30, saturation / 100, lightness / 100
	for i in 0 ..< 3 {
		k := (0 if i == 0 else 8 if i == 1 else 4) + h
		k -= 12 if k >= 12 else 0
		to[i] = l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))
	}
	return
}

@(private = "file")
hue_of :: proc "contextless" (v: [3]f32) -> f32 {
	high := max(v[0], v[1], v[2])
	d := high - min(v[0], v[1], v[2])
	switch {
	case d == 0:       return 0
	case high == v[0]: return hue_turned((v[1] - v[2]) / d * 60)
	case high == v[1]: return (v[2] - v[0]) / d * 60 + 120
	}
	return (v[0] - v[1]) / d * 60 + 240
}

// https://www.w3.org/TR/css-color-4/#rgb-to-hsl
@(private = "file")
screen_to_hsl :: proc "contextless" (v: [3]f32) -> [3]f32 {
	low, high := min(v[0], v[1], v[2]), max(v[0], v[1], v[2])
	light := (low + high) / 2
	hue := hue_of(v)
	strong := 0 if low == high || abs(light) <= 1e-5 || abs(1 - light) < 1e-5 else (high - light) / min(light, 1 - light)
	if strong < 0 { // far outside of what the screen can show
		hue, strong = hue_turned(hue + 180), -strong
	}
	return {hue, strong * 100, light * 100}
}

// From how strong and in which direction to the two axes, and back. https://www.w3.org/TR/css-color-4/#lch-to-lab
@(private = "file")
from_polar :: proc "contextless" (v: [3]f32) -> [3]f32 {
	sine, cosine := math.sincos(hue_turned(v[2]) * math.PI / 180)
	return {v[0], v[1] * cosine, v[1] * sine}
}

@(private = "file")
to_polar :: proc "contextless" (v: [3]f32) -> [3]f32 {
	return {v[0], math.sqrt(v[1] * v[1] + v[2] * v[2]), hue_turned(math.atan2(v[2], v[1]) * 180 / math.PI)}
}

// As red, green and blue light of the screen
@(private = "file")
to_light :: proc "contextless" (space: Space, v: [3]f32) -> [3]f32 {
	v := v
	switch space {
	case .Srgb: return screen_to_light(v)
	case .Hsl:  return screen_to_light(hsl_to_screen(v[0], v[1], v[2]))
	case .Hwb: // https://www.w3.org/TR/css-color-4/#hwb-to-rgb
		white, black := v[1] / 100, v[2] / 100
		if white + black >= 1 {
			return screen_to_light(white / (white + black))
		}
		return screen_to_light(hsl_to_screen(v[0], 100, 50) * (1 - white - black) + white)
	case .Lab, .Lch:
		v = from_polar(v) if space == .Lch else v
		fy := (v[0] + 16) / 116
		for f, i in ([3]f32{fy + v[1] / 500, fy, fy - v[2] / 200}) {
			v[i] = (f * f * f if f > 24.0 / 116 else (116 * f - 16) * 27 / 24389) * white_d50[i]
		}
		return turned(&srgb_from_xyz, turned(&d50_to_d65, v))
	case .Oklab, .Oklch:
		v = from_polar(v) if space == .Oklch else v
		l := v[0] + 0.3963377774 * v[1] + 0.2158037573 * v[2]
		m := v[0] - 0.1055613458 * v[1] - 0.0638541728 * v[2]
		s := v[0] - 0.0894841775 * v[1] - 1.2914855480 * v[2]
		l, m, s = l * l * l, m * m * m, s * s * s
		return {
			4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
			-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
			-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
		}
	case .Srgb_Linear:       return v
	case .Display_P3:        v = turned(&p3_to_xyz, screen_to_light(v))
	case .Display_P3_Linear: v = turned(&p3_to_xyz, v)
	case .A98:               v = turned(&a98_to_xyz, raised(v, 563.0 / 256))
	case .Rec2020:           v = turned(&rec2020_to_xyz, raised(v, 2.4))
	case .Prophoto:
		light := raised(v, 1.8)
		for x, i in v {
			light[i] = x / 16 if abs(x) <= 16.0 / 512 else light[i]
		}
		v = turned(&d50_to_d65, turned(&prophoto_to_d50, light))
	case .Xyz_D50: v = turned(&d50_to_d65, v)
	case .Xyz:
	}
	return turned(&srgb_from_xyz, v)
}

@(private = "file")
from_light :: proc "contextless" (space: Space, v: [3]f32) -> [3]f32 {
	#partial switch space {
	case .Srgb_Linear: return v
	case .Srgb:        return light_to_screen(v)
	case .Hsl:         return screen_to_hsl(light_to_screen(v))
	case .Hwb: // https://www.w3.org/TR/css-color-4/#rgb-to-hwb
		x := light_to_screen(v)
		return {hue_of(x), 100 * min(x[0], x[1], x[2]), 100 * (1 - max(x[0], x[1], x[2]))}
	case .Oklab, .Oklch:
		l := math.cbrt(0.4122214708 * v[0] + 0.5363325363 * v[1] + 0.0514459929 * v[2])
		m := math.cbrt(0.2119034982 * v[0] + 0.6806995451 * v[1] + 0.1073969566 * v[2])
		s := math.cbrt(0.0883024619 * v[0] + 0.2817188376 * v[1] + 0.6299787005 * v[2])
		lab := [3]f32{
			0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
			1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
			0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
		}
		return to_polar(lab) if space == .Oklch else lab
	}
	xyz := turned(&srgb_to_xyz, v)
	#partial switch space {
	case .Display_P3:        return light_to_screen(turned(&p3_from_xyz, xyz))
	case .Display_P3_Linear: return turned(&p3_from_xyz, xyz)
	case .A98:               return raised(turned(&a98_from_xyz, xyz), 256.0 / 563)
	case .Rec2020:           return raised(turned(&rec2020_from_xyz, xyz), 1 / 2.4)
	case .Xyz:               return xyz
	}
	xyz = turned(&d65_to_d50, xyz)
	#partial switch space {
	case .Prophoto:
		light := turned(&prophoto_from_d50, xyz)
		xyz = raised(light, 1 / 1.8)
		for x, i in light {
			xyz[i] = 16 * x if abs(x) < 1.0 / 512 else xyz[i]
		}
	case .Lab, .Lch:
		for &x, i in xyz {
			x /= white_d50[i]
			x = math.cbrt(x) if x > 216.0 / 24389 else (24389.0 / 27 * x + 16) / 116
		}
		xyz = {116 * xyz[1] - 16, 500 * (xyz[0] - xyz[1]), 200 * (xyz[1] - xyz[2])}
		return to_polar(xyz) if space == .Lch else xyz
	}
	return xyz
}

@(private = "file")
Likeness :: enum u8 {
	None,
	Red,
	Green,
	Blue,
	Light,
	Colorful,
	Hue,
	A,
	B,
}

// Which parts mean the same in two spaces. https://www.w3.org/TR/css-color-4/#interpolation-missing
@(private = "file")
likeness :: proc "contextless" (space: Space) -> [3]Likeness {
	#partial switch space {
	case .Hsl:         return {.Hue, .Colorful, .Light}
	case .Hwb:         return {.Hue, .None, .None}
	case .Lab, .Oklab: return {.Light, .A, .B}
	case .Lch, .Oklch: return {.Light, .Colorful, .Hue}
	}
	return {.Red, .Green, .Blue}
}

// The same color in another space. https://www.w3.org/TR/css-color-4/#color-convert-algorithm
@(private)
tint_in :: proc "contextless" (t: Tint, space: Space) -> (to: Tint) {
	if t.space == space {
		return t
	}
	to = {space = space, missing = t.missing & {ALPHA}, modern = t.modern}
	light := to_light(t.space, t.parts.xyz)
	to.parts.xyz = from_light(space, light)
	to.parts[ALPHA] = t.parts[ALPHA]
	// What has no color has no hue: #powerless. Gray that was rounded on the way is still gray.
	is_gray := max(abs(light[0] - light[1]), abs(light[1] - light[2])) <= 2e-6 * max(1, abs(light[1]))
	#partial switch space {
	case .Hsl:   is_gray |= to.parts[1] <= 0.001
	case .Hwb:   is_gray |= to.parts[1] + to.parts[2] >= 99.999
	case .Lch:   is_gray |= to.parts[1] <= 0.0015
	case .Oklch: is_gray |= to.parts[1] <= 0.000004
	}
	if is_polar(space) && is_gray {
		to.missing += {hue_at(space)}
	}
	if t.missing - {ALPHA} != {} {
		from_like, to_like := likeness(t.space), likeness(space)
		from_rest, to_rest := Parts{0, 1, 2}, Parts{0, 1, 2}
		for one, i in from_like {
			for other, k in to_like {
				if one != other || one == .None {
					continue
				}
				from_rest -= {i}
				to_rest -= {k}
				if i in t.missing {
					to.missing += {k}
				}
			}
		}
		if from_rest != {} && from_rest <= t.missing {
			to.missing += to_rest
		}
	}
	for &part, i in to.parts {
		part = 0 if i in to.missing || math.is_nan(part) else clamp(part, -1e6, 1e6) // no infinity goes on from here
	}
	return
}

@(private)
tint_of :: proc "contextless" (color: u32) -> Tint {
	return {parts = {f32(color >> 16 & 255) / 255, f32(color >> 8 & 255) / 255, f32(color & 255) / 255, f32(color >> 24) / 255}}
}

// As 0xAARRGGBB
@(private)
color_of :: proc "contextless" (t: Tint) -> (color: u32) {
	on_screen := tint_in(t, .Srgb).parts
	for i in ([4]int{ALPHA, 0, 1, 2}) {
		part := on_screen[i]
		color = color << 8 | (u32(min(part, 1) * 255 + 0.5) if part > 0 else 0) // 0 also if it is no number
	}
	return
}

// Part of the way from one to another. https://www.w3.org/TR/css-color-4/#interpolation
@(private)
tints_mix :: proc "contextless" (from, to: Tint, part: f32, how: Blend) -> (mixed: Tint) {
	a, b := tint_in(from, how.space), tint_in(to, how.space)
	for i in 0 ..< 4 { // what one does not say is as in the other one
		if i in a.missing && i not_in b.missing {
			a.parts[i] = b.parts[i]
		} else if i in b.missing && i not_in a.missing {
			b.parts[i] = a.parts[i]
		}
	}
	mixed = {space = how.space, missing = a.missing & b.missing, modern = true}
	if ALPHA in mixed.missing {
		a.parts[ALPHA], b.parts[ALPHA] = 1, 1 // both as they are
	}
	alpha := min(math.lerp(a.parts[ALPHA], b.parts[ALPHA], part), 1) // more of it only if `part` is above 1
	hue := hue_at(how.space) if is_polar(how.space) else -1
	for i in 0 ..< 3 {
		x, y := a.parts[i], b.parts[i]
		if i != hue {
			mixed.parts[i] = math.lerp(x * a.parts[ALPHA], y * b.parts[ALPHA], part) / alpha if alpha > 0 else 0
			continue
		}
		x, y = hue_turned(x), hue_turned(y)
		d := y - x
		switch how.hue {
		case .Shorter:
			x += 360 if d > 180 else 0
			y += 360 if d < -180 else 0
		case .Longer:
			x += 360 if d > 0 && d < 180 else 0
			y += 360 if d > -180 && d <= 0 else 0
		case .Increasing: y += 360 if d < 0 else 0
		case .Decreasing: x += 360 if d > 0 else 0
		}
		mixed.parts[i] = hue_turned(math.lerp(x, y, part))
	}
	mixed.parts[ALPHA] = 0 if ALPHA in mixed.missing else alpha
	return
}

// Between two colors of the screen, each as strong as it is solid. https://www.w3.org/TR/css-color-4/#interpolation-alpha
@(private)
colors_mix :: proc "contextless" (a, b: u32, part: f32) -> (mixed: u32) {
	part_a, part_b := f32(a >> 24) * (1 - part), f32(b >> 24) * part
	alpha := part_a + part_b
	if alpha <= 0 {
		return b & 0xFFFFFF
	}
	mixed = u32(clamp(alpha, 0, 255) + 0.5)
	for shift in ([3]u32{16, 8, 0}) {
		value := (f32(a >> shift & 255) * part_a + f32(b >> shift & 255) * part_b) / alpha
		mixed = mixed << 8 | u32(clamp(value, 0, 255) + 0.5)
	}
	return
}

// -- Kept for scripts --

// The place in Sheets.tints of a color that says more than one of the screen can, or 0. That is also so if there is no room.
@(private)
tint_keep :: proc "contextless" (c: ^Sheets, d: ^Decl, sizes: ^Sizes) -> u16 {
	TRIES :: 16 // our choice
	if d.more.count == 0 || len(c.tints) < 2 {
		return 0
	}
	used := c.used // a name with an escape in it is a copy
	defer c.used = used
	r := Reader{c, int(d.more.at), int(d.more.at + d.more.count)}
	t := next_solid(&r)
	tint, ok := tint_read(&r, &t, sizes)
	if !ok || !tint.modern {
		return 0
	}
	hash := u32(tint.space) << 4 | u32(transmute(u8)tint.missing)
	for part in tint.parts {
		hash = (hash ~ transmute(u32)part) * 0x9E3779B1
		hash ~= hash >> 15
	}
	for i in 0 ..< u32(TRIES) {
		at := 1 + (hash + i) % u32(len(c.tints) - 1)
		if !c.tints[at].modern { // it is free
			c.tints[at] = tint
			c.tint_count += 1
		}
		if c.tints[at] == tint {
			return u16(at)
		}
	}
	return 0
}

// https://www.w3.org/TR/css-color-4/#serializing-color-values https://www.w3.org/TR/css-color-5/#serial-relative-color
// With a text for those of its parts that are kept as calculations.
@(private)
write_tint :: proc "contextless" (w: ^Writer, tint: Tint, sums := [4]string{}) {
	t := tint_in(tint, .Srgb) if (tint.space == .Hsl || tint.space == .Hwb) && tint.missing == {} else tint
	is_function := t.space >= .Hsl && t.space <= .Oklch
	write(w, "" if is_function else "color(")
	write(w, space_names[t.space])
	write(w, "(" if is_function else " ")
	for part, i in t.parts {
		if i == ALPHA && i not_in t.missing && part >= 1 && sums[i] == "" {
			break
		}
		write(w, " / " if i == ALPHA else " " if i > 0 else "")
		if sums[i] != "" {
			write(w, sums[i])
		} else if i in t.missing {
			write(w, "none")
		} else {
			write_number(w, f64(hue_turned(part) if is_polar(t.space) && i == hue_at(t.space) else part))
			write(w, "%" if (t.space == .Hsl || t.space == .Hwb) && i < ALPHA && i > 0 else "")
		}
	}
	write(w, ")")
}

// -- As text --

@(private)
space_find :: proc "contextless" (name: string) -> (Space, bool) {
	for known, space in space_names {
		if html.same(known, name) {
			return space, true
		}
	}
	return .Xyz, html.same(name, "xyz")
}

// Behind the word `in`, up to what is not of it
@(private)
blend_read :: proc "contextless" (r: ^Reader) -> (how: Blend, ok: bool) {
	t := next_solid(r)
	if t.kind != .Ident {
		return
	}
	how.space = space_find(text_of(r.c, t.text)) or_return
	before := r^
	if t = next_solid(r); t.kind == .Ident {
		word := text_of(r.c, t.text)
		known := true
		switch {
		case html.same(word, "shorter"):
		case html.same(word, "longer"):     how.hue = .Longer
		case html.same(word, "increasing"): how.hue = .Increasing
		case html.same(word, "decreasing"): how.hue = .Decreasing
		case: known = false
		}
		if known {
			t = next_solid(r)
			return how, is_polar(how.space) && t.kind == .Ident && html.same(text_of(r.c, t.text), "hue")
		}
	}
	r^ = before
	return how, true
}

// The parts of another color that a new one is made of. https://www.w3.org/TR/css-color-5/#relative-syntax
@(private)
Source_Color :: struct {
	names:   string, // as in space_parts, and `alpha` besides
	parts:   [4]f32,
	missing: Parts,
}

@(private)
origin_part :: proc "contextless" (o: ^Source_Color, name: string) -> int {
	if html.same(name, "alpha") {
		return ALPHA
	}
	for i in 0 ..< len(o.names) {
		if len(name) == 1 && o.names[i] == html.lower(name[0]) {
			return i
		}
	}
	return -1
}

@(private)
COLOR_DEPTH :: 8 // our choice: colors within each other

@(private)
tint_read :: proc "contextless" (r: ^Reader, t: ^Token, s: ^Sizes, depth := 0) -> (tint: Tint, ok: bool) {
	#partial switch t.kind {
	case .Hash: return tint_of(color_hex(text_of(r.c, t.text)) or_return), true
	case .Ident:
		name := text_of(r.c, t.text)
		if html.same(name, "currentcolor") {
			if s != nil && s.tint != 0 {
				return r.c.tints[s.tint], true
			}
			return tint_of(s.color if s != nil else 0xFF_000000), true
		}
		return tint_of(color_named(name) or_return), true
	case .Function: return tint_function(r, text_of(r.c, t.text), s, depth)
	}
	return
}

// Behind the ( of a function, up to and with its )
@(private)
tint_function :: proc "contextless" (r: ^Reader, name: string, s: ^Sizes, depth := 0) -> (tint: Tint, ok: bool) {
	if depth > COLOR_DEPTH {
		return
	}
	switch {
	case html.same(name, "rgb"), html.same(name, "rgba"): return tint_parts(r, .Rgb, .Srgb, s, depth)
	case html.same(name, "hsl"), html.same(name, "hsla"): return tint_parts(r, .Hsl, .Hsl, s, depth)
	case html.same(name, "hwb"):            return tint_parts(r, .Other, .Hwb, s, depth)
	case html.same(name, "lab"):            return tint_parts(r, .Other, .Lab, s, depth)
	case html.same(name, "lch"):            return tint_parts(r, .Other, .Lch, s, depth)
	case html.same(name, "oklab"):          return tint_parts(r, .Other, .Oklab, s, depth)
	case html.same(name, "oklch"):          return tint_parts(r, .Other, .Oklch, s, depth)
	case html.same(name, "color"):          return tint_parts(r, .Color, .Srgb, s, depth)
	case html.same(name, "alpha"):          return tint_parts(r, .Alpha, .Srgb, s, depth)
	case html.same(name, "color-mix"):      return tint_mixed(r, s, depth)
	case html.same(name, "contrast-color"): return tint_against(r, s, depth)
	case html.same(name, "light-dark"): // the first one
		t := next_solid(r)
		tint, ok = tint_read(r, &t, s, depth + 1)
		block_skip(r)
	}
	return
}

// For the lengths that a calculation in a color can compare
@(private = "file")
color_sizes :: proc "contextless" (s: ^Sizes) -> (sizes: Sizes) {
	sizes = s^ if s != nil else {font = 16, root = 16, line = 18}
	sizes.origin, sizes.turns = nil, false // an angle in a color is one
	return
}

@(private = "file")
Form :: enum u8 {
	Rgb, // up to 255, also with commas
	Hsl, // also with commas
	Color, // names its space
	Alpha, // only that part: https://www.w3.org/TR/css-color-5/#relative-alpha
	Other,
}

// The numbers of a color. https://www.w3.org/TR/css-color-4/#color-syntax
@(private = "file")
tint_parts :: proc "contextless" (r: ^Reader, form: Form, space: Space, s: ^Sizes, depth: int) -> (tint: Tint, ok: bool) {
	tint = {space = space, parts = {0, 0, 0, 1}, modern = form != .Rgb && form != .Hsl && space != .Hwb}
	sizes := color_sizes(s)
	origin: Source_Color
	from: Tint
	t := next_solid(r)
	is_relative := t.kind == .Ident && html.same(text_of(r.c, t.text), "from")
	if is_relative {
		t = next_solid(r)
		from = tint_read(r, &t, s, depth + 1) or_return
		t = next_solid(r)
	}
	if form == .Color {
		if t.kind != .Ident {
			return
		}
		tint.space = space_find(text_of(r.c, t.text)) or_return
		if tint.space != .Srgb && tint.space < .Srgb_Linear {
			return
		}
		t = next_solid(r)
	}
	count, commas := 0, 0
	if is_relative {
		from = tint_in(from, from.space if form == .Alpha else tint.space)
		origin = {space_parts[from.space], from.parts, from.missing}
		if form == .Alpha {
			tint, count = from, 3
			origin.names = ""
		} else if form == .Rgb {
			origin.parts.xyz *= 255
		}
		sizes.origin = &origin
		tint.parts[ALPHA], tint.missing = from.parts[ALPHA], from.missing if form == .Alpha else from.missing & {ALPHA}
		tint.modern = true
	} else if form == .Alpha {
		return
	}
	has_slash, after_comma := false, false
	for ; t.kind != .Close && t.kind != .End; t = next_solid(r) {
		#partial switch t.kind {
		case .Comma:
			if after_comma || form != .Rgb && form != .Hsl || is_relative || has_slash || commas != count - 1 {
				return
			}
			commas += 1
			after_comma = true
			continue
		case .Delim:
			if t.char != '/' || has_slash || count != 3 || commas > 0 {
				return
			}
			has_slash = true
			continue
		}
		if count == 4 || count == 3 && !has_slash && commas != 3 || commas > 0 && commas != count {
			return
		}
		value, is_missing := part_read(r, &t, form, tint.space, count, &sizes) or_return
		if is_missing && commas > 0 {
			return
		}
		tint.parts[count] = value
		tint.missing -= {count}
		tint.missing += {count} if is_missing else {}
		count += 1
		after_comma = false
	}
	if count < 3 || after_comma || has_slash != (count == 4 && commas == 0) || form == .Alpha && !has_slash {
		return
	}
	tint.modern ||= tint.missing != {} // the older forms have no `none`
	p := &tint.parts
	p[ALPHA] = clamp(p[ALPHA], 0, 1)
	// What is made of another color can lie outside of what the screen can show.
	#partial switch tint.space {
	case .Srgb:
		if form == .Rgb && !is_relative {
			p[0], p[1], p[2] = clamp(p[0], 0, 1), clamp(p[1], 0, 1), clamp(p[2], 0, 1)
		}
	case .Hsl:
		if !is_relative {
			p[1], p[2] = clamp(p[1], 0, 100), clamp(p[2], 0, 100)
		}
	case .Hwb:
		if !is_relative {
			p[1], p[2] = max(p[1], 0), max(p[2], 0)
		}
	case .Lab:   p[0] = clamp(p[0], 0, 100)
	case .Lch:   p[0], p[1] = clamp(p[0], 0, 100), max(p[1], 0)
	case .Oklab: p[0] = clamp(p[0], 0, 1)
	case .Oklch: p[0], p[1] = clamp(p[0], 0, 1), max(p[1], 0)
	}
	return tint, true
}

// One number of a color, in the measure that Tint has
@(private = "file")
part_read :: proc "contextless" (r: ^Reader, t: ^Token, form: Form, space: Space, at: int, sizes: ^Sizes) -> (value: f32, is_missing, ok: bool) {
	is_hue := at < ALPHA && is_polar(space) && at == hue_at(space)
	full := f32(1) // what 100% is
	if at != ALPHA {
		#partial switch space {
		case .Hsl, .Hwb:     full = 100
		case .Lab, .Lch:     full = 100 if at == 0 else 150 if space == .Lch else 125
		case .Oklab, .Oklch: full = 1 if at == 0 else 0.4
		}
	}
	scale := f32(1.0 / 255 if form == .Rgb && at != ALPHA else 1) // of a plain number
	#partial switch t.kind {
	case .Number:  return t.number * scale, false, true
	case .Percent: return t.number / 100 * full, false, !is_hue
	case .Dimension:
		degrees := degrees_unit(text_of(r.c, t.text))
		return t.number * degrees, false, is_hue && degrees != 0
	case .Ident:
		word := text_of(r.c, t.text)
		if html.same(word, "none") {
			return 0, true, true
		}
		if sizes.origin != nil {
			if part := origin_part(sizes.origin, word); part >= 0 {
				return sizes.origin.parts[part] * scale, part in sizes.origin.missing, true
			}
		}
	case .Function:
		name := text_of(r.c, t.text)
		if !math_is(name) {
			return
		}
		sum := function_read(r, sizes, name, 0)
		switch {
		case !sum.ok:
		case sum.type == .Angle:  return sum.px, false, is_hue
		case sum.type == .Number: return sum.px * scale, false, true
		case: return sum.percent / 100 * full, false, !is_hue && sum.px == 0
		}
	}
	return
}

// Behind the ( of color-mix(). https://www.w3.org/TR/css-color-5/#color-mix
@(private = "file")
tint_mixed :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (mixed: Tint, ok: bool) {
	how := Blend{space = .Oklab}
	colors: [MIX_MOST]Tint
	parts: [MIX_MOST]f32
	count, unsaid := 0, 0
	said := f32(0)
	t := next_solid(r)
	if t.kind == .Ident && html.same(text_of(r.c, t.text), "in") {
		how = blend_read(r) or_return
		if next_solid(r).kind != .Comma {
			return
		}
		t = next_solid(r)
	}
	for { // each with its share in front of it or behind it
		if count == MIX_MOST {
			return
		}
		parts[count] = -1
		has := false
		for ; t.kind != .Comma && t.kind != .Close && t.kind != .End; t = next_solid(r) {
			value := t.number
			is_part := t.kind == .Percent
			if t.kind == .Function && math_is(text_of(r.c, t.text)) {
				sizes := color_sizes(s)
				sum := function_read(r, &sizes, text_of(r.c, t.text), 0)
				if !sum.ok || sum.type != .Length || sum.px != 0 {
					return
				}
				value, is_part = clamp(sum.percent, 0, 100), true
			}
			if is_part {
				if parts[count] >= 0 || value < 0 || value > 100 {
					return
				}
				parts[count] = value
				continue
			}
			if has {
				return
			}
			colors[count] = tint_read(r, &t, s, depth + 1) or_return
			has = true
		}
		if !has {
			return
		}
		if parts[count] < 0 {
			unsaid += 1
		} else {
			said += parts[count]
		}
		count += 1
		if t.kind != .Comma {
			break
		}
		t = next_solid(r)
	}
	// https://drafts.csswg.org/css-values-5/#normalize-mix-percentages
	total := f32(0)
	for &part in parts[:count] {
		if part < 0 {
			part = max(100 - said, 0) / f32(unsaid)
		}
		total += part
	}
	mixed = tint_in(colors[0], how.space)
	mixed.modern = true
	so_far := parts[0]
	for i in 1 ..< count {
		so_far += parts[i]
		mixed = tints_mix(mixed, colors[i], parts[i] / so_far if so_far > 0 else 0.5, how)
	}
	mixed.parts[ALPHA] *= min(total / 100, 1)
	return mixed, true
}

// Behind the ( of contrast-color(): black or white, whichever is easier to read on that color
// https://www.w3.org/TR/css-color-5/#contrast-color https://www.w3.org/TR/WCAG21/#dfn-contrast-ratio
@(private = "file")
tint_against :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (tint: Tint, ok: bool) {
	t := next_solid(r)
	tint = tint_read(r, &t, s, depth + 1) or_return
	if t = next_solid(r); t.kind != .Close && t.kind != .End {
		return
	}
	light := tint_in(tint, .Srgb_Linear).parts
	bright := clamp(turned(&srgb_to_xyz, light.xyz)[1], 0, 1) + 0.05
	return tint_of(0xFF_FFFFFF if 1.05 / bright >= bright / 0.05 else 0xFF_000000), true
}
