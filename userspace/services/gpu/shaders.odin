package gpu_service

import "lib:draw/gpu"

/*
All shaders that there are, in the assembly of TGSI: https://docs.mesa3d.org/gallium/tgsi.html. No program can bring one, as
what the card is told ends in a compiler on the computer that runs this machine. [doc:security#3] (3.40)

They do for each pixel what shade.odin in lib:draw/gpu does at the corners of blocks, with the same formulas and in the same
order, so that both backends make the same picture. A shader is put together from parts, and the parts agree on this:

  TEMP[0]   where it is in the world       TEMP[4]   to the eye, and in w the square of how far
  TEMP[1]   the normal, of any length      TEMP[5]   the normal, of length 1 and on the side that is seen
  TEMP[2]   the color of the vertex        TEMP[20]  what a texel is multiplied with, once all is done
  TEMP[3]   x: how much of the sun gets there        TEMP[21]  what comes on top
*/

Constant :: enum {
	Clip_0, Clip_1, Clip_2, Clip_3, // rows, from the model to the picture
	World_0, World_1, World_2, // from the model to the world
	Normal_0, Normal_1, Normal_2, // the same for normals. The first has in w how far above a surface the sun is asked
	Sun_0, Sun_1, Sun_2, // from the world to the picture of the sun, from 0 to 1
	Eye, // w: the square of the density of fog
	To_Sun, // w: 1 if there are shadows
	Sun,
	Sky,
	Ground,
	Horizon,
	Fog,
	Base, // the color of the material, and how opaque it is
	Emission, // w: the least alpha of a texel
	Surface, // metallic, roughness, specular, and the fourth power of the roughness
	Shine, // how sharp what it mirrors is; the strength of a highlight; how much more it mirrors at its edge; how much light it throws back
	More, // -, the exponent of a highlight, -1 if both sides are seen or else 1, the least that a metal throws back
}
CONSTANT_WORDS :: len(Constant) * 4

@(private="file") CLIP_0 :: "CONST[0]"
@(private="file") CLIP_1 :: "CONST[1]"
@(private="file") CLIP_2 :: "CONST[2]"
@(private="file") CLIP_3 :: "CONST[3]"
@(private="file") WORLD_0 :: "CONST[4]"
@(private="file") WORLD_1 :: "CONST[5]"
@(private="file") WORLD_2 :: "CONST[6]"
@(private="file") NORMAL_0 :: "CONST[7]"
@(private="file") NORMAL_1 :: "CONST[8]"
@(private="file") NORMAL_2 :: "CONST[9]"
@(private="file") SUN_0 :: "CONST[10]"
@(private="file") SUN_1 :: "CONST[11]"
@(private="file") SUN_2 :: "CONST[12]"
@(private="file") EYE :: "CONST[13]"
@(private="file") TO_SUN :: "CONST[14]"
@(private="file") SUN :: "CONST[15]"
@(private="file") SKY :: "CONST[16]"
@(private="file") GROUND :: "CONST[17]"
@(private="file") HORIZON :: "CONST[18]"
@(private="file") FOG :: "CONST[19]"
@(private="file") BASE :: "CONST[20]"
@(private="file") EMISSION :: "CONST[21]"
@(private="file") SURFACE :: "CONST[22]"
@(private="file") SHINE :: "CONST[23]"
@(private="file") MORE :: "CONST[24]"
#assert(int(Constant.More) == 24 && int(Constant.Eye) == 13 && int(Constant.Base) == 20)

@(private="file") NUMBERS :: `DCL CONST[0..24]
DCL TEMP[0..24]
IMM[0] FLT32 { 0.0, 1.0, 0.5, 2.0}
IMM[1] FLT32 { 0.75, 0.04, 0.96, 40.0}
IMM[2] FLT32 { 0.000000000001, 0.001, 1.6, 4.0}
IMM[3] FLT32 { 0.99999, 0.15, -1.0, 0.0000152587890625}
`
@(private="file") ZERO :: "IMM[0].xxxx"
@(private="file") ONE :: "IMM[0].yyyy"
@(private="file") HALF :: "IMM[0].zzzz"

// -- Parts --

@(private="file") VERTEX_PLACE :: "DP4 OUT[0].x, " + CLIP_0 + ", IN[0]\nDP4 OUT[0].y, " + CLIP_1 + ", IN[0]\nDP4 OUT[0].z, " + CLIP_2 + ", IN[0]\nDP4 OUT[0].w, " + CLIP_3 + ", IN[0]\n"

@(private="file") VERTEX_WORLD :: "DP4 TEMP[0].x, " + WORLD_0 + ", IN[0]\nDP4 TEMP[0].y, " + WORLD_1 + ", IN[0]\nDP4 TEMP[0].z, " + WORLD_2 + ", IN[0]\nMOV TEMP[0].w, " + ONE + `
DP3 TEMP[1].x, ` + NORMAL_0 + ", IN[1]\nDP3 TEMP[1].y, " + NORMAL_1 + ", IN[1]\nDP3 TEMP[1].z, " + NORMAL_2 + `, IN[1]
MOV TEMP[1].w, ` + ZERO + `
MOV TEMP[2], IN[3]
MOV OUT[1], TEMP[0]
MOV OUT[2], TEMP[1]
MOV OUT[3], IN[2]
MOV OUT[4], TEMP[2]
DP3 TEMP[13].x, TEMP[1], TEMP[1]
MAX TEMP[13].x, TEMP[13].xxxx, IMM[2].xxxx
RSQ TEMP[13].x, TEMP[13].xxxx
MUL TEMP[13].x, TEMP[13].xxxx, ` + NORMAL_0 + `.wwww
MAD TEMP[14].xyz, TEMP[1], TEMP[13].xxxx, TEMP[0]
MOV TEMP[14].w, ` + ONE + `
DP4 OUT[5].x, ` + SUN_0 + ", TEMP[14]\nDP4 OUT[5].y, " + SUN_1 + ", TEMP[14]\nDP4 OUT[5].z, " + SUN_2 + ", TEMP[14]\nMOV OUT[5].w, " + ONE + "\n"

@(private="file") VERTEX_BEGIN :: `VERT
DCL IN[0]
DCL IN[1]
DCL IN[2]
DCL IN[3]
DCL OUT[0], POSITION
DCL OUT[1], GENERIC[0]
DCL OUT[2], GENERIC[1]
DCL OUT[3], GENERIC[2]
DCL OUT[4], GENERIC[3]
DCL OUT[5], GENERIC[4]
`

// The light of Gouraud, which a vertex has twice: with the sun, and in the shadow
@(private="file") VERTEX_LIGHTS :: `DCL OUT[6], GENERIC[5]
DCL OUT[7], GENERIC[6]
DCL OUT[8], GENERIC[7]
DCL OUT[9], GENERIC[8]
`

@(private="file") FRAGMENT_BEGIN :: `FRAG
DCL IN[0], GENERIC[0], PERSPECTIVE
DCL IN[1], GENERIC[1], PERSPECTIVE
DCL IN[2], GENERIC[2], PERSPECTIVE
DCL IN[3], GENERIC[3], PERSPECTIVE
DCL IN[4], GENERIC[4], PERSPECTIVE
`
@(private="file") FRAGMENT_LIGHTS :: `DCL IN[5], GENERIC[5], PERSPECTIVE
DCL IN[6], GENERIC[6], PERSPECTIVE
DCL IN[7], GENERIC[7], PERSPECTIVE
DCL IN[8], GENERIC[8], PERSPECTIVE
`
@(private="file") FRAGMENT_LOOKS :: `DCL OUT[0], COLOR
DCL SAMP[0]
DCL SAMP[1]
DCL SVIEW[0], 2D, FLOAT
DCL SVIEW[1], SHADOW2D, FLOAT
`

// The texel, which can end the pixel, and how much of the sun gets there. Outside of the picture of the sun that is all of it.
@(private="file") FRAGMENT_TEXEL :: `MOV TEMP[0], IN[0]
MOV TEMP[1], IN[1]
MOV TEMP[2], IN[3]
TEX TEMP[12], IN[2], SAMP[0], 2D
ADD TEMP[13].x, TEMP[12].wwww, -` + EMISSION + `.wwww
KILL_IF TEMP[13].xxxx
MOV TEMP[14].xy, IN[4]
MIN TEMP[14].z, IN[4].zzzz, IMM[3].xxxx
MOV TEMP[14].w, ` + ONE + `
TEX TEMP[3], TEMP[14], SAMP[1], SHADOW2D
ADD TEMP[13].xy, ` + ONE + `, -IN[4]
MIN TEMP[13].x, TEMP[13].xxxx, TEMP[13].yyyy
MIN TEMP[13].y, IN[4].xxxx, IN[4].yyyy
MIN TEMP[13].x, TEMP[13].xxxx, TEMP[13].yyyy
CMP TEMP[3].x, TEMP[13].xxxx, ` + ONE + `, TEMP[3].xxxx
LRP TEMP[3].x, ` + TO_SUN + ".wwww, TEMP[3].xxxx, " + ONE + "\n"

@(private="file") FRAGMENT_END :: `MAD_SAT TEMP[22].xyz, TEMP[12], TEMP[20], TEMP[21]
MUL TEMP[22].w, TEMP[12].wwww, TEMP[2].wwww
MUL_SAT TEMP[22].w, TEMP[22].wwww, ` + BASE + `.wwww
MOV OUT[0], TEMP[22]
END
`

// A normal from how the place changes from pixel to pixel, on the side of the eye
@(private="file") FACE_NORMAL :: `DDX TEMP[13], TEMP[0]
DDY TEMP[14], TEMP[0]
MUL TEMP[1].xyz, TEMP[13].yzxx, TEMP[14].zxyy
MAD TEMP[1].xyz, -TEMP[13].zxyy, TEMP[14].yzxx, TEMP[1]
ADD TEMP[13].xyz, ` + EYE + `, -TEMP[0]
DP3 TEMP[13].x, TEMP[1], TEMP[13]
CMP TEMP[13].x, TEMP[13].xxxx, IMM[3].zzzz, ` + ONE + `
MUL TEMP[1].xyz, TEMP[1], TEMP[13].xxxx
MUL TEMP[1].xyz, TEMP[1], IMM[4].xxxx
`

@(private="file") FAR :: "ADD TEMP[4].xyz, " + EYE + ", -TEMP[0]\nDP3 TEMP[4].w, TEMP[4], TEMP[4]\n"

@(private="file") UNIT_NORMAL :: `DP3 TEMP[13].x, TEMP[1], TEMP[1]
MAX TEMP[13].x, TEMP[13].xxxx, IMM[2].xxxx
RSQ TEMP[13].x, TEMP[13].xxxx
MUL TEMP[5].xyz, TEMP[1], TEMP[13].xxxx
`

/*
What all models of light begin with. After it: TEMP[6] to the eye, of length 1; TEMP[7].x how much it faces the eye, .y the
sun, .z what is between them; TEMP[9] light from everywhere; TEMP[10] that of the sun; TEMP[11] what is between the eye and
the sun; TEMP[15] the color of the thing.
*/
@(private="file") LIGHT_BEGIN :: FAR + UNIT_NORMAL + `MAX TEMP[13].x, TEMP[4].wwww, IMM[2].xxxx
RSQ TEMP[13].x, TEMP[13].xxxx
MUL TEMP[6].xyz, TEMP[4], TEMP[13].xxxx
DP3 TEMP[7].x, TEMP[5], TEMP[6]
CMP TEMP[13].x, TEMP[7].xxxx, ` + MORE + `.zzzz, ` + ONE + `
MUL TEMP[5].xyz, TEMP[5], TEMP[13].xxxx
MUL TEMP[7].x, TEMP[7].xxxx, TEMP[13].xxxx
MAX TEMP[7].x, TEMP[7].xxxx, IMM[2].yyyy
MAD TEMP[13].x, TEMP[5].yyyy, ` + HALF + ", " + HALF + `
LRP TEMP[9].xyz, TEMP[13].xxxx, ` + SKY + ", " + GROUND + `
DP3 TEMP[7].y, TEMP[5], ` + TO_SUN + `
MAX TEMP[7].y, TEMP[7].yyyy, ` + ZERO + `
MUL TEMP[13].x, TEMP[7].yyyy, TEMP[3].xxxx
MUL TEMP[10].xyz, ` + SUN + `, TEMP[13].xxxx
ADD TEMP[11].xyz, ` + TO_SUN + `, TEMP[6]
DP3 TEMP[13].x, TEMP[11], TEMP[11]
MAX TEMP[13].x, TEMP[13].xxxx, IMM[2].xxxx
RSQ TEMP[13].x, TEMP[13].xxxx
MUL TEMP[11].xyz, TEMP[11], TEMP[13].xxxx
DP3 TEMP[7].z, TEMP[5], TEMP[11]
MAX TEMP[7].z, TEMP[7].zzzz, ` + ZERO + `
MUL TEMP[15].xyz, ` + BASE + ", TEMP[2]\n"

// Leaves in TEMP[16] the light that the color is multiplied with, and in TEMP[17] what comes on top.
@(private="file") LIGHT_PHONG :: `POW TEMP[13].x, TEMP[7].zzzz, ` + MORE + `.yyyy
MUL TEMP[13].x, TEMP[13].xxxx, ` + SURFACE + `.zzzz
MUL TEMP[13].x, TEMP[13].xxxx, ` + SHINE + `.yyyy
MUL TEMP[13].y, TEMP[7].yyyy, IMM[2].wwww
MIN TEMP[13].y, TEMP[13].yyyy, ` + ONE + `
MUL TEMP[13].x, TEMP[13].xxxx, TEMP[13].yyyy
MUL TEMP[13].x, TEMP[13].xxxx, TEMP[3].xxxx
MUL TEMP[17].xyz, ` + SUN + `, TEMP[13].xxxx
ADD TEMP[16].xyz, TEMP[9], TEMP[10]
`

// glTF 2.0, B.3.5: https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#appendix-b-brdf-implementation
@(private="file") LIGHT_PBR :: `MUL TEMP[13].x, TEMP[7].zzzz, TEMP[7].zzzz
ADD TEMP[13].y, ` + SURFACE + ".wwww, -" + ONE + `
MAD TEMP[13].x, TEMP[13].xxxx, TEMP[13].yyyy, ` + ONE + `
MUL TEMP[13].x, TEMP[13].xxxx, TEMP[13].xxxx
RCP TEMP[13].x, TEMP[13].xxxx
MUL TEMP[13].x, TEMP[13].xxxx, ` + SURFACE + `.wwww
ADD TEMP[14].x, ` + ONE + ", -" + SURFACE + `.wwww
MUL TEMP[14].y, TEMP[7].yyyy, TEMP[7].yyyy
MAD TEMP[14].y, TEMP[14].xxxx, TEMP[14].yyyy, ` + SURFACE + `.wwww
SQRT TEMP[14].y, TEMP[14].yyyy
ADD TEMP[14].y, TEMP[14].yyyy, TEMP[7].yyyy
MUL TEMP[14].z, TEMP[7].xxxx, TEMP[7].xxxx
MAD TEMP[14].z, TEMP[14].xxxx, TEMP[14].zzzz, ` + SURFACE + `.wwww
SQRT TEMP[14].z, TEMP[14].zzzz
ADD TEMP[14].z, TEMP[14].zzzz, TEMP[7].xxxx
MUL TEMP[14].y, TEMP[14].yyyy, TEMP[14].zzzz
RCP TEMP[14].y, TEMP[14].yyyy
MUL TEMP[13].x, TEMP[13].xxxx, TEMP[14].yyyy
MIN TEMP[13].x, TEMP[13].xxxx, IMM[1].wwww
MUL TEMP[17].xyz, TEMP[10], TEMP[13].xxxx
DP3_SAT TEMP[14].x, TEMP[6], TEMP[11]
ADD TEMP[14].x, ` + ONE + `, -TEMP[14].xxxx
MUL TEMP[14].y, TEMP[14].xxxx, TEMP[14].xxxx
MUL TEMP[14].y, TEMP[14].yyyy, TEMP[14].yyyy
MUL TEMP[7].w, TEMP[14].xxxx, TEMP[14].yyyy
MUL TEMP[14].x, TEMP[7].xxxx, TEMP[5].yyyy
MAD TEMP[14].x, TEMP[14].xxxx, IMM[0].wwww, -TEMP[6].yyyy
MUL_SAT TEMP[14].y, TEMP[14].xxxx, ` + SHINE + `.xxxx
MUL_SAT TEMP[14].z, -TEMP[14].xxxx, ` + SHINE + `.xxxx
MUL TEMP[16].xyz, ` + SKY + `, IMM[2].zzzz
LRP TEMP[16].xyz, TEMP[14].yyyy, TEMP[16], ` + HORIZON + `
LRP TEMP[16].xyz, TEMP[14].zzzz, ` + GROUND + `, TEMP[16]
LRP TEMP[16].xyz, ` + SURFACE + `.yyyy, TEMP[9], TEMP[16]
MIN TEMP[14].x, TEMP[7].xxxx, ` + ONE + `
ADD TEMP[14].x, ` + ONE + `, -TEMP[14].xxxx
MUL TEMP[14].y, TEMP[14].xxxx, TEMP[14].xxxx
MUL TEMP[14].y, TEMP[14].yyyy, TEMP[14].yyyy
MUL TEMP[14].x, TEMP[14].xxxx, TEMP[14].yyyy
MAD TEMP[14].x, TEMP[14].xxxx, ` + SHINE + `.zzzz, IMM[1].yyyy
ADD TEMP[14].y, ` + ONE + ", -" + SURFACE + `.xxxx
MUL TEMP[14].x, TEMP[14].xxxx, TEMP[14].yyyy
MUL TEMP[18].xyz, TEMP[16], TEMP[14].xxxx
ADD TEMP[19].xyz, TEMP[9], TEMP[10]
ADD TEMP[16].xyz, TEMP[16], TEMP[17]
LRP TEMP[16].xyz, ` + SURFACE + `.xxxx, TEMP[16], TEMP[19]
MAD TEMP[14].x, TEMP[7].wwww, IMM[1].zzzz, IMM[1].yyyy
MAD TEMP[14].x, TEMP[14].xxxx, ` + SHINE + ".wwww, " + MORE + `.wwww
MAD TEMP[17].xyz, TEMP[17], TEMP[14].xxxx, TEMP[18]
`

// light_split of shade.odin
@(private="file") LIGHT_SPLIT_BEGIN :: "MUL TEMP[18].xyz, TEMP[16], TEMP[15]\nMUL TEMP[18].xyz, TEMP[18], TEMP[15]\nADD TEMP[19].xyz, TEMP[18], TEMP[17]\n"
@(private="file") LIGHT_SPLIT_END :: "MUL TEMP[20].xyz, TEMP[16], TEMP[15]\nADD TEMP[21].xyz, TEMP[19], -TEMP[18]\n"

@(private="file") LIGHT_END :: "ADD TEMP[21].xyz, TEMP[21], " + EMISSION + `
MUL TEMP[13].x, TEMP[4].wwww, ` + EYE + `.wwww
ADD TEMP[13].y, TEMP[13].xxxx, ` + ONE + `
RCP TEMP[13].y, TEMP[13].yyyy
MUL TEMP[13].x, TEMP[13].xxxx, TEMP[13].yyyy
ADD TEMP[13].y, ` + ONE + `, -TEMP[13].xxxx
MUL TEMP[20].xyz, TEMP[20], TEMP[13].yyyy
MUL TEMP[21].xyz, TEMP[21], TEMP[13].yyyy
MAD TEMP[21].xyz, ` + FOG + `, TEMP[13].xxxx, TEMP[21]
MIN TEMP[21].xyz, TEMP[21], ` + ONE + `
ADD TEMP[13].xyz, ` + ONE + `, -TEMP[21]
MIN TEMP[20].xyz, TEMP[20], TEMP[13]
`

// -- Whole shaders --

Text :: struct {
	bytes: []u8,
	count: int,
	full:  bool,
}

SHADER_BYTES_MOST :: 12 << 10 // our choice: the longest has some 8 KiB

Vertex_Shader :: enum u32 {
	Usual,
	Gouraud, // the light is made here
	Place, // only where a vertex is
	Rows, // the vertices are in the picture already
}

Fragment_Shader :: enum u32 {
	Blinn_Phong,
	Flat,
	Gouraud,
	Metallic_Roughness,
	Unlit,
	Normals,
	Depth,
	Nothing, // only depth
	Rows, // a color for each row
}

vertex_of :: proc "contextless" (shading: gpu.Shading) -> Vertex_Shader {
	#partial switch shading {
	case .Gouraud:     return .Gouraud
	case .Shadow_Pass: return .Place
	}
	return .Usual
}

fragment_of :: proc "contextless" (shading: gpu.Shading) -> Fragment_Shader {
	switch shading {
	case .Blinn_Phong:        return .Blinn_Phong
	case .Flat:               return .Flat
	case .Gouraud:            return .Gouraud
	case .Metallic_Roughness: return .Metallic_Roughness
	case .Unlit:              return .Unlit
	case .Normals:            return .Normals
	case .Depth:              return .Depth
	case .Shadow_Pass:        return .Nothing
	}
	return .Nothing
}

vertex_text :: proc "contextless" (t: ^Text, shader: Vertex_Shader) {
	switch shader {
	case .Usual:
		say(t, VERTEX_BEGIN, NUMBERS, VERTEX_PLACE, VERTEX_WORLD, "END\n")
	case .Gouraud:
		say(t, VERTEX_BEGIN, VERTEX_LIGHTS, NUMBERS, VERTEX_PLACE, VERTEX_WORLD)
		say(t, "MOV TEMP[3].x, ", ONE, "\n")
		light_text(t, .Blinn_Phong)
		say(t, "MOV OUT[6], TEMP[20]\nMOV OUT[7], TEMP[21]\nMOV TEMP[3].x, ", ZERO, "\n")
		light_text(t, .Blinn_Phong)
		say(t, "MOV OUT[8], TEMP[20]\nMOV OUT[9], TEMP[21]\nEND\n")
	case .Place:
		say(t, "VERT\nDCL IN[0]\nDCL OUT[0], POSITION\nDCL CONST[0..24]\n", VERTEX_PLACE, "END\n")
	case .Rows:
		say(t, "VERT\nDCL IN[0]\nDCL IN[1]\nDCL IN[2]\nDCL IN[3]\nDCL OUT[0], POSITION\nDCL OUT[1], GENERIC[0]\nDCL CONST[0]\nMOV OUT[0], IN[0]\nMUL OUT[1], IN[2], CONST[0].xyzz\nEND\n")
	}
}

fragment_text :: proc "contextless" (t: ^Text, shader: Fragment_Shader) {
	switch shader {
	case .Nothing:
		say(t, "FRAG\nEND\n")
	case .Rows:
		say(t, "FRAG\nDCL IN[0], GENERIC[0], PERSPECTIVE\nDCL OUT[0], COLOR\nDCL SAMP[0]\nDCL SVIEW[0], 2D, FLOAT\nDCL TEMP[0]\nTEX TEMP[0], IN[0], SAMP[0], 2D\nMOV OUT[0], TEMP[0]\nEND\n")
	case .Gouraud:
		say(t, FRAGMENT_BEGIN, FRAGMENT_LIGHTS, FRAGMENT_LOOKS, NUMBERS, FRAGMENT_TEXEL)
		say(t, "LRP TEMP[20].xyz, TEMP[3].xxxx, IN[5], IN[7]\nLRP TEMP[21].xyz, TEMP[3].xxxx, IN[6], IN[8]\n", FRAGMENT_END)
	case .Flat:
		// What it is multiplied with keeps UNIT_NORMAL from taking the one of a small and near thing for none.
		say(t, FRAGMENT_BEGIN, FRAGMENT_LOOKS, NUMBERS, "IMM[4] FLT32 { 1024.0, 0.0, 0.0, 0.0}\n", FRAGMENT_TEXEL, FACE_NORMAL)
		light_text(t, shader)
		say(t, FRAGMENT_END)
	case .Blinn_Phong, .Metallic_Roughness, .Unlit, .Normals, .Depth:
		say(t, FRAGMENT_BEGIN, FRAGMENT_LOOKS, NUMBERS, FRAGMENT_TEXEL)
		light_text(t, shader)
		say(t, FRAGMENT_END)
	}
}

// From TEMP[0] to TEMP[3], to TEMP[20] and TEMP[21]
@(private="file")
light_text :: proc "contextless" (t: ^Text, shader: Fragment_Shader) {
	#partial switch shader {
	case .Normals:
		say(t, UNIT_NORMAL, "MOV TEMP[20].xyz, ", ZERO, "\nMAD TEMP[21].xyz, TEMP[5], ", HALF, ", ", HALF, "\n")
		return
	case .Depth:
		say(t, FAR, "SQRT TEMP[13].x, TEMP[4].wwww\nMAD TEMP[13].x, TEMP[13].xxxx, IMM[3].yyyy, ", ONE, "\nRCP TEMP[13].x, TEMP[13].xxxx\nMOV TEMP[20].xyz, ", ZERO, "\nMOV TEMP[21].xyz, TEMP[13].xxxx\n")
		return
	case .Unlit:
		say(t, FAR, "MUL TEMP[20].xyz, ", BASE, ", TEMP[2]\nMOV TEMP[21].xyz, ", ZERO, "\n")
	case:
		say(t, LIGHT_BEGIN, LIGHT_PBR if shader == .Metallic_Roughness else LIGHT_PHONG, LIGHT_SPLIT_BEGIN)
		for register in ([3]string{"TEMP[16]", "TEMP[18]", "TEMP[19]"}) {
			tone_text(t, register)
		}
		say(t, LIGHT_SPLIT_END)
	}
	say(t, LIGHT_END)
}

// `tone` of shade.odin: the root of x / (0.75 x + 1), and at most 1
@(private="file")
tone_text :: proc "contextless" (t: ^Text, register: string) {
	say(t, "MAX ", register, ".xyz, ", register, ", IMM[3].wwww\nMAD TEMP[13].xyz, ", register, ", IMM[1].xxxx, ", ONE, "\n")
	for part in ([3]string{"x", "y", "z"}) {
		say(t, "RCP TEMP[13].", part, ", TEMP[13].", part, part, part, part, "\n")
	}
	say(t, "MUL TEMP[13].xyz, TEMP[13], ", register, "\n")
	for part in ([3]string{"x", "y", "z"}) {
		say(t, "SQRT ", register, ".", part, ", TEMP[13].", part, part, part, part, "\n")
	}
	say(t, "MIN ", register, ".xyz, ", register, ", ", ONE, "\n")
}

say :: proc "contextless" (t: ^Text, parts: ..string) {
	for part in parts {
		if copy(t.bytes[t.count:], part) < len(part) {
			t.full = true
			return
		}
		t.count += len(part)
	}
}
