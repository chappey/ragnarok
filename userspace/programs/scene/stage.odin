package scene

import "lib:draw/gpu"
import "lib:math"

// What is there to see, and how a picture of it is drawn. Knows nothing of a window.

ITEMS_MOST   :: 256 // our choice: parts of a model, or things in a scene of our own
SHADOW_SIDE  :: 512 // our choice, pixels: the picture that the sun has
FADE         :: 0.85 // our choice, radians: how far to each side the camera sees from top to bottom
#assert(ITEMS_MOST >= gpu.PARTS_MOST)

Layer :: enum u8 {
	Solid,
	Two_Sided,
	Clear, // drawn last
}

Item :: struct {
	vertices, indices: gpu.Buffer,
	material:          gpu.Material,
	texture:           gpu.Texture,
	place:             gpu.Mat4,
	axis:              gpu.Vec3, // that it turns about
	speed:             f32, // radians in a second
	floats:            f32, // up and down by that much
	layer:             Layer,
	casts:             bool, // a shadow
}

Stage :: struct {
	name:        string,
	is_file:     bool,
	turns:       f32, // radians in a second that the camera goes around it
	items:       [ITEMS_MOST]Item,
	item_count:  int,
	target:      gpu.Vec3, // what the camera looks at first
	distance:    f32,
	yaw, pitch:  f32,
	center:      gpu.Vec3, // of what has shadows
	radius:      f32, // of that
	to_sun:      gpu.Vec3,
	sun:         gpu.Vec3,
	sky, ground: gpu.Vec3,
	horizon:     gpu.Vec3, // as light
	zenith_color, horizon_color, ground_color: gpu.Vec3, // behind everything, as they are on the screen
	fog:         f32,
}

Mode :: enum u8 {
	Pbr,
	Phong,
	Gouraud,
	Flat,
	Normals,
	Depth,
}

@(rodata)
mode_names := [Mode]string {
	.Pbr     = "PBR",
	.Phong   = "Phong",
	.Gouraud = "Gouraud",
	.Flat    = "Flat",
	.Normals = "Normals",
	.Depth   = "Depth",
}

Options :: struct {
	mode:      Mode,
	wireframe: bool,
	no_shadow: bool,
	no_cull:   bool,
}

Camera :: struct {
	target:               gpu.Vec3,
	yaw, pitch, distance: f32,
}

// What is made once, and stays whatever is shown
Studio :: struct {
	pipelines:    [Mode][Layer][2]gpu.Pipeline, // without and with culling of backs
	wires:        [2]gpu.Pipeline,
	shadow:       [2]gpu.Pipeline, // the same
	shadow_map:   gpu.Target,
	frame:        gpu.Buffer, // of the camera
	sun_frame:    gpu.Buffer,
	screen:       gpu.Target,
	sky_rows:     [gpu.SIDE_MOST]u32,
	cmds:         [ITEMS_MOST * 8 + 64]gpu.Cmd,
	list:         gpu.Cmd_List,
}

studio_open :: proc "contextless" (c: ^gpu.Context, s: ^Studio) -> (error: gpu.Error) {
	SHADINGS :: [Mode]gpu.Shading {
		.Pbr     = .Metallic_Roughness,
		.Phong   = .Blinn_Phong,
		.Gouraud = .Gouraud,
		.Flat    = .Flat,
		.Normals = .Normals,
		.Depth   = .Depth,
	}
	shadings := SHADINGS
	for shading, mode in shadings {
		for layer in Layer {
			for culls in 0 ..= 1 {
				s.pipelines[mode][layer][culls] = gpu.pipeline_make(c, {
					shading        = shading,
					cull           = .Back if culls == 1 && layer == .Solid else .None,
					blend          = layer == .Clear,
					no_depth_write = layer == .Clear,
				}) or_return
			}
		}
	}
	for &wires, culls in s.wires {
		wires = gpu.pipeline_make(c, {shading = .Gouraud, wireframe = true, cull = .Back if culls == 1 else .None}) or_return
	}
	for &shadow, culls in s.shadow {
		shadow = gpu.pipeline_make(c, {shading = .Shadow_Pass, cull = .Back if culls == 1 else .None, depth_bias = 1.5}) or_return
	}
	s.shadow_map = gpu.target_make(c, SHADOW_SIDE, SHADOW_SIDE) or_return
	s.screen = gpu.target_make(c, gpu.BLOCK, gpu.BLOCK) or_return // it gets its size with each picture
	nothing: gpu.Frame
	s.frame = gpu.buffer_make(c, &nothing) or_return
	s.sun_frame = gpu.buffer_make(c, &nothing) or_return
	s.list.items = s.cmds[:]
	return
}

camera_eye :: proc "contextless" (camera: ^Camera) -> gpu.Vec3 {
	up, along := math.sincos(camera.pitch)
	side, front := math.sincos(camera.yaw)
	return camera.target + gpu.Vec3{along * side, up, along * front} * camera.distance
}

item_place :: proc "contextless" (item: ^Item, seconds: f32) -> gpu.Mat4 {
	if item.speed == 0 && item.floats == 0 {
		return item.place
	}
	up := gpu.Vec3{0, item.floats * math.sin(seconds * 1.1), 0}
	return gpu.translate(up) * item.place * gpu.rotate(item.axis, seconds * item.speed)
}

// Draws all of it into `pixels`, as it is after so many seconds.
stage_draw :: proc "contextless" (c: ^gpu.Context, s: ^Studio, stage: ^Stage, camera: ^Camera, o: Options, seconds: f32, pixels: []u32, width, height: int, depth: []i32) -> gpu.Error {
	gpu.target_update(c, s.screen, width, height, pixels, depth) or_return
	eye := camera_eye(camera)
	near, far := max(camera.distance * 0.02, 0.05), max(camera.distance * 6, stage.radius * 12)
	projection := gpu.perspective(FADE, f32(width) / f32(height), near, far)
	view := gpu.look_at(eye, camera.target, {0, 1, 0})
	shadows := !o.no_shadow && !o.wireframe && o.mode != .Normals && o.mode != .Depth && stage.radius > 0

	l := &s.list
	gpu.begin(l)
	frame := gpu.Frame {
		view_projection = projection * view,
		eye             = eye,
		to_sun          = stage.to_sun,
		sun             = stage.sun,
		sky             = stage.sky,
		ground          = stage.ground,
		horizon         = stage.horizon,
		fog_color       = stage.horizon_color,
		fog_density     = stage.fog if o.mode != .Normals && o.mode != .Depth else 0,
	}
	if shadows {
		r := stage.radius
		sun_view := gpu.look_at(stage.center + stage.to_sun * (3 * r), stage.center, {0, 1, 0} if abs(stage.to_sun.y) < 0.99 else {1, 0, 0})
		frame.shadows = s.shadow_map
		frame.shadow_matrix = gpu.orthographic(-r, r, -r, r, r, 5 * r) * sun_view
		sun_frame := gpu.Frame{view_projection = frame.shadow_matrix}
		gpu.buffer_update(c, s.sun_frame, &sun_frame) or_return
		gpu.begin_pass(l, s.shadow_map)
		gpu.set_uniforms(l, s.sun_frame)
		for &item in stage.items[:stage.item_count] {
			if item.casts {
				gpu.set_pipeline(l, s.shadow[int(item.layer == .Solid)]) // of a closed body the sun only sees fronts
				gpu.set_uniforms(l, gpu.Uniforms{model = item_place(&item, seconds)})
				gpu.draw_indexed(l, item.vertices, item.indices)
			}
		}
		gpu.end_pass(l)
	}
	gpu.buffer_update(c, s.frame, &frame) or_return
	sky_paint(s.sky_rows[:height], stage, camera.pitch, o)
	gpu.begin_pass(l, s.screen, clear_rows = s.sky_rows[:height])
	gpu.set_uniforms(l, s.frame)
	for layer in Layer {
		gpu.set_pipeline(l, s.wires[int(!o.no_cull && layer == .Solid)] if o.wireframe else s.pipelines[o.mode][layer][int(!o.no_cull)])
		for &item in stage.items[:stage.item_count] {
			if item.layer == layer {
				gpu.set_uniforms(l, gpu.Uniforms{item_place(&item, seconds), item.material})
				gpu.set_texture(l, item.texture)
				gpu.draw_indexed(l, item.vertices, item.indices)
			}
		}
	}
	gpu.end_pass(l)
	return gpu.submit(c, l)
}

// The sky by how high a row looks. The camera never leans to a side, so all of a row is of one color.
sky_paint :: proc "contextless" (rows: []u32, stage: ^Stage, pitch: f32, o: Options) {
	if o.wireframe || o.mode == .Normals || o.mode == .Depth {
		for &row in rows {
			row = 0x0B0E14
		}
		return
	}
	half := math.tan(f32(FADE) / 2)
	for &row, y in rows {
		up := (1 - 2 * (f32(y) + 0.5) / f32(len(rows))) * half
		height := math.atan(up) - pitch // the camera looks down by its pitch
		color := stage.ground_color
		if height > 0 {
			t := min(height / 0.9, 1)
			color = math.lerp(stage.horizon_color, stage.zenith_color, 1 - (1 - t) * (1 - t))
		} else {
			color = math.lerp(stage.horizon_color, stage.ground_color, min(-height * 4, 1))
		}
		row = color_word(color)
	}
}

color_word :: proc "contextless" (color: gpu.Vec3) -> (word: u32) {
	for part in color {
		word = word << 8 | u32(clamp(part, 0, 1) * 255 + 0.5)
	}
	return
}
