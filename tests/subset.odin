package tests

import "core:slice"
import "core:testing"
import draw "lib:draw"
import font "lib:font"

SUBSET_FONTS := [?][]u8 {
	#load("../userspace/lib/font/JetBrainsMono-Regular.ttf"),
	#load("../userspace/lib/font/LiberationSans-Regular.ttf"),
	#load("../userspace/lib/font/LiberationSans-Bold.ttf"),
	#load("../userspace/lib/font/LiberationSerif-Regular.ttf"),
	#load("../userspace/lib/font/LiberationSerif-Bold.ttf"),
}

Paper_File :: struct {
	bytes: []u8,
	count: int,
}

paper_file_put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
	f := (^Paper_File)(user_ptr)
	n := copy(f.bytes[f.count:], bytes)
	f.count += n
	return n == len(bytes)
}

// Every glyph of a smaller font looks as it did, also one that is put together from others.
@(test)
font_subset_is_the_same :: proc(t: ^testing.T) {
	s := new(font.Subset)
	places := new([1 << 16]u16)
	file := Paper_File{make([]u8, 1 << 20), 0}
	defer {
		free(s)
		free(places)
		delete(file.bytes)
	}
	outline :: proc(f: ^font.Font, glyph: u32) -> (draw.Path, font.Outline_Error) {
		path := draw.path_open(make([]draw.Path_Op, 4096, context.temp_allocator), make([][2]f64, 8192, context.temp_allocator))
		error := font.glyph_path(f, glyph, &path)
		return path, error
	}
	for bytes in SUBSET_FONTS {
		testing.expect(t, font.subset_allowed(bytes))
		f, _ := font.open(bytes)
		glyphs: [600]u16
		count := 1
		for letter := ' '; count < 500; letter += 1 {
			if glyph := font.glyph_find(&f, letter); glyph != 0 {
				glyphs[count] = glyph
				count += 1
			}
		}
		glyphs[1] = 0 // a letter that is not there
		testing.expect(t, font.subset_begin(s, &f, bytes, glyphs[:], count, places))
		testing.expect(t, s.count > count)
		file.count = 0
		testing.expect(t, font.subset_write(s, paper_file_put, &file))
		testing.expect_value(t, file.count, int(s.bytes))
		sum: u32
		for i := 0; i < file.count; i += 4 {
			sum += font.get_u32(file.bytes, i)
		}
		testing.expect_value(t, sum, 0xB1B0_AFBA)
		small, ok := font.tables_open(file.bytes[:file.count])
		testing.expect(t, ok)
		testing.expect_value(t, int(small.glyphs), s.count)
		for i in 0 ..< count {
			testing.expect_value(t, font.advance_units(&small, u16(i)), font.advance_units(&f, glyphs[i]))
			a, error_a := outline(&f, u32(glyphs[i]))
			b, error_b := outline(&small, u32(i))
			testing.expect(t, error_a == error_b && slice.equal(a.points[:a.point_count], b.points[:b.point_count]))
			free_all(context.temp_allocator)
		}
	}
	f, _ := font.open(SUBSET_FONTS[1])
	few: [3]u16
	few[1], few[2] = font.glyph_find(&f, 'é'), font.glyph_find(&f, 'ö')
	testing.expect(t, !font.subset_begin(s, &f, SUBSET_FONTS[1], few[:], 3, places), "there is no room for what they are made of")
}
