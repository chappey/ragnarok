package monitor

import "lib:draw"
import "lib:ipc"
import "lib:system/hardware"
import "lib:ui"
import "lib:ui/theme"

// The same report as from `hw`, which only needs the telemetry. A line that is too long goes on in the next one.

LINES_MOST :: 1024 // our choice: more than the report has, also in a narrow window
VALUE_AT   :: 12 // where `machine` puts what comes behind a name at the start of a line

@(private = "file")
g_report: [hardware.REPORT_BYTES]u8
@(private = "file")
g_lines: [LINES_MOST]struct {
	first, end: int,
	goes_on:    bool, // the one before
}

hardware_draw :: proc "contextless" (r: draw.Rect, t: ^ipc.Telemetry) {
	c := &g_ui
	area := ui.panel(c, r)
	text := hardware.report(t, g_report[:])
	room := max((area.w - theme.GAP_OUT - 2 * theme.PADDING) / max(c.text.width, 1), 8)
	count, start := 0, 0
	for at in 0 ..= len(text) {
		if at < len(text) && text[at] != '\n' {
			continue
		}
		first, goes_on := start, false
		for count < LINES_MOST {
			end := min(first + (room - 4 if goes_on else room), at)
			if end < at {
				for i := end; i > first + room / 2; i -= 1 { // at a space, if there is one near
					if text[i] == ' ' {
						end = i
						break
					}
				}
			}
			g_lines[count] = {first, end, goes_on}
			count += 1
			if first = end; first >= at {
				break
			}
			goes_on = true
		}
		start = at + 1
	}
	list := &g_lists[.Hardware]
	list.count = count
	rows, _ := ui.list(c, area, list)
	for row, index in ui.list_row(&rows) {
		line, row := g_lines[index], row
		words := text[line.first:line.end]
		switch {
		case line.goes_on:
			draw.split_left(&row, ui.columns(c, 4))
			for len(words) > 0 && words[0] == ' ' {
				words = words[1:]
			}
			ui.label(c, row, words)
		case words == "" || words[0] == ' ': ui.label(c, row, words)
		case len(words) > VALUE_AT && words[VALUE_AT - 1] == ' ':
			ui.label_next(c, &row, words[:VALUE_AT], theme.MUTED_HI)
			ui.label(c, row, words[VALUE_AT:], theme.FG_HI)
		case: ui.label(c, row, words, theme.ACCENT)
		}
	}
}