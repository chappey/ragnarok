package atlas

import "lib:draw"
import "lib:math"

/*
Where places are on the map. Spherical Mercator, as all tiles of this kind have it: a level z is a square of
2^z by 2^z tiles, x to the east from 180 degrees W, y to the south.
https://wiki.openstreetmap.org/wiki/Slippy_map_tilenames
*/

TILE_SIDE     :: 256 // pixels
LEVEL_MOST    :: 22 // our choice: a pixel is some 4 cm there
LATITUDE_MOST :: 85.0511287798066 // where the square ends: atan(sinh(pi))

// Part of the square, from its top left: x and y from 0 to 1.
Point :: [2]f64

// In degrees, north and east above 0.
Place :: struct {
	lat, lon: f64,
}

// x and y are always such that there is one: x from 0 to 2^z - 1, and so is y.
Tile :: struct {
	z, x, y: i32,
}

// Pixels of a level, each way.
level_side :: proc "contextless" (z: int) -> int {
	return TILE_SIDE << uint(z)
}

// What is further north or south than the map is at its edge.
point_of :: proc "contextless" (place: Place) -> Point {
	sine := math.sin(math.radians(clamp(place.lat, -LATITUDE_MOST, LATITUDE_MOST)))
	y := 0.5 - math.log((1 + sine) / (1 - sine)) / (4 * math.PI)
	return {math.wrap((place.lon + 180) / 360, 1), clamp(y, 0, 1)}
}

place_of :: proc "contextless" (point: Point) -> Place {
	return {
		lat = math.degrees(math.atan(math.sinh(math.PI * (1 - 2 * clamp(point.y, 0, 1))))),
		lon = math.wrap(point.x, 1) * 360 - 180,
	}
}

// The tile with a point, and the pixel in it.
tile_at :: proc "contextless" (point: Point, z: int) -> (tile: Tile, pixel: [2]int) {
	side := level_side(z)
	x := min(int(math.wrap(point.x, 1) * f64(side)), side - 1)
	y := clamp(int(point.y * f64(side)), 0, side - 1)
	return {i32(z), i32(x / TILE_SIDE), i32(y / TILE_SIDE)}, {x % TILE_SIDE, y % TILE_SIDE}
}

// The part of the world that is on show.
View :: struct {
	center: Point,
	z:      int,
	size:   [2]int, // pixels
}

// Keeps the map in the window: it goes on for ever to the sides, but ends at the top and the bottom.
view_fit :: proc "contextless" (v: ^View) {
	side, h := level_side(v.z), v.size.y
	v.center.x = math.wrap(v.center.x, 1)
	v.center.y = 0.5 if side <= h else clamp(v.center.y, f64(h / 2) / f64(side), f64(side - h + h / 2) / f64(side))
}

// The pixel of the level that is at the top left. x can be below 0.
view_origin :: proc "contextless" (v: View) -> [2]int {
	side := f64(level_side(v.z))
	return {int(math.round(v.center.x * side)) - v.size.x / 2, int(math.round(v.center.y * side)) - v.size.y / 2}
}

// The point at a pixel of the view.
view_point :: proc "contextless" (v: View, at: [2]int) -> Point {
	side := f64(level_side(v.z))
	return {
		math.wrap(v.center.x + f64(at.x - v.size.x / 2) / side, 1),
		clamp(v.center.y + f64(at.y - v.size.y / 2) / side, 0, 1),
	}
}

// Moves so that the point is at that pixel of the view.
view_hold :: proc "contextless" (v: ^View, point: Point, at: [2]int) {
	side := f64(level_side(v.z))
	v.center = {point.x - f64(at.x - v.size.x / 2) / side, point.y - f64(at.y - v.size.y / 2) / side}
	view_fit(v)
}

// Another level, with the same point at that pixel.
view_zoom :: proc "contextless" (v: ^View, z: int, at: [2]int) {
	point := view_point(v^, at)
	v.z = z
	view_hold(v, point, at)
}

// The tiles in sight, row by row. One can come more than once, as the world goes around.
Tiles :: struct {
	origin, first, end, at: [2]int,
	z:                      int,
}

tiles_in :: proc "contextless" (v: View) -> (t: Tiles) {
	if v.size.x <= 0 || v.size.y <= 0 {
		return
	}
	t.z, t.origin = v.z, view_origin(v)
	last := t.origin + v.size - 1
	t.first = {math.floor_div(t.origin.x, TILE_SIDE), max(math.floor_div(t.origin.y, TILE_SIDE), 0)}
	t.end = {math.floor_div(last.x, TILE_SIDE) + 1, min(math.floor_div(last.y, TILE_SIDE) + 1, 1 << uint(v.z))}
	t.at = t.first
	return
}

// `r` is where it is in the view.
tiles_next :: proc "contextless" (t: ^Tiles) -> (tile: Tile, r: draw.Rect, ok: bool) {
	if t.at.y >= t.end.y {
		return
	}
	tile = {i32(t.z), i32(t.at.x & (1 << uint(t.z) - 1)), i32(t.at.y)}
	r = {t.at.x * TILE_SIDE - t.origin.x, t.at.y * TILE_SIDE - t.origin.y, TILE_SIDE, TILE_SIDE}
	t.at.x += 1
	if t.at.x == t.end.x {
		t.at = {t.first.x, t.at.y + 1}
	}
	return tile, r, true
}

// Of a tile some levels up, the part that shows this one.
tile_parent :: proc "contextless" (tile: Tile, up: int) -> (parent: Tile, part: draw.Rect) {
	n := uint(up)
	side := TILE_SIDE >> n
	mask := 1 << n - 1
	inside := [2]int{int(tile.x) & mask, int(tile.y) & mask}
	return {tile.z - i32(up), tile.x >> n, tile.y >> n}, {inside.x * side, inside.y * side, side, side}
}
