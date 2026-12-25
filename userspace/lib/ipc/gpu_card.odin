#+vet !unused-procedures
package ipc

// What a Gpu_Command may say of sizes and places. The kernel asks this before the card gets anything, and tests/ can as
// well, as it needs no machine. Kernel ABI 6.8, Drivers 4.11

GPU_LEVELS_MOST  :: 14 // smaller copies: as many as a side of GPU_SIDE_MOST has
GPU_SAMPLES_MOST :: 8
GPU_FACES        :: 6 // of a cube

// A resource, as it was made
Gpu_Made :: struct {
	shape:         Gpu_Shape,
	format:        Gpu_Format,
	width, height: u32,
	layers:        u32, // 0: there is none
	levels:        u32,
	samples:       u32,
	bytes:         u64, // of the card, or a little more than it takes
}

// Of one pixel; 0 for a format that we do not know
gpu_format_bytes :: proc "contextless" (format: Gpu_Format) -> u64 {
	switch format {
	case .R8:                                                            return 1
	case .Bgra8, .Bgrx8, .Rgba8, .Bgra8_Srgb, .Rgba8_Srgb, .Rgb_Float11: return 4
	case .Depth32, .Depth24_Stencil8:                                    return 4
	case .Rgba_Float16:                                                  return 8
	}
	return 0
}

// What a Create asks for, if it is something that can be made
gpu_make_check :: proc "contextless" (c: ^Gpu_Command) -> (made: Gpu_Made, ok: bool) {
	each := gpu_format_bytes(c.format)
	if each == 0 || c.binds &~ GPU_BINDS_ALL != {} || c.binds == {} || c.width == 0 || c.height == 0 {
		return
	}
	bytes := each * u64(c.width)
	switch c.shape {
	case .Buffer:
		if c.width > GPU_BUFFER_BYTES_MOST || c.format != .R8 || c.height != 1 || c.layers != 1 || c.levels != 0 || c.samples != 0 {
			return
		}
	case .Picture, .Cube:
		if c.width > GPU_SIDE_MOST || c.height > GPU_SIDE_MOST || c.levels > GPU_LEVELS_MOST || c.samples > GPU_SAMPLES_MOST {
			return
		}
		if c.width >> c.levels == 0 && c.height >> c.levels == 0 || c.samples != 0 && c.levels != 0 {
			return
		}
		if c.shape == .Cube && (c.layers != GPU_FACES || c.width != c.height || c.samples != 0) || c.shape == .Picture && c.layers != 1 {
			return
		}
		bytes *= u64(c.height) * u64(c.layers) * u64(max(c.samples, 1)) * (2 if c.levels != 0 else 1)
	case:
		return
	}
	return {c.shape, c.format, c.width, c.height, c.layers, c.levels, c.samples, bytes}, true
}

/*
Whether all that a Put or Get names is there, in the resource and in the `data_bytes` that are shared. Places are taken away
from sizes and never added to each other, as a sum of two u32 can start again at 0.
*/
gpu_move_check :: proc "contextless" (c: ^Gpu_Command, made: Gpu_Made, data_bytes: u64) -> bool {
	if made.layers == 0 || c.level > made.levels || made.samples > 1 { // of one with several samples only a copy can be read
		return false
	}
	width, height := max(made.width >> c.level, 1), max(made.height >> c.level, 1)
	if !gpu_span_check(c.x, c.width, width) || !gpu_span_check(c.y, c.height, height) || !gpu_span_check(c.z, c.depth, made.layers) {
		return false
	}
	// None of this can be too much for a u64: each number is below 2^32, and there are at most GPU_SIDE_MOST rows.
	row := u64(c.width) * gpu_format_bytes(made.format)
	pitch, layer_pitch := u64(c.pitch), u64(c.layer_pitch)
	if pitch < row && (pitch != 0 || c.height > 1 || c.depth > 1) { // 0: there is no second row
		return false
	}
	if layer_pitch < pitch * u64(c.height) && (layer_pitch != 0 || c.depth > 1) {
		return false
	}
	bytes := layer_pitch * u64(c.depth - 1) + pitch * u64(c.height - 1) + row
	return bytes <= data_bytes && c.at <= data_bytes - bytes
}

@(private)
gpu_span_check :: proc "contextless" (from, count, all: u32) -> bool {
	return count != 0 && count <= all && from <= all - count
}
