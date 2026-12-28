#+vet !unused-procedures
package lib_math

import "base:intrinsics"

// A pseudorandom generator for games. Never use it for secrets: one output reveals all later ones. The same seed always
// gives the same numbers, and any seed will do: `r := Random{seed}`.
Random :: struct {
	state: u64,
}

// All 64 bits. SplitMix64, as in https://prng.di.unimi.it/splitmix64.c
random_next :: proc "contextless" (r: ^Random) -> u64 {
	r.state += 0x9e3779b97f4a7c15
	return mix(r.state)
}

@(private)
mix :: proc "contextless" (x: u64) -> u64 {
	z := (x ~ x >> 30) * 0xbf58476d1ce4e5b9
	z = (z ~ z >> 27) * 0x94d049bb133111eb
	return z ~ z >> 31
}

// A number in `low ..< high`. Lemire, Fast random integer generation in an interval, https://arxiv.org/abs/1805.10941,
// without the rejection step: the result is slightly biased, by less than 1 in 2^32 for ranges below 2^32.
random_int :: proc "contextless" (r: ^Random, low, high: int) -> int {
	if high <= low {
		return low
	}
	return low + int(u128(random_next(r)) * u128(u64(high - low)) >> 64)
}

// From 0 up to 1, but not 1 itself
random_unit :: proc "contextless" (r: ^Random) -> f32 {
	return f32(random_next(r) >> 40) / (1 << 24)
}

random_float :: proc "contextless" (r: ^Random, low, high: f32) -> f32 {
	return lerp(low, high, random_unit(r))
}

// True with this probability, from 0 to 1
random_chance :: proc "contextless" (r: ^Random, chance: f32) -> bool {
	return random_unit(r) < chance
}

// Normal distribution, by the Box-Muller transform
random_normal :: proc "contextless" (r: ^Random, mean, deviation: f32) -> f32 {
	size := sqrt(-2 * log(1 - random_unit(r)))
	return mean + deviation * size * cos(TAU * random_unit(r))
}

// A vector of length 1, uniformly distributed over all directions
random_direction_2 :: proc "contextless" (r: ^Random) -> Vector2 {
	return from_angle(TAU * random_unit(r))
}

// As random_direction_2. PBR A.5.2: https://pbr-book.org/4ed
random_direction_3 :: proc "contextless" (r: ^Random) -> Vector3 {
	z := random_float(r, -1, 1)
	flat := random_direction_2(r) * sqrt(1 - z * z)
	return {flat.x, flat.y, z}
}

// One of them, or nil if there are none
random_pick :: proc "contextless" (r: ^Random, items: []$T) -> ^T {
	return &items[random_int(r, 0, len(items))] if len(items) > 0 else nil
}

// The Fisher-Yates shuffle
random_shuffle :: proc "contextless" (r: ^Random, items: []$T) {
	for i := len(items) - 1; i > 0; i -= 1 {
		other := random_int(r, 0, i + 1)
		items[i], items[other] = items[other], items[i]
	}
}

// -- Perlin noise: a smooth function of a point, from about -1 to 1. It is 0 wherever all coordinates are whole numbers. --

noise :: proc {
	noise_2,
	noise_3,
}

noise_2 :: proc "contextless" (p: Vector2, seed: u64 = 0) -> f32 {
	return noise_3({p.x, p.y, 0}, seed)
}

// Perlin 2002, Improving noise, with a hash in place of the permutation table: so it does not repeat, and takes a seed.
noise_3 :: proc "contextless" (p: Vector3, seed: u64 = 0) -> f32 {
	corner := floor(p)
	inside := p - corner
	cell := [3]i64{i64(corner.x), i64(corner.y), i64(corner.z)}

	// The gradient of a corner of the cell points to one of the 12 edges of a cube. Returns its dot product with `from`.
	slope :: proc "contextless" (seed: u64, cell: [3]i64, from: Vector3) -> f32 {
		hash := mix(seed + u64(cell.x) * 0x9e3779b97f4a7c15)
		hash = mix(hash + u64(cell.y) * 0x9e3779b97f4a7c15)
		hash = mix(hash + u64(cell.z) * 0x9e3779b97f4a7c15)
		a := -1 if hash & 1 != 0 else f32(1)
		b := -1 if hash & 2 != 0 else f32(1)
		switch hash >> 2 % 3 {
		case 0: return a * from.x + b * from.y
		case 1: return a * from.x + b * from.z
		}
		return a * from.y + b * from.z
	}
	t := inside * inside * inside * (inside * (inside * 6 - 15) + 10)
	planes: [2]f32
	for &plane, z in planes {
		rows: [2]f32
		for &row, y in rows {
			left := slope(seed, cell + {0, i64(y), i64(z)}, inside - {0, f32(y), f32(z)})
			right := slope(seed, cell + {1, i64(y), i64(z)}, inside - {1, f32(y), f32(z)})
			row = lerp(left, right, t.x)
		}
		plane = lerp(rows[0], rows[1], t.y)
	}
	return lerp(planes[0], planes[1], t.z)
}
