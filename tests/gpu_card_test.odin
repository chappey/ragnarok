package tests

import "core:testing"
import "lib:ipc"

// What the kernel lets the program with the graphics card do, before the card hears of it. Kernel ABI 6.8

@(private="file")
DATA :: 1 << 20

@(private="file")
create :: proc(shape: ipc.Gpu_Shape, width, height: u32, format := ipc.Gpu_Format.Bgra8, layers := u32(1), levels := u32(0), samples := u32(0)) -> ipc.Gpu_Command {
	return {op = .Create, shape = shape, format = format, binds = {.Texture}, width = width, height = height, layers = layers, levels = levels, samples = samples}
}

@(private="file")
made :: proc(t: ^testing.T, c: ipc.Gpu_Command) -> ipc.Gpu_Made {
	c := c
	m, ok := ipc.gpu_make_check(&c)
	testing.expect(t, ok)
	return m
}

@(private="file")
moves :: proc(c: ipc.Gpu_Command, m: ipc.Gpu_Made) -> bool {
	c := c
	return ipc.gpu_move_check(&c, m, DATA)
}

@(test)
gpu_card_makes_only_what_there_can_be :: proc(t: ^testing.T) {
	testing.expect_value(t, made(t, create(.Picture, 64, 32)).bytes, 64 * 32 * 4)
	made(t, create(.Picture, 64, 32, levels = 6))
	made(t, create(.Cube, 16, 16, layers = 6))
	made(t, create(.Buffer, ipc.GPU_BUFFER_BYTES_MOST, 1, .R8))
	made(t, create(.Picture, ipc.GPU_SIDE_MOST, ipc.GPU_SIDE_MOST))
	bad := []ipc.Gpu_Command {
		create(.Picture, 0, 32),
		create(.Picture, 64, 0),
		create(.Picture, ipc.GPU_SIDE_MOST + 1, 1),
		create(.Picture, 64, 32, levels = 7), // the last would have no texel
		create(.Picture, 64, 32, levels = 99),
		create(.Picture, 64, 32, samples = 9),
		create(.Picture, 64, 32, levels = 1, samples = 4),
		create(.Picture, 64, 32, layers = 6),
		create(.Picture, 64, 32, ipc.Gpu_Format(3)),
		create(.Cube, 16, 16, layers = 5),
		create(.Cube, 16, 8, layers = 6),
		create(.Buffer, 64, 1),
		create(.Buffer, 64, 2, .R8),
		create(.Buffer, ipc.GPU_BUFFER_BYTES_MOST + 1, 1, .R8),
		create(ipc.Gpu_Shape(3), 8, 8),
	}
	for c, i in bad {
		c := c
		_, ok := ipc.gpu_make_check(&c)
		testing.expectf(t, !ok, "%d was made", i)
	}
	useless := create(.Picture, 8, 8)
	useless.binds = {}
	_, ok := ipc.gpu_make_check(&useless)
	testing.expect(t, !ok)
}

@(test)
gpu_card_moves_only_what_is_in_the_resource :: proc(t: ^testing.T) {
	picture := made(t, create(.Picture, 64, 32, levels = 6))
	cube := made(t, create(.Cube, 16, 16, layers = 6))
	buffer := made(t, create(.Buffer, 100, 1, .R8))
	smooth := made(t, create(.Picture, 64, 32, samples = 4))
	HIGH :: max(u32)

	good := []struct {m: ipc.Gpu_Made, c: ipc.Gpu_Command} {
		{picture, {width = 64, height = 32, depth = 1, pitch = 256}},
		{picture, {x = 63, y = 31, width = 1, height = 1, depth = 1}},
		{picture, {level = 6, width = 1, height = 1, depth = 1}},
		{picture, {level = 5, width = 2, height = 1, depth = 1}}, // 32 halved five times
		{cube, {z = 5, width = 16, height = 16, depth = 1, pitch = 64}},
		{cube, {width = 16, height = 16, depth = 6, pitch = 64, layer_pitch = 1024}},
		{buffer, {x = 99, width = 1, height = 1, depth = 1, at = DATA - 1}},
	}
	for g, i in good {
		testing.expectf(t, moves(g.c, g.m), "%d was refused", i)
	}
	bad := []struct {m: ipc.Gpu_Made, c: ipc.Gpu_Command, why: string} {
		{picture, {x = 1, width = 64, height = 1, depth = 1}, "right of it"},
		{picture, {y = 32, width = 1, height = 1, depth = 1}, "below it"},
		{picture, {x = HIGH, width = 1, height = 1, depth = 1}, "x + width is 0"},
		{picture, {x = HIGH - 3, width = 8, height = 1, depth = 1}, "x + width is 4"},
		{picture, {y = HIGH, width = 1, height = 1, depth = 1}, "y + height is 0"},
		{picture, {z = 1, width = 1, height = 1, depth = 1}, "a layer that is not there"},
		{picture, {z = HIGH, width = 1, height = 1, depth = 1}, "z + depth is 0"},
		{picture, {level = 7, width = 1, height = 1, depth = 1}, "a level that is not there"},
		{picture, {level = HIGH, width = 1, height = 1, depth = 1}, "a level that is a number of bits"},
		{picture, {level = 1, width = 33, height = 1, depth = 1}, "right of a smaller copy"},
		{picture, {level = 5, width = 1, height = 2, depth = 1, pitch = 4}, "below a smaller copy"},
		{picture, {width = 64, height = 2, depth = 1, pitch = 255}, "rows over each other"},
		{picture, {width = 64, height = 1, depth = 1, pitch = 4}, "a pitch that is less than the row"},
		{picture, {width = 64, height = 32, depth = 1, pitch = HIGH}, "behind the memory"},
		{picture, {width = 64, height = 1, depth = 1, at = DATA - 255}, "its last byte behind the memory"},
		{picture, {width = 64, height = 1, depth = 1, at = max(u64)}, "at + bytes is small"},
		{picture, {width = 0, height = 1, depth = 1}, "nothing"},
		{cube, {width = 16, height = 1, depth = 6}, "one row, and layers over each other"},
		{cube, {width = 16, height = 1, depth = 6, pitch = 64}, "the same with a pitch"},
		{cube, {z = 1, width = 16, height = 1, depth = 6, pitch = 64, layer_pitch = 64}, "layers behind the last"},
		{buffer, {x = 100, width = 1, height = 1, depth = 1}, "behind a buffer"},
		{buffer, {width = 101, height = 1, depth = 1}, "more than a buffer"},
		{buffer, {width = 1, height = 2, depth = 1, pitch = 1}, "a buffer with two rows"},
		{smooth, {width = 1, height = 1, depth = 1}, "several samples"},
		{{}, {width = 1, height = 1, depth = 1}, "a free row"},
	}
	for b in bad {
		testing.expectf(t, !moves(b.c, b.m), "allowed: %s", b.why)
	}
}
