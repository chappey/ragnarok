package tests

import "base:runtime"
import "core:math"
import "core:mem"
import "core:testing"
import "lib:gpu"
import "lib:ipc"
import service "../userspace/programs/gpu"

/*
The service with the graphics card, against a model of one. The model does what the kernel does with each command, and checks
of all words that nothing is named that is not there. A resource begins with the color DIRTY, for what somebody else has left
there, and it is what a Get brings back until it is cleared. Services 97
*/

@(private="file")
DIRTY :: 0x00DE_AD01

@(private="file")
Model_Resource :: struct {
	made:  ipc.Gpu_Made,
	color: u32,
}

@(private="file")
Model :: struct {
	card:      ^ipc.Gpu_Card,
	resources: map[u32]Model_Resource,
	objects:   map[u32]u32, // the resource of each view and surface, or 0
	target:    u32,
	draws:     int,
	fragment:  u32, // the shader that is bound, and how many views there are for it
	views:     int,
	wrong:     string, // the first thing that a card would not have taken
	is_dead:   bool, // it does nothing any more, and says that all is well
}

@(private="file")
g_model: Model
@(private="file")
g_channels: [2]^gpu.Channel

@(private="file")
model_send :: proc "contextless" () -> bool {
	context = g_context
	m := &g_model
	for &c in m.card.commands[:m.card.count] {
		if m.is_dead && c.op != .Reset {
			continue
		}
		r, there := &m.resources[c.resource]
		switch c.op {
		case .None: model_wrong("none")
		case .Reset:
			clear(&m.resources)
			clear(&m.objects)
			m.is_dead = false
		case .Create:
			made, ok := ipc.gpu_make_check(&c)
			if !ok || there || c.resource < ipc.GPU_RESOURCE_FIRST || c.resource >= ipc.GPU_RESOURCE_FIRST + ipc.GPU_RESOURCES_MOST {
				model_wrong("create")
			}
			m.resources[c.resource] = {made, DIRTY}
		case .Release:
			if !there {
				model_wrong("release")
			}
			for object, resource in m.objects {
				if resource == c.resource && object != 0 {
					model_wrong("a view that outlives its resource")
				}
			}
			delete_key(&m.resources, c.resource)
		case .Put, .Get:
			if !there || !ipc.gpu_move_check(&c, r.made, m.card.data_bytes) {
				model_wrong("move")
				break
			}
			if c.op == .Get {
				pixels := ([^]u32)(([^]u8)(&m.card.data)[c.at:])
				for i in 0 ..< c.width * c.height {
					pixels[i] = r.color
				}
			}
		case .Submit: model_words(m.card.words.words[c.at:][:c.count])
		}
	}
	return m.wrong == ""
}

@(private="file")
g_context: runtime.Context

@(private="file")
model_wrong :: proc(what: string) {
	if g_model.wrong == "" {
		g_model.wrong = what
	}
}

@(private="file")
model_words :: proc(words: []u32) {
	m := &g_model
	for at := 0; at < len(words); {
		head, length := words[at], int(words[at] >> 16)
		if at + 1 + length > len(words) {
			model_wrong("words that end too early")
			return
		}
		w := words[at + 1:][:length]
		at += 1 + length
		#partial switch service.Virgl(head & 0xFF) {
		case .Create_Object:
			resource: u32
			#partial switch service.Object(head >> 8 & 0xFF) {
			case .Sampler_View, .Surface:
				resource = w[1]
				if resource not_in m.resources || m.resources[resource].made.format != ipc.Gpu_Format(w[2]) {
					model_wrong("a view of nothing")
				}
			}
			if w[0] in m.objects {
				model_wrong("a handle twice")
			}
			m.objects[w[0]] = resource
		case .Destroy_Object:
			if w[0] not_in m.objects {
				model_wrong("destroy")
			}
			delete_key(&m.objects, w[0])
		case .Bind_Object, .Bind_Shader:
			if w[0] not_in m.objects {
				model_wrong("bind")
			}
			if service.Virgl(head & 0xFF) == .Bind_Shader && w[1] == service.FRAGMENT_STAGE {
				m.fragment = w[0]
			}
		case .Set_Framebuffer:
			m.target = 0
			for handle, i in w[1:] {
				if handle != 0 && handle not_in m.objects {
					model_wrong("framebuffer")
				}
				if i == 1 || w[1] == handle && i == 0 && w[0] == 0 {
					m.target = m.objects[handle]
				}
			}
		case .Set_Sampler_Views:
			for handle in w[2:] {
				if handle not_in m.objects || m.objects[handle] == m.target { // what is drawn into cannot be looked at
					model_wrong("sampler view")
				}
			}
			m.views = int(w[1]) + len(w) - 2 // all behind them are taken away
		case .Clear:
			if r, there := &m.resources[m.target]; there && w[0] & 4 != 0 {
				r.color = u32(math.round(transmute(f32)w[1] * 255)) << 16 | u32(math.round(transmute(f32)w[2] * 255)) << 8 | u32(math.round(transmute(f32)w[3] * 255))
			}
		case .Set_Vertex_Buffers:
			if w[2] not_in m.resources {
				model_wrong("vertices")
			}
		case .Set_Index_Buffer:
			if w[0] not_in m.resources {
				model_wrong("indices")
			}
		case .Draw:
			m.draws += 1
			#partial switch service.Fragment_Shader(m.fragment - u32(service.Handle.Fragment_Shader)) {
			case .Nothing:
			case .Rows:
				if m.views < 1 {
					model_wrong("no picture for the rows")
				}
			case:
				if m.views != 2 {
					model_wrong("a texture without the picture of the sun")
				}
			}
		}
	}
}

@(private="file")
service_open :: proc(t: ^testing.T) {
	g_context = context
	DATA :: 1 << 20
	card_memory, _ := mem.make_aligned([]u8, size_of(ipc.Gpu_Card) + DATA, 4096)
	card := (^ipc.Gpu_Card)(raw_data(card_memory))
	card.data_bytes = DATA
	g_model = {card = card}
	service.g_clients, service.g_things = {}, {}
	service.g_work = {card = card, data = ([^]u8)(&card.data), most = DATA, send = model_send}
	for &channel, i in g_channels {
		channel_memory, _ := mem.make_aligned([]u8, gpu.CHANNEL_BYTES, 4096)
		channel = (^gpu.Channel)(raw_data(channel_memory))
		service.g_clients[i] = {channel = channel, id = u32(i + 1), data = DATA - service.ANSWER_BYTES}
	}
	text := make([]u8, service.SHADER_BYTES_MOST)
	defer delete(text)
	testing.expect(t, service.card_setup(&service.g_work, text))
	testing.expect_value(t, g_model.wrong, "")
}

@(private="file")
service_close :: proc(t: ^testing.T) {
	testing.expect_value(t, g_model.wrong, "")
	for channel in g_channels {
		free(channel)
	}
	delete(g_model.resources)
	delete(g_model.objects)
	free(g_model.card)
}

@(private="file")
ask :: proc(client: int, orders: ..gpu.Order) -> gpu.Error {
	channel := g_channels[client]
	copy(channel.orders[:], orders)
	channel.count = u32(len(orders))
	error, _ := service.orders_do(client)
	return error
}

// What an order has made
@(private="file")
made_id :: proc(client: int, at := 0) -> u32 {
	return g_channels[client].orders[at].id
}

@(private="file")
data_u32 :: proc(client: int) -> [^]u32 {
	return ([^]u32)(gpu.channel_data(g_channels[client]))
}

@(private="file")
Things :: struct {
	target, vertices, indices, texture: u32,
}

// One triangle, a texture of one color, and something to draw into, all of it written
@(private="file")
things_make :: proc(t: ^testing.T, client: int) -> (x: Things) {
	testing.expect_value(t, ask(client,
		{op = .Make_Target, width = 16, height = 8},
		{op = .Make_Buffer, kind = u32(gpu.Buffer_Kind.Vertex), count = 3},
		{op = .Make_Buffer, kind = u32(gpu.Buffer_Kind.Index), count = 3},
		{op = .Make_Texture, width = 4, height = 4}), gpu.Error.None)
	x = {made_id(client, 0), made_id(client, 1), made_id(client, 2), made_id(client, 3)}
	data := data_u32(client)
	for i in 0 ..< 256 {
		data[i] = 0
	}
	data[0], data[1], data[2] = 0, 1, 2
	testing.expect_value(t, ask(client,
		{op = .Write, id = x.indices, count = 12},
		{op = .Write, id = x.vertices, at = 256, count = 3 * size_of(gpu.Vertex)},
		{op = .Write, id = x.texture, at = 256, count = 64}), gpu.Error.None)
	return
}

@(private="file")
begin_order :: proc(x: Things) -> gpu.Order {
	return {op = .Begin, id = x.target, at = 512, clear_depth = 1}
}

@(private="file")
draw_order :: proc(x: Things) -> gpu.Order {
	return {op = .Draw, vertices = x.vertices, indices = x.indices, texture = x.texture, count = 3}
}

@(test)
gpu_service_draws :: proc(t: ^testing.T) {
	service_open(t)
	defer service_close(t)
	x := things_make(t, 0)
	before := g_model.draws
	for shading in gpu.Shading {
		for flags in ([]gpu.Order_Flags{{}, {.Cull_Back, .Blend}, {.Wireframe, .No_Depth_Test}}) {
			draw := draw_order(x)
			draw.shading, draw.flags, draw.depth_bias = u32(shading), flags, 2
			testing.expect_value(t, ask(0, begin_order(x), draw, draw, {op = .End}), gpu.Error.None)
		}
	}
	testing.expect_value(t, g_model.draws - before, 2 * 3 * len(gpu.Shading))

	// A picture of the sun, one that is looked at while it is drawn, and a color for each row
	testing.expect_value(t, ask(0, {op = .Make_Target, width = 32, height = 32, flags = {.Depth_Only}}), gpu.Error.None)
	sun := begin_order(x)
	sun.id = made_id(0)
	lit := begin_order(x)
	lit.shadows, lit.flags, lit.rows = sun.id, {.Rows}, 2048
	testing.expect_value(t, ask(0, sun, draw_order(x), {op = .End}, lit, draw_order(x), {op = .End}), gpu.Error.None)
	sun.shadows = sun.id
	testing.expect_value(t, ask(0, sun, draw_order(x), {op = .End}), gpu.Error.None)
}

@(test)
gpu_service_shows_nothing_of_others :: proc(t: ^testing.T) {
	service_open(t)
	defer service_close(t)
	x := things_make(t, 0)
	testing.expect_value(t, ask(0, gpu.Order{op = .Begin, id = x.target, at = 512, clear_color = 0x123456, clear_depth = 1}, {op = .End}, {op = .Read, id = x.target, at = 4096, count = 8}), gpu.Error.None)
	testing.expect_value(t, data_u32(0)[1024], 0x123456)

	// Every number of the one program, in the hands of the other
	for id in ([]u32{x.target, x.vertices, x.indices, x.texture}) {
		testing.expect_value(t, ask(1, {op = .Release, id = id}), gpu.Error.Bad_Handle)
		testing.expect_value(t, ask(1, {op = .Write, id = id, count = 4}), gpu.Error.Bad_Handle)
		testing.expect_value(t, ask(1, {op = .Read, id = id, count = 1}), gpu.Error.Bad_Handle)
		testing.expect_value(t, ask(1, {op = .Begin, id = id}), gpu.Error.Bad_Handle)
	}
	y := things_make(t, 1)
	theirs := []gpu.Order{draw_order(y), draw_order(y), draw_order(y)}
	theirs[0].vertices, theirs[1].indices, theirs[2].texture = x.vertices, x.indices, x.texture
	for draw in theirs {
		testing.expect_value(t, ask(1, begin_order(y), draw, {op = .End}), gpu.Error.Bad_Handle)
	}
	begin := begin_order(y)
	begin.shadows = x.target
	testing.expect_value(t, ask(1, begin, {op = .End}), gpu.Error.Bad_Handle)

	// It ends, and the same row of the table gets a new owner.
	service.client_forget(0)
	testing.expect_value(t, service.g_clients[0].rows, 0)
	testing.expect_value(t, ask(1, {op = .Make_Target, width = 16, height = 8}), gpu.Error.None)
	id := made_id(1)
	testing.expect(t, id != x.target)
	testing.expect_value(t, ask(1, {op = .Read, id = id, count = 8}), gpu.Error.None)
	for pixel in data_u32(1)[:16 * 8] {
		testing.expect_value(t, pixel, 0)
	}
	// A number from before is of no use, even to whoever has the row now.
	for row in u32(1) ..< 32 {
		testing.expect_value(t, ask(1, {op = .Read, id = x.target & 0xFFFF_0000 | row, count = 1}) == .None, service.g_things[row - 1].kind == .Target && service.g_things[row - 1].generation == u16(x.target >> 16) && service.g_things[row - 1].owner == 1)
	}
}

@(test)
gpu_service_reads_nothing_unwritten :: proc(t: ^testing.T) {
	service_open(t)
	defer service_close(t)
	x := things_make(t, 0)
	testing.expect_value(t, ask(0,
		{op = .Make_Buffer, kind = u32(gpu.Buffer_Kind.Vertex), count = 3},
		{op = .Make_Buffer, kind = u32(gpu.Buffer_Kind.Index), count = 3},
		{op = .Make_Texture, width = 4, height = 4, levels = 2}), gpu.Error.None)
	fresh := []gpu.Order{draw_order(x), draw_order(x), draw_order(x)}
	fresh[0].vertices, fresh[1].indices, fresh[2].texture = made_id(0, 0), made_id(0, 1), made_id(0, 2)
	for draw in fresh {
		testing.expect_value(t, ask(0, begin_order(x), draw, {op = .End}), gpu.Error.Not_Written)
	}
	// Not with a hole in it, and not with the last level missing.
	testing.expect_value(t, ask(0, {op = .Write, id = fresh[0].vertices, first = 36, count = 72}), gpu.Error.Bad_Size)
	testing.expect_value(t, ask(0, {op = .Write, id = fresh[2].texture, first = 1, count = 48}), gpu.Error.Bad_Size)
	testing.expect_value(t, ask(0,
		{op = .Write, id = fresh[2].texture, count = 64},
		{op = .Write, id = fresh[2].texture, count = 16, level = 1}), gpu.Error.None)
	testing.expect_value(t, ask(0, begin_order(x), fresh[2], {op = .End}), gpu.Error.Not_Written)
	testing.expect_value(t, ask(0, {op = .Write, id = fresh[2].texture, count = 4, level = 2}, begin_order(x), fresh[2], {op = .End}), gpu.Error.None)
	// An index that leads out of the vertices
	data_u32(0)[2] = 3
	testing.expect_value(t, ask(0, {op = .Write, id = x.indices, count = 12}, begin_order(x), draw_order(x), {op = .End}), gpu.Error.Bad_Index)
}

@(test)
gpu_service_refuses :: proc(t: ^testing.T) {
	service_open(t)
	defer service_close(t)
	x := things_make(t, 0)
	NAN := math.nan_f32()
	MOST :: max(u32)
	bad := []gpu.Order {
		{op = gpu.Order_Op(99)},
		{op = .End},
		draw_order(x),
		{op = .Make_Buffer, kind = 2, count = 1},
		{op = .Make_Buffer, kind = 7, count = 1},
		{op = .Make_Buffer, count = 0},
		{op = .Make_Buffer, count = MOST},
		{op = .Make_Buffer, kind = 1, count = 1 << 30}, // times 4 it is 0
		{op = .Make_Texture, width = 0, height = 1},
		{op = .Make_Texture, width = MOST, height = 1},
		{op = .Make_Texture, width = 4, height = 4, levels = 3},
		{op = .Make_Texture, width = 4, height = 4, levels = MOST},
		{op = .Make_Target, width = 1 << 16, height = 1 << 16},
		{op = .Release},
		{op = .Release, id = MOST},
		{op = .Release, id = x.target + 1000},
		{op = .Write, id = x.vertices, count = 0},
		{op = .Write, id = x.vertices, count = 3},
		{op = .Write, id = x.vertices, at = 2, count = 4},
		{op = .Write, id = x.vertices, first = 2, count = 4},
		{op = .Write, id = x.vertices, count = 112},
		{op = .Write, id = x.vertices, first = MOST - 3, count = 8},
		{op = .Write, id = x.vertices, at = MOST - 3, count = 8},
		{op = .Write, id = x.vertices, at = service.ANSWER_BYTES, count = 1 << 20},
		{op = .Write, id = x.texture, count = 20},
		{op = .Write, id = x.texture, first = 4, count = 16},
		{op = .Write, id = x.texture, first = MOST, count = 16},
		{op = .Write, id = x.texture, count = 16, level = 1},
		{op = .Write, id = x.texture, count = 16, level = MOST},
		{op = .Read, id = x.vertices, count = 1},
		{op = .Read, id = x.target, count = 0},
		{op = .Read, id = x.target, count = 9},
		{op = .Read, id = x.target, first = 7, count = 2},
		{op = .Read, id = x.target, first = MOST, count = 2},
		{op = .Read, id = x.target, at = 1 << 20 - 64, count = 8},
		{op = .Begin, id = x.texture},
		{op = .Begin, id = x.target, at = 1 << 20 - 64},
		{op = .Begin, id = x.target, at = 512, clear_depth = NAN},
		{op = .Begin, id = x.target, at = 512, rows = MOST - 3, flags = {.Rows}},
		{op = .Begin, id = x.target, at = 512, shadows = x.target},
	}
	for order, i in bad {
		testing.expectf(t, ask(0, order) != .None, "order %d was done: %v", i, order)
	}
	draws := []gpu.Order {
		{first = 1, count = 3},
		{first = MOST, count = 3},
		{first = MOST - 2, count = 6},
		{count = 2},
		{count = 6},
		{count = MOST},
		{count = 3, shading = len(gpu.Shading)},
		{count = 3, shading = MOST},
		{count = 3, depth_bias = NAN},
		{count = 3, depth_bias = math.INF_F32},
	}
	for change, i in draws {
		draw := draw_order(x)
		draw.first, draw.count, draw.shading, draw.depth_bias = change.first, change.count, change.shading, change.depth_bias
		testing.expectf(t, ask(0, begin_order(x), draw, {op = .End}) != .None, "draw %d was done", i)
	}
	draw := draw_order(x)
	draw.model[2, 1] = NAN
	testing.expect_value(t, ask(0, begin_order(x), draw, {op = .End}), gpu.Error.Bad_Number)
	draw = draw_order(x)
	draw.material.roughness = math.INF_F32
	testing.expect_value(t, ask(0, begin_order(x), draw, {op = .End}), gpu.Error.Bad_Number)
	testing.expect_value(t, ask(0, begin_order(x), draw_order(x)), gpu.Error.Bad_Order) // no End
	testing.expect_value(t, ask(0, begin_order(x), begin_order(x)), gpu.Error.Bad_Order)
	testing.expect_value(t, ask(0, begin_order(x), {op = .Release, id = x.target}), gpu.Error.Bad_Order)
	data_u32(0)[128 + 3] = transmute(u32)NAN // in the Frame
	testing.expect_value(t, ask(0, begin_order(x), {op = .End}), gpu.Error.Bad_Number)
	g_channels[0].count = MOST
	error, _ := service.orders_do(0)
	testing.expect_value(t, error, gpu.Error.Too_Many)
	testing.expect_value(t, service.g_clients[0].losses, 0)
	things_make(t, 0) // and all goes on
}

@(test)
gpu_service_quotas :: proc(t: ^testing.T) {
	service_open(t)
	defer service_close(t)
	small, big := 0, 0
	for ask(0, {op = .Make_Buffer, kind = u32(gpu.Buffer_Kind.Index), count = 1}) == .None {
		small += 1
	}
	testing.expect_value(t, small, service.CLIENT_ROWS_MOST)
	things_make(t, 1) // the other still has room
	service.client_forget(0)
	service.g_clients[0] = {channel = g_channels[0], id = 9, data = 1 << 20 - service.ANSWER_BYTES}
	for ask(0, {op = .Make_Target, width = 2048, height = 2048}) == .None {
		big += 1
	}
	testing.expect_value(t, big, service.CLIENT_BYTES_MOST / (2 * 2048 * 2048 * 4))
	testing.expect(t, service.g_clients[0].bytes <= service.CLIENT_BYTES_MOST)
	things_make(t, 1)

	// Whatever was made is gone with its programs, on the card as well.
	service.client_forget(0)
	service.client_forget(1)
	testing.expect_value(t, len(g_model.resources), len(service.Own))
	for thing in service.g_things {
		testing.expect_value(t, thing.kind, service.Thing_Kind.None)
	}
}

@(test)
gpu_service_too_many_indices :: proc(t: ^testing.T) {
	service_open(t)
	defer service_close(t)
	x := things_make(t, 0)
	EACH :: 60000
	testing.expect_value(t, ask(0, {op = .Make_Buffer, kind = u32(gpu.Buffer_Kind.Index), count = EACH}), gpu.Error.None)
	many := made_id(0)
	data := data_u32(0)
	for i in 1024 ..< 1024 + EACH {
		data[i] = 0
	}
	testing.expect_value(t, ask(0, {op = .Write, id = many, at = 4096, count = EACH * 4}), gpu.Error.None)
	orders := make([dynamic]gpu.Order)
	defer delete(orders)
	append(&orders, begin_order(x))
	draw := draw_order(x)
	draw.indices, draw.count = many, EACH
	for _ in 0 ..= gpu.INDICES_TURN_MOST / EACH {
		append(&orders, draw)
	}
	append(&orders, gpu.Order{op = .End})
	testing.expect_value(t, ask(0, ..orders[:]), gpu.Error.Too_Many)
}

@(test)
gpu_service_sees_a_dead_card :: proc(t: ^testing.T) {
	service_open(t)
	defer service_close(t)
	x := things_make(t, 0)
	things_make(t, 1)
	SECRET :: 0x0055_AA55
	for i in 0 ..< 1024 { // what the other had moved a moment ago
		data_u32(1)[i] = SECRET
	}
	testing.expect_value(t, ask(1, {op = .Make_Buffer, kind = u32(gpu.Buffer_Kind.Index), count = 1024}), gpu.Error.None)
	testing.expect_value(t, ask(1, {op = .Write, id = made_id(1), count = 4096}), gpu.Error.None)
	g_model.is_dead = true
	testing.expect_value(t, ask(0, {op = .Read, id = x.target, at = 4096, count = 8}), gpu.Error.No_Card)
	for i in 1024 ..< 1024 + 16 * 8 {
		testing.expect(t, data_u32(0)[i] != SECRET)
	}
	for i in 0 ..< 16 * 8 {
		testing.expect(t, ([^]u32)(service.g_work.data)[i] != SECRET)
	}
	testing.expect(t, service.g_work.failed)
	service.begin_anew()
	testing.expect_value(t, ask(0, {op = .Read, id = x.target, count = 1}), gpu.Error.Bad_Handle)
	things_make(t, 0)
}