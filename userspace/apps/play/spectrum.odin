package play

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

// The notes that are heard now, as bars. They come from the stream to the mixer, so they are in step with the sound
// and cost no second look at the file.

SPECTRUM_US :: u64(33_000) // our choice: between two pictures of it
FALL_US     :: 700_000 // our choice: from the top to nothing
CAP_US      :: 2_500_000 // the same for the lines above the bars
BAR_WIDTH   :: 8 // pixels, our choice
BAR_GAP     :: 2

g_fourier: Fourier
g_spectrum_hidden: bool
g_spectrum_seen: bool // it is in the last picture
g_bars, g_caps: [BANDS_MOST]f32 // how high each is, up to 1
g_bars_us: u64 // when that was

// If nothing plays, but some bars are still on their way down.
spectrum_falls :: proc "contextless" () -> bool {
	if !g_spectrum_seen || g_playing {
		return false
	}
	for cap, i in g_caps {
		if cap > 0 || g_bars[i] > 0 {
			return true
		}
	}
	return false
}

@(private = "file")
bars_update :: proc "contextless" (count: int) {
	@(static) levels: [BANDS_MOST]f32
	now := ipc.now_us()
	passed := f32(min(now - g_bars_us, 1_000_000))
	g_bars_us = now
	fresh := g_playing && !sound_low() // the sound comes first
	if fresh {
		f := &g_fourier
		fourier_open(f, count, ipc.AUDIO_RATE)
		stream, heard := app.g_sound, ipc.audio_heard(app.g_sound)
		for &point, i in f.points {
			frame := stream.frames[(heard + ipc.STREAM_FRAMES - FFT_SIZE / 2 + u64(i)) % ipc.STREAM_FRAMES]
			point = [2]f32{f32(frame.x), f32(frame.y)} * (f.window[i] / 0x8000)
		}
		fourier_run(f)
		bands_read(f, levels[:count])
	}
	for i in 0 ..< BANDS_MOST {
		level := levels[i] if fresh && i < count else 0
		g_bars[i] = max(level, g_bars[i] - passed / FALL_US, 0)
		g_caps[i] = max(g_bars[i], g_caps[i] - passed / CAP_US, 0)
	}
}

spectrum_draw :: proc "contextless" (r: draw.Rect) {
	STEP :: BAR_WIDTH + BAR_GAP
	count := clamp((r.w + BAR_GAP) / STEP, 0, BANDS_MOST)
	if count == 0 || r.h < 2 * BAR_GAP {
		return
	}
	g_spectrum_seen = true
	bars_update(count)
	c := &g_ui
	step := max(r.w / count, STEP) // a wide window has wider bars
	left := r.x + (r.w - count * step + BAR_GAP) / 2
	room := r.h - 2 * BAR_GAP
	for i in 0 ..< count {
		x := left + i * step
		height := int(g_bars[i] * f32(room))
		draw.fill(c.surface, {x, r.y + r.h - height, step - BAR_GAP, height}, theme.ACCENT)
		cap := int(g_caps[i] * f32(room))
		draw.fill(c.surface, {x, r.y + r.h - cap - 2 * BAR_GAP, step - BAR_GAP, BAR_GAP}, theme.MUTED if cap > 0 else theme.BORDER)
	}
	draw.fill(c.surface, {left, r.y + r.h - 1, count * step - BAR_GAP, 1}, theme.BORDER)
}

// -- What a key has just changed --

OVERLAY_US :: u64(1_200_000) // our choice

Shown :: enum {
	Nothing,
	Place,
	Picture, // which one, more exactly
	Volume,
	Speed,
	Loop,
}

g_shown: Shown
g_shown_until: u64

overlay_show :: proc "contextless" (what: Shown) {
	if g_ready || what == .Volume || what == .Speed {
		g_shown, g_shown_until = what, ipc.now_us() + OVERLAY_US
	}
}

speed_text :: proc "contextless" (p: ^ui.Phrase) {
	ui.phrase_number(p, u64(g_speed / 4))
	@(static, rodata) PARTS := [4]string{"x", ".25x", ".5x", ".75x"}
	ui.phrase_add(p, PARTS[g_speed % 4])
}

// On top of what is there, which can still be seen through it. The title of a track is above, so there it is below.
overlay_draw :: proc "contextless" (r: draw.Rect) {
	if g_shown == .Nothing {
		return
	}
	c := &g_ui
	p: ui.Phrase
	part, whole := u64(0), u64(0)
	switch g_shown {
	case .Nothing:
	case .Place, .Picture:
		part, whole = place_now(), place_end()
		time_text(&p, part)
		if g_shown == .Picture {
			ui.phrase_add(&p, ".")
			ui.phrase_number(&p, part % ipc.AUDIO_RATE * 1000 / ipc.AUDIO_RATE, 3)
		}
		if whole != 0 {
			ui.phrase_add(&p, " / ")
			time_text(&p, whole)
		}
	case .Volume:
		part, whole = u64(g_volume), 100
		ui.phrase_add(&p, "Volume ")
		ui.phrase_number(&p, part)
		ui.phrase_add(&p, "%")
	case .Speed:
		part, whole = u64(g_speed - SPEED_LEAST), SPEED_MOST - SPEED_LEAST
		ui.phrase_add(&p, "Speed ")
		speed_text(&p)
	case .Loop:
		if g_looping {
			start, end := loop_part()
			ui.phrase_add(&p, "Loop ")
			time_text(&p, start)
			ui.phrase_add(&p, " - ")
			if track_end := place_end(); track_end != 0 || g_marks[1].set {
				time_text(&p, min(end, track_end) if track_end != 0 else end)
			} else {
				ui.phrase_add(&p, "end")
			}
		} else {
			ui.phrase_add(&p, "Loop off")
		}
	}
	text := ui.phrase_text(&p)
	line := ui.line_height(c)
	w := max(ui.columns(c, ui.text_columns(text)), ui.columns(c, 20)) + 4 * theme.PADDING
	h := line + 2 * theme.PADDING + (theme.GAP_OUT + theme.GAP_IN if whole != 0 else 0)
	w = min(w, r.w)
	if w <= 0 || h > r.h {
		return
	}
	box := draw.Rect{r.x + (r.w - w) / 2, 0, w, h}
	gap := min(theme.GAP_OUT, r.h - h)
	box.y = r.y + gap if video_shown() else r.y + r.h - h - gap
	glass_draw(box)
	box = draw.inset(box, theme.PADDING)
	ui.label(c, ui.line_take(c, &box), text, theme.FG_HI, .Center)
	if whole != 0 {
		box = draw.inset(box, theme.PADDING)
		ui.meter(c, {box.x, box.y + box.h - theme.GAP_IN + theme.PADDING, box.w, theme.GAP_IN}, part, whole, theme.ACCENT)
	}
}

@(private = "file")
glass_draw :: proc "contextless" (r: draw.Rect) {
	@(static) row: [1024]u32 // it stands for all rows
	w := min(r.w, len(row))
	for &pixel in row[:w] {
		pixel = 230 << 24 | theme.HOVER // our choice
	}
	draw.blit_glass(g_ui.surface, r.x, r.y, draw.surface(raw_data(row[:]), 0, w, r.h), {0, 0, w, r.h}, theme.RADIUS)
}
