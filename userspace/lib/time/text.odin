#+vet !unused-procedures
package lib_time

import "../fmt"

/*
Formats dates and times for the user, the same way in all programs. Pass the local date, from date_with_offset. The user's
offset and choice of a 24-hour clock are in ipc.window_preferences. Command-line tools have no access to those, and print
UTC. Services 39.6
*/
// [doc:services/39#39]

TEXT_BYTES :: 40 // a buffer large enough for any of these
SHORT      :: 3 // letters of an abbreviated month or weekday

@(rodata)
MONTHS := [12]string{"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"}
@(rodata)
WEEKDAYS := [7]string{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}

// Such as 14:05, or 2:05 PM. `aligned` pads the hour with a space, so that times in a column have the same length.
clock_text :: proc "contextless" (buffer: []u8, d: [6]u32, hour_24: bool, seconds := false, aligned := false) -> string {
	o := fmt.Output{bytes = buffer}
	indent_put(&o, d, aligned && !hour_24)
	clock_put(&o, d, hour_24, seconds)
	fmt.string_put(&o, half_of_day(d[3], hour_24))
	return string(buffer[:o.count])
}

// clock_text without AM or PM, for drawing that part in a smaller size
digits_text :: proc "contextless" (buffer: []u8, d: [6]u32, hour_24: bool, seconds := false) -> string {
	o := fmt.Output{bytes = buffer}
	clock_put(&o, d, hour_24, seconds)
	return string(buffer[:o.count])
}

// The part of clock_text that digits_text leaves out
half_of_day :: proc "contextless" (hour: u32, hour_24: bool) -> string {
	return "" if hour_24 else " AM" if hour < 12 else " PM"
}

// Such as 2026-12-25, for lists and file names: sorted as text, these are in order of time
date_text :: proc "contextless" (buffer: []u8, d: [6]u32) -> string {
	o := fmt.Output{bytes = buffer}
	date_put(&o, d)
	return string(buffer[:o.count])
}

// Such as 2026-12-25 14:05, or 2026-12-25 2:05 PM
moment_text :: proc "contextless" (buffer: []u8, d: [6]u32, hour_24: bool, seconds := false, aligned := false) -> string {
	o := fmt.Output{bytes = buffer}
	date_put(&o, d)
	fmt.byte_put(&o, ' ')
	indent_put(&o, d, aligned && !hour_24)
	clock_put(&o, d, hour_24, seconds)
	fmt.string_put(&o, half_of_day(d[3], hour_24))
	return string(buffer[:o.count])
}

// Such as Friday, 25 December, or Fri 25 Dec
day_text :: proc "contextless" (buffer: []u8, d: [6]u32, short := false) -> string {
	o := fmt.Output{bytes = buffer}
	day, month := WEEKDAYS[weekday(d[0], d[1], d[2])], MONTHS[clamp(d[1], 1, 12) - 1]
	fmt.string_put(&o, day[:SHORT] if short else day)
	fmt.string_put(&o, " " if short else ", ")
	fmt.number_put(&o, u64(d[2]))
	fmt.byte_put(&o, ' ')
	fmt.string_put(&o, month[:SHORT] if short else month)
	return string(buffer[:o.count])
}

// Such as +05:30
offset_text :: proc "contextless" (buffer: []u8, offset_min: int) -> string {
	o := fmt.Output{bytes = buffer}
	fmt.byte_put(&o, '-' if offset_min < 0 else '+')
	fmt.number_put(&o, u64(abs(offset_min) / 60), 2)
	fmt.byte_put(&o, ':')
	fmt.number_put(&o, u64(abs(offset_min) % 60), 2)
	return string(buffer[:o.count])
}

@(private)
indent_put :: proc "contextless" (o: ^fmt.Output, d: [6]u32, aligned: bool) {
	if aligned && (d[3] + 11) % 12 + 1 < 10 {
		fmt.byte_put(o, ' ')
	}
}

@(private)
clock_put :: proc "contextless" (o: ^fmt.Output, d: [6]u32, hour_24, seconds: bool) {
	d := d
	if hour_24 {
		fmt.number_put(o, u64(d[3]), 2)
	} else {
		fmt.number_put(o, u64((d[3] + 11) % 12 + 1))
	}
	for part in d[4:6 if seconds else 5] {
		fmt.byte_put(o, ':')
		fmt.number_put(o, u64(part), 2)
	}
}

@(private)
date_put :: proc "contextless" (o: ^fmt.Output, d: [6]u32) {
	d := d
	fmt.number_put(o, u64(d[0]), 4)
	for part in d[1:3] {
		fmt.byte_put(o, '-')
		fmt.number_put(o, u64(part), 2)
	}
}
