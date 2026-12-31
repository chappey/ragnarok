#+vet !unused-procedures
package draw

/*
Mixing colors by their light. The numbers of a color are not in proportion to its light, so a half of
one over another has to be worked out in light, or thin strokes come out too dark.
*/

// The light of each number, up to 65535. [spec:png-3#11.3.2.5] names the curve of sRGB, and
// https://www.w3.org/TR/css-color-4/#color-conversion-code has it.
@(private, rodata)
g_light := [256]u16{
	0, 20, 40, 60, 80, 99, 119, 139, 159, 179, 199, 219,
	241, 264, 288, 313, 340, 367, 396, 427, 458, 491, 526, 562,
	599, 637, 677, 718, 761, 805, 851, 898, 947, 997, 1048, 1101,
	1156, 1212, 1270, 1330, 1391, 1453, 1517, 1583, 1651, 1720, 1790, 1863,
	1937, 2013, 2090, 2170, 2250, 2333, 2418, 2504, 2592, 2681, 2773, 2866,
	2961, 3058, 3157, 3258, 3360, 3464, 3570, 3678, 3788, 3900, 4014, 4129,
	4247, 4366, 4488, 4611, 4736, 4864, 4993, 5124, 5257, 5392, 5530, 5669,
	5810, 5953, 6099, 6246, 6395, 6547, 6700, 6856, 7014, 7174, 7335, 7500,
	7666, 7834, 8004, 8177, 8352, 8528, 8708, 8889, 9072, 9258, 9445, 9635,
	9828, 10022, 10219, 10417, 10619, 10822, 11028, 11235, 11446, 11658, 11873, 12090,
	12309, 12530, 12754, 12980, 13209, 13440, 13673, 13909, 14146, 14387, 14629, 14874,
	15122, 15371, 15623, 15878, 16135, 16394, 16656, 16920, 17187, 17456, 17727, 18001,
	18277, 18556, 18837, 19121, 19407, 19696, 19987, 20281, 20577, 20876, 21177, 21481,
	21787, 22096, 22407, 22721, 23038, 23357, 23678, 24002, 24329, 24658, 24990, 25325,
	25662, 26001, 26344, 26688, 27036, 27386, 27739, 28094, 28452, 28813, 29176, 29542,
	29911, 30282, 30656, 31033, 31412, 31794, 32179, 32567, 32957, 33350, 33745, 34143,
	34544, 34948, 35355, 35764, 36176, 36591, 37008, 37429, 37852, 38278, 38706, 39138,
	39572, 40009, 40449, 40891, 41337, 41785, 42236, 42690, 43147, 43606, 44069, 44534,
	45002, 45473, 45947, 46423, 46903, 47385, 47871, 48359, 48850, 49344, 49841, 50341,
	50844, 51349, 51858, 52369, 52884, 53401, 53921, 54445, 54971, 55500, 56032, 56567,
	57105, 57646, 58190, 58737, 59287, 59840, 60396, 60955, 61517, 62082, 62650, 63221,
	63795, 64372, 64952, 65535,
}

// From light back to the nearest number. The curve is so steep that no 16 lights in a row have more than two numbers, so a
// table says the lower one of them, and one comparison the rest.
@(private)
g_numbers: struct {
	of:   [1 << 12]u8, // by the light without its last 4 bits: the number of the first of them
	next: [256]u32, // for each number: the light from which on it is the one after it. The last is never 0 once it is made
}

@(private)
numbers_make :: proc "contextless" () {
	for i in 0 ..< 255 {
		g_numbers.next[i] = (u32(g_light[i]) + u32(g_light[i + 1]) + 1) / 2
	}
	g_numbers.next[255] = 1 << 16
	number := 0
	for &of, i in g_numbers.of {
		for u32(i) << 4 >= g_numbers.next[number] {
			number += 1
		}
		of = u8(number)
	}
}

@(private)
light_mix :: #force_inline proc "contextless" (a, b, part: u32) -> u32 {
	light := (u32(g_light[a & 0xFF]) * (255 - part) + u32(g_light[b & 0xFF]) * part + 127) / 255
	number := u32(g_numbers.of[light >> 4])
	return number + (1 if light >= g_numbers.next[number] else 0)
}

// The light of a number, up to 65535.
light_of :: #force_inline proc "contextless" (number: u8) -> u32 {
	return u32(g_light[number])
}

// The nearest number to a light, which is 65535 at most.
number_of :: proc "contextless" (light: u32) -> u8 {
	if g_numbers.next[255] == 0 {
		numbers_make()
	}
	number := g_numbers.of[light >> 4]
	return number + (1 if light >= g_numbers.next[number] else 0)
}

// `part` of 255 of `b` over `a`.
blend :: proc "contextless" (a, b, part: u32) -> u32 {
	if part == 0 || part >= 255 {
		return b if part != 0 else a
	}
	if (a ~ b) & 0xFFFFFF == 0 {
		return a & 0xFFFFFF
	}
	if g_numbers.next[255] == 0 {
		numbers_make()
	}
	return light_mix(a, b, part) | light_mix(a >> 8, b >> 8, part) << 8 | light_mix(a >> 16, b >> 16, part) << 16
}
