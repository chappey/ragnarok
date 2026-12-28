package gpu

import "base:intrinsics"
import "lib:math"

/*
The backend with a graphics card: what was made here is made there too, once a list needs it, and draws become orders for the
service that has the card (wire.odin). All of it stays in the memory of the caller as well, so that nothing is lost if the
card is, and the other backend can go on with the same handles.
*/

@(private)
STALE_MOST :: 128 // our choice

@(private)
Card :: struct {
	link:        Link,
	epoch:       u32, // that all numbers below are from
	at:          int, // bytes of the data that this turn uses
	pass:        Order, // the one that is open, to go on with in another turn
	is_open:     bool,
	stale:       [STALE_MOST]u32, // what is there and not here any more
	stale_count: int,
	touched:     [TARGETS_MOST]bool, // by this list
}

// Of what has a twin on the card
@(private)
Twin :: struct {
	id:     u32, // 0: there is none
	epoch:  u32,
	is_old: bool, // not all is in it that is here
}

@(private)
twin_is_good :: proc "contextless" (c: ^Context, twin: Twin) -> bool {
	return twin.id != 0 && twin.epoch == c.card.epoch
}

// Before a row here is given up, or gets another size.
@(private)
twin_leave :: proc "contextless" (c: ^Context, twin: ^Twin) {
	if c.backend == .Hardware && twin_is_good(c, twin^) {
		if c.card.stale_count == STALE_MOST {
			card_begin(c)
			card_send(c)
		}
		c.card.stale[c.card.stale_count] = twin.id
		c.card.stale_count += 1
	}
	twin^ = {}
}

@(private)
card_submit :: proc "contextless" (c: ^Context, cmds: []Cmd) -> Error {
	error := card_try(c, cmds)
	// If the service has begun anew in between, all is made again and drawn once more. If it does that twice it is no use.
	for again in 0 ..< 2 {
		if error == .None || intrinsics.atomic_load(&c.card.link.channel.epoch) == c.card.epoch {
			break
		}
		error = card_try(c, cmds) if again == 0 else .No_Card
	}
	return error
}

@(private="file")
card_try :: proc "contextless" (c: ^Context, cmds: []Cmd) -> Error {
	k := &c.card
	k.epoch, k.touched, k.is_open = intrinsics.atomic_load(&k.link.channel.epoch), {}, false
	card_begin(c)
	card_send(c) or_return // whatever becomes of this list, what is not needed any more goes
	began := clock_read(c)
	for &cmd in cmds {
		#partial switch v in cmd {
		case Begin_Pass:
			slot := target_find(c, v.target)
			if slot == nil {
				return .Bad_Handle
			}
			target_sync(c, slot) or_return
			number := int(v.target & 0xFFFF) - 1
			if v.keeps && slot.color != nil && !k.touched[number] { // the caller may have drawn there
				rows_write(c, slot.twin.id, 0, slot.width, slot.height, raw_data(slot.color)) or_return
			}
			k.touched[number] = true
		case Set_Frame:
			slot := buffer_find(c, Buffer(v), .Uniform)
			if slot == nil {
				return .Bad_Handle
			}
			if sun := target_find(c, slot.frame.shadows); sun != nil {
				target_sync(c, sun) or_return
			}
		case Texture:
			slot := texture_find(c, v)
			if slot != nil {
				texture_sync(c, slot) or_return
			} else if v != 0 {
				return .Bad_Handle
			}
		case Draw:
			vertices, indices := buffer_find(c, v.vertices, .Vertex), buffer_find(c, v.indices, .Index)
			if vertices == nil || indices == nil {
				return .Bad_Handle
			}
			buffer_sync(c, vertices) or_return
			buffer_sync(c, indices) or_return
		}
	}
	list_order(c, cmds) or_return
	for touched, i in k.touched {
		if touched && c.targets[i].color != nil {
			target_fetch(c, &c.targets[i]) or_return
		}
	}
	card_send(c) or_return
	c.stats.raster_us = clock_read(c) - began // drawing and bringing back cannot be told apart
	return .None
}

// Every command, now that all it uses is there
@(private="file")
list_order :: proc "contextless" (c: ^Context, cmds: []Cmd) -> Error {
	target: ^Target_Slot
	pipeline: ^Pipeline_Slot
	frame: ^Frame
	texture: ^Texture_Slot
	uniforms := Uniforms{model = Mat4(1), material = MATERIAL}
	pass: Begin_Pass
	is_begun := false // the order for it went out with the first draw, as only then its frame is known
	for &cmd in cmds {
		switch &v in cmd {
		case Begin_Pass:
			if target != nil {
				return .Bad_Order
			}
			target, pass, is_begun = target_find(c, v.target), v, false
		case End_Pass:
			if target == nil {
				return .Bad_Order
			}
			if !is_begun {
				nothing: Frame
				pass_begin(c, target, &pass, &nothing) or_return
			}
			pass_end(c) or_return
			target = nil
		case Pipeline:
			pipeline = pipeline_find(c, v)
			if pipeline == nil {
				return .Bad_Handle
			}
		case Set_Frame:
			frame = buffer_find(c, Buffer(v), .Uniform).frame
			if is_begun && target != nil { // another one in the middle of a pass
				pass_end(c) or_return
				pass.keeps = true
				is_begun = false
			}
		case Uniforms: uniforms = v
		case Texture:  texture = texture_find(c, v)
		case Draw:
			if target == nil || pipeline == nil || frame == nil {
				return .Bad_Order
			}
			vertices, indices := buffer_find(c, v.vertices, .Vertex), buffer_find(c, v.indices, .Index)
			if indices.last >= len(vertices.vertices) {
				return .Bad_Index
			}
			count := v.count if v.count >= 0 else len(indices.indices) - v.first
			if v.first < 0 || count < 0 || count % 3 != 0 || v.first > len(indices.indices) || count > len(indices.indices) - v.first {
				return .Bad_Size
			}
			if count == 0 {
				continue
			}
			colors := target.color != nil && pipeline.shading != .Shadow_Pass
			c.stats.draws += 1
			if colors {
				c.stats.triangles_in += count / 3
			}
			if !math.frustum_touches_box(math.frustum_planes(frame.view_projection * uniforms.model), {vertices.low, vertices.high}) {
				c.stats.draws_culled += 1
				continue
			}
			if !is_begun {
				pass_begin(c, target, &pass, frame) or_return
				is_begun = true
			}
			c.stats.vertices += indices.last - indices.first + 1
			if colors {
				c.stats.triangles_drawn += count / 3
			}
			flags: Order_Flags
			switch pipeline.cull {
			case .Back:  flags += {.Cull_Back}
			case .Front: flags += {.Cull_Front}
			case .None:
			}
			flags += {.No_Depth_Test} if pipeline.no_depth_test else {}
			flags += {.No_Depth_Write} if pipeline.no_depth_write else {}
			flags += {.Blend} if pipeline.blend else {}
			flags += {.Wireframe} if pipeline.wireframe else {}
			order_add(c, {
				op         = .Draw,
				flags      = flags,
				vertices   = vertices.twin.id,
				indices    = indices.twin.id,
				first      = u32(v.first),
				count      = u32(count),
				texture    = texture.twin.id if texture != nil else 0,
				shading    = u32(pipeline.shading),
				depth_bias = pipeline.depth_bias,
				uniforms   = uniforms,
			}) or_return
		}
	}
	return .None if target == nil else .Bad_Order
}

@(private="file")
pass_begin :: proc "contextless" (c: ^Context, target: ^Target_Slot, pass: ^Begin_Pass, frame: ^Frame) -> Error {
	rows := pass.clear_rows[:target.height] if len(pass.clear_rows) >= target.height && !pass.keeps && target.color != nil else nil
	card_room(c, size_of(Frame) + len(rows) * size_of(u32) + 128) or_return
	o := Order{op = .Begin, id = target.twin.id, clear_color = pass.clear_color, clear_depth = pass.clear_depth}
	o.at = card_stage(c, frame, size_of(Frame))
	if pass.keeps {
		o.flags += {.Keeps}
	}
	if rows != nil {
		o.rows = card_stage(c, raw_data(rows), len(rows) * size_of(u32))
		o.flags += {.Rows}
	}
	if sun := target_find(c, frame.shadows); sun != nil && sun.color == nil && sun != target {
		o.shadows = sun.twin.id
	}
	order_add(c, o) or_return
	c.card.pass, c.card.is_open = o, true
	return .None
}

@(private="file")
pass_end :: proc "contextless" (c: ^Context) -> Error {
	c.card.is_open = false
	return order_add(c, {op = .End})
}

// -- What is made here, and there --

@(private="file")
buffer_sync :: proc "contextless" (c: ^Context, slot: ^Buffer_Slot) -> Error {
	if twin_is_good(c, slot.twin) && !slot.twin.is_old {
		return .None
	}
	count, bytes, from := len(slot.vertices), len(slot.vertices) * size_of(Vertex), rawptr(raw_data(slot.vertices))
	if slot.kind == .Index {
		count, bytes, from = len(slot.indices), len(slot.indices) * size_of(u32), raw_data(slot.indices)
	}
	if !twin_is_good(c, slot.twin) {
		slot.twin = twin_make(c, {op = .Make_Buffer, kind = u32(slot.kind), count = u32(count)}) or_return
	}
	for first := 0; first < bytes; {
		part := card_part(c, bytes - first, size_of(u32)) or_return
		order_add(c, {op = .Write, id = slot.twin.id, at = card_stage(c, ([^]u8)(from)[first:], part), first = u32(first), count = u32(part)}) or_return
		first += part
	}
	slot.twin.is_old = false
	return .None
}

@(private="file")
texture_sync :: proc "contextless" (c: ^Context, slot: ^Texture_Slot) -> Error {
	if twin_is_good(c, slot.twin) && !slot.twin.is_old {
		return .None
	}
	twin_leave(c, &slot.twin) // it was begun and not ended
	flags: Order_Flags
	flags += {.Nearest} if slot.filter == .Nearest else {}
	flags += {.Clamp} if slot.wrap == .Clamp else {}
	slot.twin = twin_make(c, {op = .Make_Texture, flags = flags, width = u32(slot.width), height = u32(slot.height), levels = u32(slot.level_count - 1)}) or_return
	for level, i in slot.levels[:slot.level_count] {
		rows_write(c, slot.twin.id, i, int(level.width), int(level.height), level.texels) or_return
	}
	slot.twin.is_old = false
	return .None
}

@(private="file")
target_sync :: proc "contextless" (c: ^Context, slot: ^Target_Slot) -> Error {
	if twin_is_good(c, slot.twin) {
		return .None
	}
	slot.twin = twin_make(c, {op = .Make_Target, flags = {.Depth_Only} if slot.color == nil else {}, width = u32(slot.width), height = u32(slot.height)}) or_return
	return .None
}

@(private="file")
rows_write :: proc "contextless" (c: ^Context, id: u32, level, width, height: int, from: [^]u32) -> Error {
	for first := 0; first < height; {
		bytes := card_part(c, (height - first) * width * size_of(u32), width * size_of(u32)) or_return
		order_add(c, {op = .Write, id = id, level = u32(level), at = card_stage(c, from[first * width:], bytes), first = u32(first), count = u32(bytes)}) or_return
		first += bytes / (width * size_of(u32))
	}
	return .None
}

// Brings back what was drawn, in as many turns as it takes.
@(private="file")
target_fetch :: proc "contextless" (c: ^Context, slot: ^Target_Slot) -> Error {
	row := slot.width * size_of(u32)
	for first := 0; first < slot.height; {
		bytes := card_part(c, (slot.height - first) * row, row) or_return
		at := c.card.at
		c.card.at += bytes
		order_add(c, {op = .Read, id = slot.twin.id, at = u32(at), first = u32(first), count = u32(bytes / row)}) or_return
		card_send(c) or_return
		intrinsics.mem_copy_non_overlapping(raw_data(slot.color[first * slot.width:]), channel_data(c.card.link.channel)[at:], bytes)
		first += bytes / row
	}
	return .None
}

// It takes a turn of its own, as the number comes with the response.
@(private="file")
twin_make :: proc "contextless" (c: ^Context, o: Order) -> (twin: Twin, error: Error) {
	order_add(c, o) or_return
	channel := c.card.link.channel
	at := channel.count - 1
	card_send(c) or_return
	return {id = channel.orders[at].id, epoch = c.card.epoch, is_old = true}, .None
}

// -- Turns --

@(private="file")
card_begin :: proc "contextless" (c: ^Context) {
	k := &c.card
	k.link.channel.count, k.at = 0, 0
	for id in k.stale[:k.stale_count] {
		channel_push(k.link.channel, {op = .Release, id = id})
	}
	k.stale_count = 0
}
#assert(STALE_MOST < ORDERS_MOST / 2)

@(private="file")
channel_push :: proc "contextless" (channel: ^Channel, o: Order) {
	channel.orders[channel.count] = o
	channel.count += 1
}

// Adds an order. If there is no room the others go first, and an open pass goes on in the next turn.
@(private="file")
order_add :: proc "contextless" (c: ^Context, o: Order) -> Error {
	if is_full(c) {
		card_split(c) or_return
	}
	channel_push(c.card.link.channel, o)
	return .None
}

@(private="file")
card_split :: proc "contextless" (c: ^Context) -> Error {
	k := &c.card
	frame: Frame
	if k.is_open {
		channel_push(k.link.channel, {op = .End})
		frame = (^Frame)(channel_data(k.link.channel)[k.pass.at:])^
	}
	card_send(c) or_return
	if k.is_open {
		k.pass.at = card_stage(c, &frame, size_of(Frame))
		k.pass.flags = k.pass.flags - {.Rows} + {.Keeps}
		channel_push(k.link.channel, k.pass)
	}
	return .None
}

// Has all orders done, and takes the turn again.
@(private="file")
card_send :: proc "contextless" (c: ^Context) -> Error {
	k := &c.card
	channel := k.link.channel
	if channel.count == 0 {
		return .None
	}
	intrinsics.atomic_store(&channel.turn, .Requested)
	if !k.link.call() {
		return .No_Card
	}
	error := channel.error
	channel.count, k.at = 0, 0
	return error
}

// What was staged goes with the order after it, so no order may be sent in between.
@(private="file")
is_full :: proc "contextless" (c: ^Context) -> bool {
	return int(c.card.link.channel.count) + 2 > ORDERS_MOST // one stays free, to end a pass
}

// How much of so many bytes can go now, in whole pieces
@(private="file")
card_part :: proc "contextless" (c: ^Context, bytes, piece: int) -> (part: int, error: Error) {
	most := int(c.card.link.channel.data_bytes)
	if min(bytes, most) > most - c.card.at || is_full(c) { // rather all of it in a turn of its own
		card_split(c) or_return
	}
	part = min(bytes, (most - c.card.at) / piece * piece)
	if part == 0 {
		error = .No_Memory
	}
	return
}

@(private="file")
card_room :: proc "contextless" (c: ^Context, bytes: int) -> Error {
	if bytes > int(c.card.link.channel.data_bytes) - c.card.at || is_full(c) {
		card_split(c) or_return
	}
	return .None if bytes <= int(c.card.link.channel.data_bytes) - c.card.at else .No_Memory
}

@(private="file")
card_stage :: proc "contextless" (c: ^Context, from: rawptr, bytes: int) -> (at: u32) {
	k := &c.card
	at = u32(k.at)
	intrinsics.mem_copy_non_overlapping(channel_data(k.link.channel)[k.at:], from, bytes)
	k.at = min((k.at + bytes + 15) &~ 15, int(k.link.channel.data_bytes))
	return
}
