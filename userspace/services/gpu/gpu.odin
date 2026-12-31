/*
The graphics card, for programs that draw in 3D. It alone gives the card its work, and takes orders from all of them in turn.
A machine whose card has no 3D has no such service, and programs then draw by themselves. [doc:services/96-gpu#96]

  gpu.odin      connections, and whose turn it is
  orders.odin   what each program has, and what it may do with it
  shaders.odin  all shaders that there are
  setup.odin    what is on the card before any program comes
  work.odin     commands and words, on their way to the kernel
*/
package gpu_service

import "base:intrinsics"
import "lib:draw/gpu"
import "lib:ipc"
import "lib:sys"

#assert(ipc.GPU_LINK_BYTES == gpu.CHANNEL_BYTES)

CARD_US :: 15_000_000 // our choice: longer than the kernel waits for the card

Connection :: struct {
	region, peer: sys.Handle,
	pages:        u64,
}

g_connections: [CLIENTS_MOST]Connection // of each row of `g_clients`
g_card_peer, g_card_arrived: sys.Handle
g_text: [SHADER_BYTES_MOST]u8

when !#config(HOST, false) { // the tests have other services too, and one name for all cannot be
	@(export, link_name="program_main")
	program_main :: proc "c" (start: ^ipc.Start) -> ! {
		ipc.start_open(start)
		g_epoch = u32(ipc.now_us()) | 1 // of another run it was another
		for &t in g_things {
			t.generation = u16(g_epoch >> 1)
		}
		messages_read()
		if g_work.card == nil {
			ipc.exit("There is no graphics card")
		}
		// What an earlier run has asked for may still be on its way.
		if intrinsics.atomic_load(&g_work.card.turn) == .Requested && !card_wait() {
			ipc.exit("The graphics card does not answer")
		}
		begin_anew()
		next := 0
		for {
			messages_read()
			// Each program gets one turn, and then all others come first.
			served := false
			for i in 0 ..< CLIENTS_MOST {
				client := (next + i) % CLIENTS_MOST
				c := &g_clients[client]
				if c.channel != nil && intrinsics.atomic_load(&c.channel.turn) == .Requested {
					serve(client)
					next, served = client + 1, true
					break
				}
			}
			if g_work.failed { // while a program was forgotten
				begin_anew()
			}
			if !served {
				ipc.wake_wait()
			}
		}
	}
}

serve :: proc "contextless" (client: int) {
	c := &g_clients[client]
	channel := c.channel
	error, done := gpu.Error.No_Card, u32(0)
	if c.losses < LOSSES_MOST { // or else it would do that to all others for ever
		error, done = orders_do(client)
	}
	if g_work.failed { // before the response, so that the program sees that it can try again
		c.losses += 1
		begin_anew()
	}
	channel.error, channel.done = error, done
	intrinsics.atomic_store(&channel.turn, .Responded)
	sys.event_raise(g_connections[client].peer)
}

// The card forgets everything, and is made ready again. Programs see by the epoch that they have to do the same.
begin_anew :: proc "contextless" () {
	things_forget()
	g_epoch += 2
	if !card_setup(&g_work, g_text[:]) {
		ipc.exit("The graphics card does not answer")
	}
	for &c in g_clients {
		if c.channel != nil {
			intrinsics.atomic_store(&c.channel.epoch, g_epoch)
		}
	}
}

messages_read :: proc "contextless" () {
	for m in ipc.message_pop() {
		#partial switch m.kind {
		case .Connect:
			if m.service == .Renderer {
				card := ipc.connect(ipc.Gpu_Card, m)
				g_card_peer, g_card_arrived = m.peer, m.arrived
				g_work = {card = card, data = ([^]u8)(&card.data), most = int(card.data_bytes), send = card_send}
				continue
			}
			client_add(m)
		case .Disconnect:
			for c, i in g_clients {
				if c.channel != nil && c.id == m.id {
					client_forget(i)
					ipc.connection_close(c.channel, g_connections[i].pages, g_connections[i].region, g_connections[i].peer)
					g_connections[i] = {}
				}
			}
		}
	}
}

client_add :: proc "contextless" (m: ^ipc.Message) {
	bytes := int(m.pages) * sys.PAGE_BYTES
	channel := ipc.connect(gpu.Channel, m) if bytes > size_of(gpu.Channel) else nil
	if channel == nil {
		ipc.connection_drop(m)
		return
	}
	for &c, i in g_clients {
		if c.channel != nil {
			continue
		}
		c = {channel = channel, id = m.id, data = min(bytes - size_of(gpu.Channel), g_work.most - ANSWER_BYTES) &~ 3}
		g_connections[i] = {m.region, m.peer, u64(m.pages)}
		channel.data_bytes = u32(c.data)
		intrinsics.atomic_store(&channel.epoch, g_epoch)
		sys.event_raise(m.peer)
		return
	}
	intrinsics.atomic_store(&channel.refused, true)
	sys.event_raise(m.peer)
	ipc.connection_close(channel, u64(m.pages), m.region, m.peer)
}

card_send :: proc "contextless" () -> bool {
	card := g_work.card
	intrinsics.atomic_store(&card.turn, .Requested)
	sys.event_raise(g_card_peer)
	return card_wait() && bool(card.ok)
}

card_wait :: proc "contextless" () -> bool {
	end := ipc.now_us() + CARD_US
	for intrinsics.atomic_load(&g_work.card.turn) == .Requested {
		if sys.event_wait(g_card_arrived, end) == .Timeout {
			return false
		}
	}
	return true
}
