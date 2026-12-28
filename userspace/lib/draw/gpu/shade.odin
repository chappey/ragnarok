package gpu

import "base:intrinsics"

/*
How bright a point is. This is worked out at the vertices of triangles that are not large, and on others at corners of blocks
of 8 by 8 pixels, and goes evenly from one to the next. So a pixel costs no square root and no division, only
`texel * light + glow`.

That works because of two things that are done here and not per pixel. What the screen shows is taken for the square root of
the light, and the root of a product is the product of the roots: the texture stays as it is in its file, and only the
light needs one. And the two parts are made so that they are never more than 1 together, so nothing has to be cut off.
*/

// What light makes of a texel, on the screen: texel * [0] + [1]. In units of the raster, see LIGHT_ONE and GLOW_ONE.
@(private)
Light :: [2]Four

@(private)
Shade :: struct {
	lit, dark: Light, // with the sun, and in the shadow of something
}

@(private)
LIGHT_ONE :: 65536 * 0.994 // a little less than it could be, for what rounding adds on the way
@(private)
GLOW_ONE :: 255 * 65536 * 0.994
@(private)
LIGHT_LEAST :: 64 // and never quite 0, for what it takes away
@(private)
GLOW_LEAST :: 2048

@(private)
ONES :: Four{1, 1, 1, 1}
@(private)
ZEROS :: Four{0, 0, 0, 0}

// `normal` has any length. `tint` is the color of the vertex.
@(private)
light_find :: proc "contextless" (s: ^Soft, world, normal: Vec3, tint: Four, out: ^Shade) {
	frame, material := s.frame, &s.material
	base := s.base * tint
	to_eye := frame.eye - world
	far_squared := dot3(to_eye, to_eye)
	n := unit(normal)
	light, dark, glow, dark_glow: Four
	#partial switch s.pipeline.shading {
	case .Normals:
		out.lit = {splat(LIGHT_LEAST), (four(n) * splat(0.5) + splat(0.5)) * splat(GLOW_ONE)}
		out.dark = out.lit
		return
	case .Depth:
		near := 1 / (1 + 0.15 * root(far_squared)) // our choice: something can be told apart from 1 to 50
		out.lit = {splat(LIGHT_LEAST), splat(near * GLOW_ONE)}
		out.dark = out.lit
		return
	case .Unlit:
		light = base
		dark = base
	case:
		v := to_eye * (1 / root(max(far_squared, 1e-12)))
		facing := dot3(n, v)
		if facing < 0 && s.pipeline.cull == .None {
			n, facing = -n, -facing
		}
		facing = max(facing, 1e-3)
		sun, sky, ground := four(frame.sun), four(frame.sky), four(frame.ground)
		around := ground + (sky - ground) * splat(n.y * 0.5 + 0.5) // light from everywhere: a hemisphere of two colors
		toward := dot3(n, frame.to_sun)
		direct, shine: Four
		if toward > 0 {
			direct = sun * splat(toward)
		}
		if s.pipeline.shading == .Metallic_Roughness {
			// glTF 2.0, B.3.5, but for the 1 / pi, which is in the light of the sun here
			// https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#appendix-b-brdf-implementation
			a2, bend := s.alpha_squared, f32(0)
			if toward > 0 {
				h := unit(frame.to_sun + v)
				nh, vh := max(dot3(n, h), 0), clamp01(dot3(v, h))
				d := nh * nh * (a2 - 1) + 1
				spread := a2 / (d * d)
				hides := 1 / ((toward + root(a2 + (1 - a2) * toward * toward)) * (facing + root(a2 + (1 - a2) * facing * facing)))
				k := 1 - vh
				k2 := k * k
				bend = k2 * k2 * k
				shine = direct * splat(min(spread * hides, 40)) // our choice: more only flickers
			}
			// What it mirrors: there is no picture of the surroundings, only sky, horizon and ground.
			mirror_y := 2 * facing * n.y - v.y
			up := clamp01(mirror_y * s.mirror_edge)
			down := clamp01(-mirror_y * s.mirror_edge)
			seen := four(frame.horizon)
			seen += (sky * splat(1.6) - seen) * splat(up)
			seen += (ground - seen) * splat(down)
			seen += (around - seen) * splat(material.roughness)
			k := 1 - min(facing, 1)
			k2 := k * k
			edge := REFLECTS + (max(1 - material.roughness, REFLECTS) - REFLECTS) * (k2 * k2 * k)
			mirrored := seen * splat(edge * (1 - material.metallic))
			// A metal has no color but that of what it mirrors, and gives that its own.
			metal, other := splat(material.metallic), splat(1 - material.metallic)
			in_dark := around * other + seen * metal
			in_light := (around + direct) * other + (seen + shine) * metal
			fresnel := (REFLECTS + (1 - REFLECTS) * bend) * material.specular * (1 - material.metallic) + 0.08 * material.metallic // even gold shines white where it is brightest
			dark, dark_glow = light_split(s, in_dark, mirrored, base)
			light, glow = light_split(s, in_light, mirrored + shine * splat(fresnel), base)
		} else {
			// Blinn-Phong, with an exponent that is a power of two
			if toward > 0 {
				h := unit(frame.to_sun + v)
				spot := max(dot3(n, h), 0)
				for _ in 0 ..< s.shine_doublings {
					spot *= spot
				}
				shine = sun * splat(spot * material.specular * s.shine_strength * min(toward * 4, 1))
			}
			dark = tone(s, around) * base
			light, glow = light_split(s, around + direct, shine, base)
		}
	}
	emission := four(material.emission)
	glow += emission
	dark_glow += emission
	if frame.fog_density > 0 {
		x := far_squared * frame.fog_density * frame.fog_density
		fog := x / (1 + x)
		clear := splat(1 - fog)
		fogged := four(frame.fog_color) * splat(fog)
		light, dark = light * clear, dark * clear
		glow, dark_glow = glow * clear + fogged, dark_glow * clear + fogged
	}
	out.lit = light_limit(light, glow)
	out.dark = light_limit(dark, dark_glow)
}

@(private)
light_limit :: #force_inline proc "contextless" (light, glow: Four) -> Light {
	most := intrinsics.simd_min(glow, ONES)
	return {
		intrinsics.simd_max(intrinsics.simd_min(light, ONES - most) * splat(LIGHT_ONE), splat(LIGHT_LEAST)),
		intrinsics.simd_max(most * splat(GLOW_ONE), splat(GLOW_LEAST)),
	}
}

// Light that the color of a thing is multiplied with, and light that comes on top. The root of a sum is less than the sum
// of roots, so the second part is what it adds to the first, taking the texture for white.
@(private)
light_split :: #force_inline proc "contextless" (s: ^Soft, colored, white, base: Four) -> (light, glow: Four) {
	without := colored * base * base
	return tone(s, colored) * base, tone(s, without + white) - tone(s, without)
}

@(private)
REFLECTS :: 0.04 // of the light, by all that is no metal. glTF 2.0, 3.9.2

/*
From light, which has no upper limit, to what the screen shows. A light of 4 is as bright as it gets. Our choice, as is the
curve: what is bright gets closer together. Each point needs it 18 times, with a division and a root, so it is a table by
the exponent and the first bits of the number. The error is at most a fourth of a step of the screen.
*/
@(private)
tone :: #force_inline proc "contextless" (s: ^Soft, x: Four) -> Four {
	at := transmute([4]i32)(intrinsics.simd_clamp(transmute(Lane)x, splat_lane(TONE_LOW), splat_lane(TONE_HIGH)) - splat_lane(TONE_LOW))
	#no_bounds_check {
		return {s.tones[at.x >> TONE_SHIFT], s.tones[at.y >> TONE_SHIFT], s.tones[at.z >> TONE_SHIFT], 0}
	}
}

@(private)
TONE_SHIFT :: 23 - 7 // our choice: as many bits behind the exponent
@(private)
TONE_LOW :: (127 - 16) << 23 // 2^-16, as an f32 is stored
@(private)
TONE_HIGH :: (127 + 2) << 23 // 4
@(private)
TONES :: (TONE_HIGH - TONE_LOW) >> TONE_SHIFT + 1

@(private)
splat_lane :: #force_inline proc "contextless" (x: i32) -> Lane {
	return {x, x, x, x}
}

@(private)
tones_make :: proc "contextless" (s: ^Soft) {
	for &shown, i in s.tones {
		x := transmute(f32)u32(TONE_LOW + i << TONE_SHIFT + 1 << (TONE_SHIFT - 1)) // the middle of what has this number
		shown = min(root(x / (x * 0.75 + 1)), 1)
	}
}

// What is the same for all points of a draw
@(private)
material_ready :: proc "contextless" (s: ^Soft) {
	m := &s.material
	m.roughness = clamp(m.roughness, 0.05, 1) // smoother than that, the sun is smaller than a pixel
	m.metallic = clamp01(m.metallic)
	s.base = {m.color.x, m.color.y, m.color.z, 1}
	a := m.roughness * m.roughness
	s.alpha_squared = a * a
	s.mirror_edge = 1.5 + 6 * (1 - m.roughness)
	s.shine_doublings = clamp(int(8 - 7 * m.roughness), 1, 8)
	s.shine_strength = 0.15 + 0.85 * (1 - m.roughness) * (1 - m.roughness)
	s.alpha = u32(clamp01(m.color.w) * 256)
	s.alpha_edge = u32(clamp01(m.alpha_edge) * 256)
}
