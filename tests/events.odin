package tests

import "core:strings"
import "core:testing"
import "../userspace/lib/events"
import "lib:fmt"

@(private="file")
DAYS :: `# a comment
2026-12-24 14:30 45 Dentist #health
2026-12-25 Office closed
*-02-29 Leap #health
2026-01-31/month Rent #home
2026-01-05/2week/2026-02-10 9:15 15 Stand-up
2026-12-24 25:00 no time
2026-02-30 no day
`

@(private="file")
g_events: [events.EVENTS_MOST]events.Event
@(private="file")
g_day: [events.EVENTS_MOST]events.Event

// The titles of the events of a day, in their order
@(private="file")
titles :: proc(count: int, date: events.Date) -> string {
	names: [dynamic]string
	names.allocator = context.temp_allocator
	for e in g_day[:events.day_find(g_events[:count], date, g_day[:])] {
		append(&names, events.title_text(DAYS, e))
	}
	return strings.join(names[:], "; ", context.temp_allocator)
}

@(test)
events_of_days :: proc(t: ^testing.T) {
	categories: events.Categories
	count, strange, first := events.text_read(DAYS, g_events[:], &categories)
	testing.expect_value(t, count, 5)
	testing.expect_value(t, strange, 2)
	testing.expect_value(t, first, 7)
	testing.expect_value(t, categories.count, 2)
	testing.expect_value(t, events.category_name(&categories, 2), "home")
	testing.expect_value(t, g_events[0].category, g_events[2].category)

	testing.expect_value(t, titles(count, {2026, 12, 24}), "Dentist #health")
	testing.expect_value(t, titles(count, {2027, 12, 24}), "")
	testing.expect_value(t, titles(count, {2026, 2, 28}), "Leap #health; Rent #home") // both on the last day that it has
	testing.expect_value(t, titles(count, {2028, 2, 28}), "")
	testing.expect_value(t, titles(count, {2028, 2, 29}), "Leap #health; Rent #home")
	testing.expect_value(t, titles(count, {2025, 12, 31}), "")
	testing.expect_value(t, titles(count, {2026, 1, 19}), "Stand-up")
	testing.expect_value(t, titles(count, {2026, 1, 12}), "")
	testing.expect_value(t, titles(count, {2026, 2, 16}), "") // after its last day
}

@(test)
events_change :: proc(t: ^testing.T) {
	what, error := events.input_parse("/2week/2027-06-30 7:05 Bins")
	testing.expect_value(t, error, events.Error.None)
	buffer: [events.LINE_BYTES_MOST]u8
	line := events.line_write(&buffer, {2027, 1, 4}, what)
	testing.expect_value(t, line, "2027-01-04/2week/2027-06-30 07:05 0 Bins")
	_, error = events.input_parse("7:5 Bins")
	testing.expect_value(t, error, events.Error.Time)
	_, error = events.input_parse("7:05")
	testing.expect_value(t, error, events.Error.Title)

	into: [256]u8
	count, ok := fmt.line_add("# all\r\nx", line, into[:])
	testing.expect(t, ok)
	testing.expect_value(t, string(into[:count]), "# all\r\nx\r\n2027-01-04/2week/2027-06-30 07:05 0 Bins\r\n")
	testing.expect_value(t, fmt.line_find("a\nb\na\n", "a", 4), 4)
	testing.expect_value(t, fmt.line_find("a\nb\na\n", "a", 2), 0)
	count = fmt.line_remove("a\nb\nc\n", 2, into[:])
	testing.expect_value(t, string(into[:count]), "a\nc\n")
	count, ok = events.text_replace("a\nb\r\nc\n", 2, "new", into[:])
	testing.expect(t, ok)
	testing.expect_value(t, string(into[:count]), "a\nnew\r\nc\n")
}
