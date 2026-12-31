package bridge

import "base:intrinsics"
import "lib:crypto/random"
import "lib:crypto/secret"
import "lib:ipc"
import "lib:net/mesh"

/*
This machine as a part of a mesh: it stays connected to the hub that mesh.ini names, others can connect to it if that
says so, and it does for each machine what the list lets that one have. lib:net/mesh knows what is said; this moves the
bytes, and gives each stream to who looks after it. Nothing here waits for one machine while another wants something,
but for the one method of the bridge that is being done, and links go on during that, too. [doc:services/76-mesh#76]
*/

MESH_BYTES_MOST :: 16 * 1024 // our choice: of mesh.ini
MESH_INNER      :: 8 // our choice: links through the hub at once
MESH_BUFFERS    :: 16 // our choice: streams at once that something is done for
RETRY_US        :: u64(1_000_000) // our choice: until the hub is tried again, and each time twice as long, up to
RETRY_US_MOST   :: u64(60_000_000)
PUSHED_US       :: u64(2_000_000) // our choice: how long somebody can say nothing while nobody else can come in

// A channel to the network service, and the link over it.
Carrier :: struct {
	net:       ipc.Net,
	conn:      ^mesh.Conn,
	dialing:   bool,
	listening: bool,
	news:      u32,
	starved:   bool, // nothing to read, or nobody to let in, until there are news
	stuffed:   bool, // the same for room
}

g_meshed: bool // this is the bridge of the mesh
g_node: mesh.Node
g_config: mesh.Config
g_config_texts: [2][MESH_BYTES_MOST]u8 // the one that g_config lies in, and one for the next
g_config_text: int
g_config_seen: u64
CARRIERS_MOST :: 8 // our choice
#assert(CARRIERS_MOST <= ipc.NETS_MOST)
g_carriers: [CARRIERS_MOST]Carrier
g_retry_at, g_retry_us: u64
g_listen_at: u64
g_mesh_due: u64 // when time matters again

mesh_run :: proc "contextless" () -> ! {
	mesh_open()
	for {
		moved := mesh_move()
		if !tasks_run() && !moved {
			mesh_sleep()
		}
	}
}

mesh_open :: proc "contextless" () {
	for !identity_read() || config_load() != "" { // each time, so without them nobody gets in
		ipc.wake_wait(ipc.now_us() + LISTEN_US)
		collect()
	}
	g_node.random, g_node.config, g_node.version = random_fill, &g_config, ipc.VERSION
	g_node.offers = {.Rpc, .Fs, .Cpu}
	if g_config.port != 0 {
		for g_carriers[len(g_carriers) - 1].net.channel == nil && ipc.request(.Net) == .None {
			collect()
		}
	}
	bytes := mesh.memory_bytes(len(g_carriers), MESH_INNER, MESH_BUFFERS)
	mesh.node_open(&g_node, ipc.memory_new(bytes)[:bytes], len(g_carriers), MESH_INNER, MESH_BUFFERS)
	g_retry_us = RETRY_US
}

carrier_add :: proc "contextless" (m: ^ipc.Message) {
	g_meshed = true
	for &c in g_carriers {
		if c.net.channel == nil {
			c.net = ipc.net_open(m)
			return
		}
	}
	ipc.connection_drop(m)
}

random_fill :: proc "contextless" (into: []u8) {
	if !random.fill(into) {
		ipc.exit("The processor gives no random numbers")
	}
}

// -- What is on the disk --

identity_read :: proc "contextless" () -> bool {
	files := volume_first()
	if files == nil || ipc.fs_call(files, .Open, ipc.NODE_KEY_FILE) != .None {
		return false
	}
	data, _ := ipc.fs_read(files, 0)
	defer secret.wipe_bytes(data)
	if len(data) < 2 * mesh.KEY_BYTES {
		return false
	}
	seed, ok := mesh.key_read(string(data[:2 * mesh.KEY_BYTES]))
	defer secret.wipe(&seed)
	if ok {
		g_node.identity = mesh.identity_make(seed)
	}
	return ok
}

// Returns what is wrong, or "".
config_load :: proc "contextless" () -> string {
	files := volume_first()
	if files == nil {
		return "There is no volume"
	}
	g_config_seen = ipc.fs_watch(files)
	if ipc.fs_call(files, .Open, ipc.MESH_FILE) != .None || files.channel.size > MESH_BYTES_MOST {
		return "There is no " + ipc.MESH_FILE
	}
	text := &g_config_texts[1 - g_config_text]
	count, error := ipc.fs_load(files, text[:])
	if error != .None {
		return ipc.fs_error_text(error)
	}
	was := g_config.name != ""
	if was && string(text[:count]) == string(g_config_texts[g_config_text][:count]) && (count == len(text) || g_config_texts[g_config_text][count] == 0) {
		return "" // the same
	}
	secret.wipe_bytes(text[count:])
	name, hub, hub_port, hub_key := g_config.name, g_config.hub, g_config.hub_port, g_config.hub_key
	port, routed, relays := g_config.port, g_config.routed, g_config.relays
	if problem := mesh.config_read(&g_config, string(text[:count])); problem != "" {
		return problem
	}
	c := &g_config
	if was && (name != c.name || hub != c.hub || hub_port != c.hub_port || hub_key != c.hub_key || port != c.port || routed != c.routed || relays != c.relays) {
		ipc.exit("Another [node] in mesh.ini") // init starts it again, with that
	}
	g_config_text = 1 - g_config_text
	return ""
}

// Whoever is not in the list any more is out at once. With a list that cannot be read, everybody is.
config_follow :: proc "contextless" () {
	files := volume_first()
	if files != nil && !ipc.fs_changed(files, &g_config_seen) {
		return
	}
	if problem := config_load(); problem != "" {
		ipc.exit(problem)
	}
	mesh.peers_check(&g_node)
}

// -- Links --

// Moves what can be moved, without waiting. False if that was nothing.
mesh_move :: proc "contextless" () -> (moved: bool) {
	config_follow()
	now := ipc.now_us()
	for &c in g_carriers {
		if c.net.channel != nil {
			moved |= carrier_read(&c, now)
		}
	}
	g_mesh_due = mesh.node_tick(&g_node, now)
	if g_node.hub == nil && g_config.hub != "" {
		if !g_carriers[0].dialing && g_carriers[0].conn == nil && now >= g_retry_at {
			hub_dial(&g_carriers[0])
		}
		due_sooner(g_retry_at if !g_carriers[0].dialing else 0)
	} else if g_node.hub != nil && g_node.hub.greeted {
		g_retry_us = RETRY_US
	}
	if g_config.port != 0 {
		moved |= listen_follow(now)
	}
	for &c in g_carriers {
		if c.conn != nil {
			moved |= carrier_write(&c)
		}
	}
	return
}

due_sooner :: proc "contextless" (at: u64) {
	if at != 0 && (g_mesh_due == 0 || at < g_mesh_due) {
		g_mesh_due = at
	}
}

mesh_sleep :: proc "contextless" (deadline_us: u64 = 0) {
	due_sooner(deadline_us)
	ipc.wake_wait(g_mesh_due)
	collect()
}

carrier_ask :: proc "contextless" (c: ^Carrier, op: ipc.Net_Op) -> ipc.Response {
	ipc.net_ask(&c.net, op)
	ipc.net_wait(&c.net)
	return c.net.channel.response
}

hub_dial :: proc "contextless" (c: ^Carrier) {
	c.net.channel.port = u32(g_config.hub_port)
	c.dialing = ipc.net_ask(&c.net, .Tcp_Open, g_config.hub)
	hub_later() // if this comes to nothing
}

// The next time, each time later, and not in step with other machines that have lost the same hub.
hub_later :: proc "contextless" () {
	apart: [8]u8
	random_fill(apart[:])
	g_retry_at = ipc.now_us() + g_retry_us + transmute(u64)apart % (g_retry_us / 2)
	g_retry_us = min(2 * g_retry_us, RETRY_US_MOST)
}

carrier_read :: proc "contextless" (c: ^Carrier, now: u64) -> (moved: bool) {
	if c.dialing {
		if !ipc.net_answered(&c.net) {
			return false
		}
		c.dialing = false
		if c.net.channel.response == .End {
			c.conn = mesh.conn_dial(&g_node, g_config.hub_key, g_config.hub, now)
			g_node.hub = c.conn
			c.starved, c.stuffed = false, false
		}
		return true
	}
	if news := intrinsics.atomic_load(&c.net.channel.news); news != c.news {
		c.news, c.starved, c.stuffed = news, false, false
	}
	if c.conn == nil {
		if !c.listening || c.starved {
			return false
		}
		#partial switch carrier_ask(c, .Tcp_Accept) {
		case .End:
			c.conn = mesh.conn_accept(&g_node, string(ipc.net_data(&c.net)), now)
			if c.conn == nil {
				carrier_ask(c, .Tcp_Close)
			}
			return true
		case .Body: c.starved = true
		case:       c.listening = false // the network service has started again
		}
		return false
	}
	for _ in 0 ..< 4 { // and then others have their turn
		if c.starved || c.conn.state == .Over {
			break
		}
		if carrier_ask(c, .Tcp_Recv) != .Body {
			mesh.conn_end(&g_node, c.conn, "The connection is over")
			break
		}
		data := ipc.net_data(&c.net)
		if len(data) == 0 {
			c.starved = true
			break
		}
		mesh.conn_feed(&g_node, c.conn, data, now)
		moved = true
	}
	if c.conn.state == .Over {
		carrier_ask(c, .Tcp_Close)
		if c == &g_carriers[0] && g_config.hub != "" {
			hub_later()
		}
		mesh.conn_detach(&g_node, c.conn, "")
		c.conn, c.starved, c.stuffed = nil, false, false
		return true
	}
	return
}

carrier_write :: proc "contextless" (c: ^Carrier) -> (moved: bool) {
	for !c.stuffed {
		out := mesh.conn_out(c.conn)
		if len(out) == 0 {
			break
		}
		channel := c.net.channel
		wanted := copy(channel.data[:], out)
		channel.data_count = u32(wanted)
		if carrier_ask(c, .Tcp_Send) != .End {
			mesh.conn_end(&g_node, c.conn, "The connection is over")
			return true // carrier_read lets go of it
		}
		taken := min(int(channel.taken), wanted)
		mesh.conn_sent(c.conn, taken)
		c.stuffed = taken < wanted
		moved |= taken > 0
	}
	return
}

// Has each channel that the hub does not use listen, and one of them always free for somebody new. True if one has begun
// to: it has to ask for somebody before it can be told of one.
listen_follow :: proc "contextless" (now: u64) -> (began: bool) {
	oldest: ^mesh.Conn
	free := false
	for &c, i in g_carriers {
		if c.net.channel == nil || i == 0 && g_config.hub != "" {
			continue
		}
		if !c.listening && c.conn == nil && now >= g_listen_at {
			c.net.channel.port, c.net.channel.routed = u32(g_config.port), b32(g_config.routed)
			c.listening = carrier_ask(&c, .Tcp_Listen) == .End
			c.starved = false
			began |= c.listening
			if !c.listening {
				g_listen_at = now + LISTEN_US
			}
		}
		free |= c.listening && c.conn == nil
		if c.conn != nil && c.conn.state == .Greeting && (oldest == nil || c.conn.began < oldest.began) {
			oldest = c.conn
		}
		due_sooner(g_listen_at if !c.listening && c.conn == nil else 0)
	}
	if !free && oldest != nil {
		if now >= oldest.began + PUSHED_US {
			mesh.conn_end(&g_node, oldest, "Others are waiting")
			due_sooner(now)
		} else {
			due_sooner(oldest.began + PUSHED_US)
		}
	}
	return
}