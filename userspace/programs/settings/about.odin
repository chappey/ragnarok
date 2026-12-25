package settings

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:machine"
import "lib:sys"
import "lib:theme"
import "lib:ui"

// The system and the machine, from the same places as `splash` has it. What cannot be found out has no line. Services 68.2

FACTS_MOST :: 96 // our choice. More are left out

@(private="file")
g_facts: [FACTS_MOST]struct {
	name:     ui.Phrase,
	text:     ui.Phrase,
	is_title: bool,
}
@(private="file")
g_fact_count: int
g_facts_seen := ui.List{plain = true}

@(private="file")
fact :: proc "contextless" (name: string, parts: ..string) {
	if g_fact_count < FACTS_MOST {
		f := &g_facts[g_fact_count]
		f^ = {}
		ui.phrase_add(&f.name, name)
		ui.phrase_add(&f.text, ..parts)
		g_fact_count += 1
	}
}

@(private="file")
title :: proc "contextless" (name: string) {
	if g_fact_count < FACTS_MOST {
		fact(name)
		g_facts[g_fact_count - 1].is_title = true
	}
}

@(private="file")
count :: proc "contextless" (name: string, value: u64, unit: string) {
	text: ui.Phrase
	ui.phrase_number(&text, value)
	fact(name, ui.phrase_text(&text), unit)
}

@(private="file")
size :: proc "contextless" (name: string, bytes: u64, more := "") {
	text: [fmt.SIZE_BYTES]u8
	fact(name, fmt.size_text(text[:], bytes), more)
}

@(private="file")
facts_find :: proc "contextless" () {
	g_fact_count = 0
	t, text := g_telemetry, ui.Phrase{}
	fact("Ragnarok", "version ", ipc.VERSION, ", x86_64")
	if t != nil {
		threads := 0
		for &row in t.threads {
			threads += 1 if row.state != .None else 0
		}
		ui.phrase_number(&text, len(sys.Call))
		ui.phrase_add(&text, " syscalls, ")
		ui.phrase_number(&text, u64(t.tasks))
		ui.phrase_add(&text, " tasks, ")
		ui.phrase_number(&text, u64(threads))
		ui.phrase_add(&text, " threads")
		fact("Kernel", ui.phrase_text(&text))
		seconds := t.now_us / SECOND
		text = {}
		ui.phrase_number(&text, seconds / 3600)
		ui.phrase_add(&text, "h ")
		ui.phrase_number(&text, seconds / 60 % 60)
		ui.phrase_add(&text, "m ")
		ui.phrase_number(&text, seconds % 60)
		ui.phrase_add(&text, "s")
		fact("Uptime", ui.phrase_text(&text))
		title("Machine")
		if name := cpu_name(t); name != "" {
			fact("CPU", name)
		}
		count("Cores", u64(t.cores), "")
		used, all: [fmt.SIZE_BYTES]u8
		pages := t.pages_all - min(t.pages_free, t.pages_all)
		fact("Memory", fmt.size_text(used[:], pages * sys.PAGE_BYTES), " of ", fmt.size_text(all[:], t.pages_all * sys.PAGE_BYTES))
		title("Disks")
		for &d, i in t.disks {
			if d.block_size == 0 {
				continue
			}
			name: ui.Phrase
			ui.phrase_add(&name, ipc.name_text(&d.name), " ")
			ui.phrase_number(&name, u64(i))
			size(ui.phrase_text(&name), d.blocks * u64(d.block_size))
			health: [machine.HEALTH_BYTES]u8
			if text := machine.disk_health(d.health, health[:]); text != "" {
				fact("", text)
			}
			if advice := ipc.disk_advice(&d); advice != .None {
				fact("", ipc.disk_advice_text(advice))
			}
		}
		title("Volumes")
		for &p, i in t.partitions {
			if p.block_size == 0 {
				continue
			}
			name: ui.Phrase
			ui.phrase_number(&name, u64(i))
			ui.phrase_add(&name, ":/")
			size(ui.phrase_text(&name), p.blocks * u64(p.block_size), "" if p.writable else ", only to read")
			if p.doubt != .None {
				fact("", ipc.partition_doubt_text(p.doubt))
			}
			if p.failed > 0 {
				count("", u64(p.failed), " reads or writes failed")
			}
		}
	}
	screen, d := ipc.g_start.screen, ipc.desktop_read(g_desktop)
	title("Display")
	w, h := d.width if d.width > 0 else screen.width, d.height if d.height > 0 else screen.height
	if w > 0 && h > 0 {
		text = {}
		ui.phrase_number(&text, u64(w))
		ui.phrase_add(&text, " x ")
		ui.phrase_number(&text, u64(h))
		fact("Size", ui.phrase_text(&text))
	}
	fact("Driver", "the framebuffer of the firmware" if screen.direct else "virtio_gpu")
	if d.frames > 0 {
		count("Pictures", d.frames, "")
		count("Pixels", d.pixels_flushed / 1_000_000, " million")
		count("Last one took", u64(d.compose_last_us), " us")
		count("Longest", u64(d.compose_max_us), " us")
		count("Card needed", u64(d.flush_wait_last_us), " us")
	}
	title("Network")
	if app.g_net == nil {
		fact("", "There is no network card")
	}
	at := 0
	for name, line in net_line(&at) {
		if name != "clock" {
			fact(name, line)
		}
	}
}

@(private="file")
cpu_name :: proc "contextless" (t: ^ipc.Telemetry) -> string {
	first, end := 0, 0
	for end < len(t.cpu) && t.cpu[end] != 0 {
		end += 1
	}
	for first < end && t.cpu[first] == ' ' { // some makers fill it from the front
		first += 1
	}
	for end > first && t.cpu[end - 1] == ' ' {
		end -= 1
	}
	return string(t.cpu[first:end])
}

about_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	buttons: draw.Rect
	if area.h >= 4 * row_height(c) || g_row != .None { // or else there is only room for what one reads
		buttons = draw.split_bottom(area, row_height(c))
		draw.split_bottom(area, theme.GAP_IN)
	}
	half := draw.split_left(&buttons, (buttons.w - theme.GAP_OUT) / 2)
	draw.split_left(&buttons, theme.GAP_OUT)
	for row in rows_of(.About) {
		r := half if row == .Restart else buttons
		r = {r.x, r.y + theme.GAP_IN, r.w, max(r.h - theme.GAP_IN, 0)}
		draw.rounded_rect(c.surface, r, theme.RADIUS, theme.HOVER if row == g_row else theme.SURFACE)
		if row == g_row {
			draw.stroke(c.surface, r, 1, theme.ACCENT)
		}
		if ui.button(c, r, "Restart.." if row == .Restart else "Power off..") {
			g_asks = row
		}
	}
	facts_find()
	g_facts_seen.count = g_fact_count
	rows, _ := ui.list(c, area^, &g_facts_seen)
	for r, i in ui.list_row(&rows) {
		f, r := &g_facts[i], r
		name := ui.phrase_text(&f.name)
		if f.is_title {
			ui.label(c, r, name, theme.ACCENT)
			continue
		}
		width := ui.columns(c, NAME_COLUMNS if !is_narrow(c, r.w) else ui.text_columns(name) + 1)
		ui.label(c, draw.split_left(&r, min(width, r.w)), name, theme.MUTED_HI)
		ui.label(c, r, ui.phrase_text(&f.text))
	}
}