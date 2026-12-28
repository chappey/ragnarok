package maps

import "lib:math"

/*
Distances over the earth, as great circles on a sphere with the mean radius of WGS 84. The earth is a little flat, so
a distance can be wrong by some 0.5 %. Knows nothing of a window.
*/

AXIS_LONG  :: 6_378_137.0 // m, WGS 84
AXIS_SHORT :: AXIS_LONG * (1 - 1 / 298.257223563)
RADIUS     :: (2 * AXIS_LONG + AXIS_SHORT) / 3

// From the middle of the earth, 1 long
Way :: [3]f64

way_of :: proc "contextless" (place: Place) -> Way {
	lat_sine, lat_cosine := math.sincos(math.radians(place.lat))
	lon_sine, lon_cosine := math.sincos(math.radians(place.lon))
	return {lat_cosine * lon_cosine, lat_cosine * lon_sine, lat_sine}
}

place_of_way :: proc "contextless" (w: Way) -> Place {
	return {
		lat = math.degrees(math.atan2(w.z, math.sqrt(w.x * w.x + w.y * w.y))),
		lon = math.degrees(math.atan2(w.y, w.x)),
	}
}

// In radians. By both the sine and the cosine, so that it is as exact for a step as for half the earth.
angle_between :: proc "contextless" (a, b: Way) -> f64 {
	return math.atan2(math.length(math.cross(a, b)), math.dot(a, b))
}

// In meters
distance :: proc "contextless" (a, b: Place) -> f64 {
	return angle_between(way_of(a), way_of(b)) * RADIUS
}

// The shortest way from one place to another
Leg :: struct {
	from, side: Way, // `side` is a quarter of the earth further on
	angle:      f64,
}

leg_make :: proc "contextless" (a, b: Place) -> (leg: Leg) {
	from, to := way_of(a), way_of(b)
	leg.from, leg.angle = from, angle_between(from, to)
	axis := math.cross(from, to)
	if math.length(axis) < 1e-12 { // the same place, or the other end of the earth, where each way is as short: over a pole
		axis = math.cross(from, {0, 0, 1} if abs(from.z) < 0.9 else {1, 0, 0})
	}
	leg.side = math.cross(axis / math.length(axis), from)
	return
}

// `part` is from 0 to 1.
leg_place :: proc "contextless" (leg: Leg, part: f64) -> Place {
	sine, cosine := math.sincos(leg.angle * part)
	return place_of_way(leg.from * cosine + leg.side * sine)
}
