/*
Shows 3D models, and three scenes of its own that try out lib:draw/gpu. [doc:services/78-scene#78]

  scene.odin     the window, the keys and the mouse, and what is written over the picture
  stage.odin     what is there to see, and how it is drawn
  showcase.odin  the scenes that need no file
  textures.odin  their surfaces
  file.odin      a model from a file
*/
package scene

import "base:intrinsics"
import "lib:draw"
import "lib:draw/font"
import "lib:draw/gpu"
import "lib:fmt"
import "lib:ipc"
import "lib:math"
import "lib:sys"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

CONTEXT_BYTES :: 27 << 20 // our choice, for models and textures. Without a card, the backend needs its own besides
PICTURE_US    :: 1_000_000 / 60 // our choice: no more pictures than that
PIXELS_MOST   :: 2560 * 1440 // our choice: a larger window gets half of its pixels, for the memory that a task has
RATES_US      :: 500_000 // our choice: numbers that change with every picture cannot be read

// HID Usage Tables 1.7, 10
USAGE_A     :: 0x04
USAGE_D     :: 0x07
USAGE_E     :: 0x08
USAGE_Q     :: 0x14
USAGE_S     :: 0x16
USAGE_W     :: 0x1A
USAGE_RIGHT :: 0x4F
USAGE_LEFT  :: 0x50
USAGE_DOWN  :: 0x51
USAGE_UP    :: 0x52

BUTTON_LEFT  :: 1
BUTTON_RIGHT :: 2

g_context: gpu.Context
g_studio: Studio
g_stage: Stage
g_camera: Camera
g_options: Options
g_common: gpu.Memory_Mark // what stays when the scene changes
g_show: Show
g_copies := 1
g_seconds: f32 // that the scene has moved for
g_paused: bool
g_half: bool // half of the pixels in each direction
g_hides: bool // what is written over the picture
g_due := true // something is different
g_full: ipc.Buffer // the picture before it is shown
g_small: ipc.Buffer // the same with half of the pixels
g_depth: ipc.Buffer
g_down: [256]bool // keys, by usage
g_buttons: [4]bool
g_pointer: [2]int
g_note: string // why a file cannot be shown

// For the numbers
g_rates: struct {
	since_us:  u64,
	last_us:   u64, // when the last picture was done
	pictures:  int,
	triangles: int,
	fps:       f32,
	per_second: int,
	stats:     gpu.Stats,
}

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "scene")
	ipc.drop_accept(.Reads)
	link := app.card_link()
	bytes := CONTEXT_BYTES + (gpu.SOFT_BYTES if link.channel == nil else 0)
	memory := ipc.memory_new(bytes)
	if gpu.open(&g_context, memory[:bytes], ipc.now_us, link) != .None || studio_open(&g_context, &g_studio) != .None {
		ipc.exit("Not enough memory")
	}
	work := ipc.memory_new(TEXTURE_SIDE * TEXTURE_SIDE * size_of(u32))
	if textures_make(&g_context, ([^]u32)(work)[:TEXTURE_SIDE * TEXTURE_SIDE]) != .None {
		ipc.exit("Not enough memory")
	}
	ipc.memory_free(work, TEXTURE_SIDE * TEXTURE_SIDE * size_of(u32))
	g_common = gpu.mark(&g_context)
	if !file_show() {
		show_begin(.Monument)
	}

	before_us := ipc.now_us()
	for {
		for event, key in app.next() {
			event_take(event, key)
		}
		now_us := ipc.now_us()
		passed := min(f32(now_us - before_us) / 1e6, 0.1) // after a pause nothing jumps
		before_us = now_us
		flies := camera_fly(passed)
		moves := !g_paused
		// The window manager has not taken the last picture yet, or nobody looks. Another one would be for nothing.
		is_taken := intrinsics.atomic_load(&ipc.g_window.changed) == 0
		if moves && is_taken {
			g_seconds += passed
			g_camera.yaw += g_stage.turns * passed
		}
		if is_taken && (moves || flies || g_due) || app.is_picture_due() {
			g_due = !picture_draw()
		}
		app.wait(now_us + PICTURE_US if moves || flies || g_due else 0)
	}
}

show_begin :: proc "contextless" (show: Show) {
	VERTICES :: gpu.VERTICES_MOST
	INDICES  :: 6 * 16384
	BYTES    :: VERTICES * size_of(gpu.Vertex) + INDICES * size_of(u32)
	gpu.release(&g_context, g_common)
	memory := ipc.memory_new(BYTES)
	mesh := gpu.Mesh {
		vertices = ([^]gpu.Vertex)(memory)[:VERTICES],
		indices  = ([^]u32)(memory[VERTICES * size_of(gpu.Vertex):])[:INDICES],
	}
	if stage_make(&g_context, &g_stage, show, &mesh, g_copies) != .None {
		g_note = "There is no memory for all of it"
	}
	ipc.memory_free(memory, BYTES)
	g_show = show
	stage_shown()
}

// After another one was made
stage_shown :: proc "contextless" () {
	title: [128]u8
	ipc.window_title(fmt.bprintf(title[:], "%s - scene", g_stage.name))
	camera_reset()
}

camera_reset :: proc "contextless" () {
	g_camera = {g_stage.target, g_stage.yaw, g_stage.pitch, g_stage.distance}
	g_due = true
}

// -- What the user does --

event_take :: proc "contextless" (event: ipc.Event, key: keys.Key) {
	#partial switch event.kind {
	case .Key:
		g_down[event.code] = event.down
		if event.down && !is_flying() {
			key_take(key)
		}
	case .Blur:
		g_down, g_buttons = {}, {}
	case .Button:
		if int(event.code) < len(g_buttons) {
			g_buttons[event.code] = event.down
		}
		g_pointer = {int(event.x), int(event.y)}
	case .Motion:
		at := [2]int{int(event.x), int(event.y)}
		moved := at - g_pointer
		g_pointer = at
		if g_buttons[BUTTON_LEFT] {
			TURN :: 0.007 // our choice, radians for a pixel
			g_camera.yaw -= f32(moved.x) * TURN
			g_camera.pitch = clamp(g_camera.pitch + f32(moved.y) * TURN, -1.5, 1.5)
			g_due = true
		} else if g_buttons[BUTTON_RIGHT] {
			// What is under the pointer stays there, as far away as the target is.
			step := 2 * math.tan(f32(FADE) / 2) * g_camera.distance / f32(max(app.g_target.height, 1))
			camera_move({f32(-moved.x) * step, f32(moved.y) * step, 0})
		}
	case .Wheel:
		g_camera.distance = clamp(g_camera.distance * math.pow(f32(0.88), f32(event.y)), g_stage.distance * 0.05, g_stage.distance * 2.5) // before the mountains
		g_due = true
	case .Drop:
		app.dropped_take()
		file_show()
	}
}

key_take :: proc "contextless" (key: keys.Key) {
	switch key {
	case '1', '2', '3':
		g_note = ""
		show_begin(Show(key - '1'))
	case '+', '=', '-':
		if g_show == .Torus && !g_stage.is_file {
			g_copies = clamp(g_copies + (-1 if key == '-' else 1), 0, COPIES_MOST)
			show_begin(.Torus)
		}
	case 'w': g_options.wireframe = !g_options.wireframe
	case 's': g_options.no_shadow = !g_options.no_shadow
	case 'm': g_options.mode = Mode((int(g_options.mode) + 1) % len(Mode))
	case 'c': g_options.no_cull = !g_options.no_cull
	case 'x': g_half = !g_half
	case 'h': g_hides = !g_hides
	case 'r': camera_reset()
	case ' ': g_paused = !g_paused
	case:     return
	}
	g_due = true
}

// The letters switch things on and off, so they only move the camera while the right button or Shift is down.
is_flying :: proc "contextless" () -> bool {
	return g_buttons[BUTTON_RIGHT] || app.shift_held()
}

// Whether a key that moves the camera is down
camera_fly :: proc "contextless" (seconds: f32) -> bool {
	along :: proc "contextless" (ahead, back: int) -> f32 {
		return f32(int(g_down[ahead]) - int(g_down[back]))
	}
	by := gpu.Vec3{along(USAGE_RIGHT, USAGE_LEFT), 0, along(USAGE_UP, USAGE_DOWN)}
	if is_flying() {
		by += {along(USAGE_D, USAGE_A), along(USAGE_E, USAGE_Q), along(USAGE_W, USAGE_S)}
	}
	if by == 0 {
		return false
	}
	camera_move(by * (g_stage.distance * 0.7 * seconds)) // our choice: once across the scene in some two seconds
	return true
}

// To the right, up and ahead, as it looks. It never leaves the scene for good.
camera_move :: proc "contextless" (by: gpu.Vec3) {
	ahead := math.normalize(g_camera.target - camera_eye(&g_camera))
	right := math.normalize(math.cross(ahead, gpu.Vec3{0, 1, 0}))
	up := math.cross(right, ahead)
	most := g_stage.distance * 3
	to := g_camera.target + right * by.x + up * by.y + ahead * by.z
	g_camera.target = math.clamp_each(to, g_stage.target - most, g_stage.target + most)
	g_due = true
}

// -- The picture --

picture_draw :: proc "contextless" () -> bool {
	if _, ok := app.picture_begin(); !ok {
		return false
	}
	width, height := app.g_target.width, app.g_target.height
	if width > gpu.SIDE_MOST || height > gpu.SIDE_MOST {
		return true
	}
	ipc.buffer_fit(&g_full, width * height)
	full := draw.surface(g_full.pixels, width, width, height)
	began_us := ipc.now_us()
	w, h, pixels := width, height, g_full.pixels
	if g_half || width * height > PIXELS_MOST {
		w, h = max(width / 2, 1), max(height / 2, 1)
		ipc.buffer_fit(&g_small, w * h)
		pixels = g_small.pixels
	}
	error := stage_draw(&g_context, &g_studio, &g_stage, &g_camera, g_options, g_seconds, pixels[:w * h], w, h, depth_fit(w, h))
	if error == .No_Card { // from now on we draw by ourselves
		bytes := gpu.soften_bytes(&g_context)
		gpu.soften(&g_context, ipc.memory_new(bytes)[:bytes])
		error = stage_draw(&g_context, &g_studio, &g_stage, &g_camera, g_options, g_seconds, pixels[:w * h], w, h, depth_fit(w, h))
	}
	if error != .None {
		draw.fill(full, full.clip, theme.BG)
		g_note = "This cannot be drawn"
	} else if w != width || h != height {
		draw.stretch(full, full.clip, draw.surface(pixels, w, w, h), {0, 0, w, h})
	}
	rates_note(began_us)
	if !g_hides {
		numbers_draw(full, w, h)
	}
	if g_note != "" {
		text_draw(full, theme.PADDING * 2, height - app.g_grid.renderer.height - theme.PADDING, g_note, theme.WARN)
	}
	sys.pixels_copy(app.g_target.pixels, g_full.pixels, width * height)
	app.picture_show(0, height)
	return true
}

// Memory for the depth of a picture, which only the processor needs
depth_fit :: proc "contextless" (width, height: int) -> []i32 {
	if g_context.backend == .Hardware {
		return nil
	}
	count := gpu.target_depth_count(width, height)
	ipc.buffer_fit(&g_depth, count)
	return ([^]i32)(g_depth.pixels)[:count]
}

rates_note :: proc "contextless" (began_us: u64) {
	r := &g_rates
	stood := began_us - r.last_us > RATES_US // a single picture after a while, which says nothing about how many there can be
	r.last_us = ipc.now_us()
	if stood {
		r.since_us, r.pictures, r.triangles, r.stats = r.last_us, 0, 0, g_context.stats
		return
	}
	r.pictures += 1
	r.triangles += g_context.stats.triangles_in
	if passed := r.last_us - r.since_us; passed >= RATES_US {
		r.fps = f32(r.pictures) * 1e6 / f32(passed)
		r.per_second = int(f32(r.triangles) * 1e6 / f32(passed))
		r.since_us, r.pictures, r.triangles, r.stats = r.last_us, 0, 0, g_context.stats
	}
}

numbers_draw :: proc "contextless" (to: draw.Surface, width, height: int) {
	r := &app.g_grid.renderer
	if !font.text_resize(r, ipc.window_text_size()) {
		return
	}
	s := &g_context.stats
	timed := g_rates.stats if g_rates.stats.total_us != 0 else s^
	lines: [6][96]u8
	texts: [8]string
	o := g_options
	texts[0] = fmt.bprintf(lines[0][:], "%s  %s%s%s%s", g_stage.name, mode_names[o.mode], "  wireframe" if o.wireframe else "", "" if !o.no_shadow else "  no shadows", "" if !o.no_cull else "  no culling")
	texts[1] = fmt.bprintf(lines[1][:], "%i.%i FPS  %i x %i%s", int(g_rates.fps), int(g_rates.fps * 10) % 10, width, height, "  paused" if g_paused else "")
	texts[2] = fmt.bprintf(lines[2][:], "%i of %i triangles", s.triangles_drawn, s.triangles_in)
	texts[3] = fmt.bprintf(lines[3][:], "%i thousand triangles/s", g_rates.per_second / 1000)
	texts[4] = fmt.bprintf(lines[4][:], "vertices %i.%i ms  shadows %i.%i ms", timed.transform_us / 1000, timed.transform_us / 100 % 10, timed.shadow_us / 1000, timed.shadow_us / 100 % 10)
	if g_context.backend == .Hardware {
		texts[4] = "drawn by the graphics card"
	}
	texts[5] = fmt.bprintf(lines[5][:], "pixels %i.%i ms  all %i.%i ms", timed.raster_us / 1000, timed.raster_us / 100 % 10, timed.total_us / 1000, timed.total_us / 100 % 10)
	texts[6] = "1 2 3 scene  m light  w wires  s shadows"
	texts[7] = "c x r h Space  Shift+WASD QE fly"
	KEYS :: 6 // the lines from here on
	columns := 0
	for text in texts {
		columns = max(columns, len(text))
	}
	box := draw.Rect{theme.PADDING, theme.PADDING, columns * r.width + 2 * theme.PADDING, len(texts) * r.height + 2 * theme.PADDING}
	if box.x + box.w > to.width || to.height < 5 * box.h / 2 { // only the rate in a small window
		text_draw(to, theme.PADDING, theme.PADDING, texts[1], theme.WHITE)
		return
	}
	darken(to, box)
	for text, i in texts {
		text_draw(to, box.x + theme.PADDING, box.y + theme.PADDING + i * r.height, text, 0x9AA3B2 if i >= KEYS else theme.WHITE)
	}
}

// To three eighths, so that light text can be read on it
darken :: proc "contextless" (to: draw.Surface, r: draw.Rect) {
	part := draw.intersect(r, to.clip)
	for y in part.y ..< part.y + part.h {
		for &pixel in to.pixels[y * to.pitch + part.x:][:part.w] {
			pixel = pixel >> 2 & 0x3F3F3F + pixel >> 3 & 0x1F1F1F
		}
	}
}

text_draw :: proc "contextless" (to: draw.Surface, x, y: int, text: string, color: u32) {
	r := &app.g_grid.renderer
	at := x
	for character in text {
		font.ink_put(r, to, at, y, character, color, 0)
		at += r.width
	}
}
