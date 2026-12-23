package doom

/*
A picture that can have holes: walls, monsters, letters and whole screens. Each column has a list of posts, which
are pixels below each other, and nothing where there is no post. DOOM Specs 5-1
*/

Picture :: struct {
	width, height: int,
	left, top:     int, // from the place where it is drawn to its first column and row, to the left and up
	bytes:         []u8,
}

Picture_Header :: struct #packed {
	width, height, left, top: i16le,
}

COLUMN_END :: 255
POSTS_MOST :: 256 // of a column, as each begins at another row and that is a byte

// Not ok if it cannot be a picture. What else is wrong with it only shows when it is drawn.
picture_open :: proc "contextless" (lump: ^Lump) -> (picture: Picture, ok: bool) {
	if len(lump.bytes) < size_of(Picture_Header) {
		return
	}
	header := (^Picture_Header)(raw_data(lump.bytes))^
	picture = {int(header.width), int(header.height), int(header.left), int(header.top), lump.bytes}
	columns := (len(lump.bytes) - size_of(Picture_Header)) / size_of(i32le)
	return picture, picture.width > 0 && picture.height > 0 && picture.width <= columns
}

// Whatever of it is on the screen. A column ends where it is damaged.
picture_draw :: proc "contextless" (to: ^Screen, x, y: int, picture: ^Picture) {
	left, top := x - picture.left, y - picture.top
	for column in max(0, -left) ..< min(picture.width, WIDTH - left) {
		at := column_start(picture, column)
		for _ in 0 ..< POSTS_MOST {
			row, pixels := post_next(picture, &at) or_break
			first := top + row
			for i in max(0, -first) ..< min(len(pixels), HEIGHT - first) {
				to[(first + i) * WIDTH + left + column] = pixels[i]
			}
		}
	}
}

// Where the first post of a column is
column_start :: proc "contextless" (picture: ^Picture, column: int) -> int {
	return int(transmute(u32le)(^[4]u8)(raw_data(picture.bytes[size_of(Picture_Header) + column * size_of(u32le):]))^)
}

// The next post of a column: the row where it begins, and its pixels. One byte before and one behind them mean
// nothing.
post_next :: proc "contextless" (picture: ^Picture, at: ^int) -> (row: int, pixels: []u8, ok: bool) {
	bytes := picture.bytes
	if at^ > len(bytes) - 4 || bytes[at^] == COLUMN_END {
		return
	}
	count := int(bytes[at^ + 1])
	if count > len(bytes) - at^ - 4 {
		return
	}
	row, pixels = int(bytes[at^]), bytes[at^ + 3:][:count]
	at^ += count + 4
	return row, pixels, true
}
