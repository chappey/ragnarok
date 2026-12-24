package splash

import "base:intrinsics"
import "lib:crypto/hash"
import "lib:draw"
import "lib:ipc"
import "lib:sys"

/*
How fast one processor does what programs here do all day, in about a second: each part repeats a piece of work until
its time is over. The memory is larger than most caches, so that copying measures what is behind them. It touches
nothing but memory of its own. Services 68.6
*/

PART_US      :: u64(200_000) // our choice, for each of the five
MEMORY_BYTES :: 32 << 20 // our choice, twice
HASH_BYTES   :: 64 * 1024 // our choice: it stays in the caches
WIDTH        :: 1280 // our choice: a usual screen, which fits into that memory
HEIGHT       :: 800
#assert(WIDTH * HEIGHT * size_of(u32) <= MEMORY_BYTES)

g_a, g_b: [^]u8 // MEMORY_BYTES each
g_kept: u64 // what comes out, so that no work can be left out

Work :: enum u8 {
	Hash,
	Copy,
	Read,
	Fill,
	Blend,
}

bench_run :: proc "contextless" () {
	fact_add("Ragnarök", "", kind = .Title)
	fact_add("", "", kind = .Rule)
	if t := ipc.telemetry_map(); t != nil {
		ipc.telemetry_refresh(t)
		if cpu := cpu_name(t); cpu != "" {
			fact_add("CPU", "%s", cpu)
		}
	}
	g_a, g_b = ipc.memory_new(MEMORY_BYTES), ipc.memory_new(MEMORY_BYTES)
	for i in 0 ..< MEMORY_BYTES / 8 { // so that all of it is there, and is not all the same
		([^]u64)(g_a)[i], ([^]u64)(g_b)[i] = u64(i) * 0x9E3779B97F4A7C15, u64(i)
	}
	MIB :: 1 << 20
	fact_add("SHA-256", "%i MiB/s, one core", bench(.Hash) / MIB)
	fact_add("Copy", "%i MiB/s", bench(.Copy) / MIB)
	fact_add("Read", "%i MiB/s", bench(.Read) / MIB)
	fact_add("Fill", "%i million pixels/s", bench(.Fill) / 1_000_000)
	fact_add("Blend", "%i million pixels/s", bench(.Blend) / 1_000_000)
}

// How many bytes or pixels one second is good for.
bench :: proc "contextless" (work: Work) -> u64 {
	done := u64(0)
	start := ipc.now_us()
	for {
		done += piece_do(work)
		if spent := ipc.now_us() - start; spent >= PART_US {
			return done * 1_000_000 / spent
		}
	}
}

// Does one piece and returns its size.
piece_do :: proc "contextless" (work: Work) -> u64 {
	screen := draw.surface(([^]u32)(g_a), WIDTH, WIDTH, HEIGHT)
	@(static) turn: u32
	turn += 1
	intrinsics.volatile_store(&([^]u32)(g_a)[turn % 1024], turn) // no piece is the same as the last one
	result: u64
	size: u64
	switch work {
	case .Hash:
		h: hash.Sha256
		hash.sha256_begin(&h)
		hash.sha256_add(&h, g_a[:HASH_BYTES])
		digest := hash.sha256_end(&h)
		result, size = u64(digest[0]), HASH_BYTES
	case .Copy:
		sys.pixels_copy(([^]u32)(g_b), ([^]u32)(g_a), MEMORY_BYTES / 4)
		result, size = ([^]u64)(g_b)[turn % 1024], MEMORY_BYTES
	case .Read:
		for word in ([^]u64)(g_a)[:MEMORY_BYTES / 8] {
			result += word
		}
		size = MEMORY_BYTES
	case .Fill:
		draw.fill(screen, {0, 0, WIDTH, HEIGHT}, turn)
		result, size = u64(([^]u32)(g_a)[turn % 1024]), WIDTH * HEIGHT
	case .Blend: // in linear light, as the edges of all letters are. Services 18.3
		for &pixel, i in ([^]u32)(g_a)[:WIDTH * HEIGHT / 8] {
			pixel = draw.blend(pixel, turn * 0x010203 & 0xFFFFFF, u32(i) & 0xFF)
		}
		result, size = u64(([^]u32)(g_a)[turn % 1024]), WIDTH * HEIGHT / 8
	}
	intrinsics.volatile_store(&g_kept, intrinsics.volatile_load(&g_kept) + result)
	return size
}