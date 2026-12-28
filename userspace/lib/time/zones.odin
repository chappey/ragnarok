#+vet !unused-procedures
package lib_time

import "../strings"

/*
The cities to choose from, for the user's time zone and for world clocks. zone_table.odin has the zones themselves.

Do not rename a city: the settings file refers to it by name. Its index is only used while the system runs, so a new city
can go anywhere in the list.
*/

City :: struct {
	name: string,
	zone: string, // in the tz database
}

@(rodata)
CITIES := [?]City { // from west to east, our choice
	{"Honolulu", "Pacific/Honolulu"},
	{"Anchorage", "America/Anchorage"},
	{"Los Angeles", "America/Los_Angeles"},
	{"Denver", "America/Denver"},
	{"Phoenix", "America/Phoenix"},
	{"Mexico City", "America/Mexico_City"},
	{"Chicago", "America/Chicago"},
	{"Bogota", "America/Bogota"},
	{"Lima", "America/Lima"},
	{"Toronto", "America/Toronto"},
	{"New York", "America/New_York"},
	{"Halifax", "America/Halifax"},
	{"St. John's", "America/St_Johns"},
	{"Buenos Aires", "America/Argentina/Buenos_Aires"},
	{"Sao Paulo", "America/Sao_Paulo"},
	{"Reykjavik", "Atlantic/Reykjavik"},
	{"UTC", "Etc/UTC"},
	{"Lisbon", "Europe/Lisbon"},
	{"Dublin", "Europe/Dublin"},
	{"London", "Europe/London"},
	{"Lagos", "Africa/Lagos"},
	{"Madrid", "Europe/Madrid"},
	{"Paris", "Europe/Paris"},
	{"Amsterdam", "Europe/Amsterdam"},
	{"Zurich", "Europe/Zurich"},
	{"Rome", "Europe/Rome"},
	{"Berlin", "Europe/Berlin"},
	{"Vienna", "Europe/Vienna"},
	{"Stockholm", "Europe/Stockholm"},
	{"Warsaw", "Europe/Warsaw"},
	{"Johannesburg", "Africa/Johannesburg"},
	{"Athens", "Europe/Athens"},
	{"Helsinki", "Europe/Helsinki"},
	{"Kyiv", "Europe/Kyiv"},
	{"Istanbul", "Europe/Istanbul"},
	{"Nairobi", "Africa/Nairobi"},
	{"Moscow", "Europe/Moscow"},
	{"Riyadh", "Asia/Riyadh"},
	{"Dubai", "Asia/Dubai"},
	{"Karachi", "Asia/Karachi"},
	{"Kolkata", "Asia/Kolkata"},
	{"Kathmandu", "Asia/Kathmandu"},
	{"Dhaka", "Asia/Dhaka"},
	{"Bangkok", "Asia/Bangkok"},
	{"Jakarta", "Asia/Jakarta"},
	{"Singapore", "Asia/Singapore"},
	{"Hong Kong", "Asia/Hong_Kong"},
	{"Shanghai", "Asia/Shanghai"},
	{"Perth", "Australia/Perth"},
	{"Manila", "Asia/Manila"},
	{"Seoul", "Asia/Seoul"},
	{"Tokyo", "Asia/Tokyo"},
	{"Adelaide", "Australia/Adelaide"},
	{"Brisbane", "Australia/Brisbane"},
	{"Melbourne", "Australia/Melbourne"},
	{"Sydney", "Australia/Sydney"},
	{"Auckland", "Pacific/Auckland"},
}

// Ignores the case of ASCII letters.
city_find :: proc "contextless" (name: string) -> (index: int, ok: bool) {
	for city, i in CITIES {
		if strings.equal_fold(city.name, name) {
			return i, true
		}
	}
	return
}

// The minutes that the city's clocks are ahead of UTC at a time, or behind it if negative
city_offset :: proc "contextless" (city: City, unix: i64) -> int {
	zone, _ := zone_find(city.zone)
	return int(zone_offset(zone, unix) / 60)
}
