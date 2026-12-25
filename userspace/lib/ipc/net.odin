#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:fmt"
import "lib:sys"

/*
The network: the response to a request comes in chunks, each of which the client asks for. One channel does one thing
at a time, and a program that wants several at once asks init for more channels. Services 4
*/

Net_Op :: enum u32 {
	None,
	Status, // describe the network
	Ping, // one echo of the host in `text`, which ends after `hops` hosts on the way, or 0. The response is an End, with a Ping_Result as its `status`, the microseconds as `taken`, the address in `text`, and that of who responded in `data`
	Host, // what the name in `text` stands for, as Notes for a person
	Get, // the page at the URL in `text`, for a person: all but the page itself is a Note or a failure
	More, // go on after a response
	Cancel, // no more of it. This gets no response
	Sync, // set the clock by the time server in `text`, or by the usual one
	Http, // the same as Get for a program: see `method`. First comes a Head, whatever the status is
	Name, // how the host in `text` is written for all but people: `münchen.de` is `xn--mnchen-3ya.de`. The response is an End with that in `text`. Only this service needs what it takes to know that. Services 57.4
	// One connection, which lasts until Tcp_Close or another Tcp_Open. The last three never wait.
	Tcp_Open, // to `port` of the host in `text`, with TLS if it is to be `secure`
	Tcp_Send, // `data`. The response is an End, with how much of it was `taken`
	Tcp_Recv, // the response is a Body, with nothing in it if there is nothing now, or an End if there never will be
	Tcp_Close,
	// For those that may: the network can reach them. Neither of these waits
	Tcp_Listen, // at `port` of this machine, for hosts on the same link, or with `routed` for any
	Tcp_Accept, // the response is an End, with the address in `data`, if there was a connection, which is the one of this channel now; or an empty Body, and `news` rises when there is one
	// One WebSocket, for whoever may ask for pages. It lasts until its end is received, another Ws_Open, or the client goes
	// away. The last three never wait. Services 4.28
	Ws_Open, // at the ws: or wss: URL in `text`, with fields for the header in `data` as for Http, and maybe `public_only`. The response is an End with the `status` and the fields of the server, and only 101 means that it is open
	Ws_Send, // `data`, which is of the `kind` and maybe the end of its message. The response is an End, with how much was `taken`: the rest is still to be sent. Or an empty Body if there is no room at all, and `news` rises when there is
	Ws_Recv, // the response is a Body with a part of a message of the `kind`, up to all of `data`, and `is_last` if it ends there; with the kind None if there is nothing now; or an End, with the code in `status` and the reason in `data`: 1006 if the connection broke
	Ws_Close, // with the code in `status`, or 0, and the reason in `data`. What the server still sends comes with Ws_Recv, and then an End
	// For those that may say which wireless network this machine is in. None of these waits
	Wifi, // the response is an End, with a Wifi in `data`
	Wifi_Scan, // look for networks
	Wifi_Join, // the one in `text`, with a 0 and its passphrase behind it. Without one, the passphrase that is known
	Wifi_Leave, // and stay out, until the machine starts again
}

Ping_Result :: enum u32 {
	Silent, // for a second
	Reply,
	Too_Far, // the one that responded did not pass it on, as it had seen `hops` hosts
	No_Way, // it does not know how to
}

Ws_Kind :: enum u32 {
	None,
	Text, // UTF-8, which net has checked. A character can be cut between two parts, but not at the end of the message
	Binary,
}

WIFI_NETWORKS_MOST :: 32 // our choice: those with another name than the others
WIFI_FILE :: "wifi.ini" // where the settings are: the network to join when the machine starts

Wifi_State :: enum u32 {
	None, // there is no wireless card, or a cable is used
	Starting,
	No_Firmware, // the card needs FIRMWARE_FILE
	Blocked, // by a switch of the machine
	Failed,
	Idle,
	Connecting,
	Connected,
}

Wifi_Security :: enum u8 {
	Open,
	Wpa2, // with a passphrase
	Other, // nothing we can do
}

Wifi_Network :: struct {
	name:       [32]u8, // any bytes at all
	name_count: u8,
	channel:    u8,
	signal:     i8, // dBm
	security:   Wifi_Security,
}

Wifi :: struct {
	state:         Wifi_State,
	is_scanning:   b32,
	scans:         u32, // how many have ended
	problem_count: u32,
	problem:       [96]u8, // why it did not work the last time
	save_error:    Fs_Error, // why the network that somebody has just joined is not in wifi.ini
	current:       Wifi_Network, // that we are in, or want to be in
	count:         u32,
	networks:      [WIFI_NETWORKS_MOST]Wifi_Network, // the strongest first
}

// What `data` holds. More may follow after a Note, a Head, a Body or a Want.
Response :: enum u32 {
	End, // nothing: that was all
	Note, // a line for whoever reads along
	Body, // a part of the page
	Failed, // a line saying why. Nothing follows
	Head, // the fields of the header, as lines. `status` is the number of the server, and `text` where the page was
	Want, // nothing: put the next part of the body into `data`, and say More
}

// https://www.rfc-editor.org/rfc/rfc9110.html#section-9.3, and PATCH of https://www.rfc-editor.org/rfc/rfc5789.html
Http_Method :: enum u32 {
	Get,
	Head,
	Post,
	Put,
	Patch,
	Delete,
	Options,
}

// How they are written, which is all that a server ever sees of one.
@(rodata)
http_method_names := [Http_Method]string {
	.Get     = "GET",
	.Head    = "HEAD",
	.Post    = "POST",
	.Put     = "PUT",
	.Patch   = "PATCH",
	.Delete  = "DELETE",
	.Options = "OPTIONS",
}

// Whether a request can have a body. What GET and HEAD would say with one means nothing.
// https://www.rfc-editor.org/rfc/rfc9110.html#section-9.3.1
http_can_have_body :: proc "contextless" (method: Http_Method) -> bool {
	return method != .Get && method != .Head
}

NET_TEXT_BYTES_MOST :: 2048 // our choice
NET_DATA_BYTES      :: 64 * 1024
NET_HEAD_BYTES_MOST :: 16 * 1024 // our choice: the fields of a request

Net_Channel :: struct #align (4096) {
	turn:       Turn,
	op:         Net_Op,
	response:   Response,
	text_count: u32,
	data_count: u32,
	// Http, from the client: `data` begins with fields for the header, each a line with \r\n behind it, and then has the
	// first part of a body
	method:     Http_Method,
	public_only: b32, // for Tcp_Open, too: fail if the host is not on the internet. For what a page from there asks for
	head_count: u32, // bytes of the fields
	body_bytes: u64, // of the whole body
	// To the client
	status:     u32,
	near:       b32, // with a Head: it came from home, so what it asks for can be at home, too
	taken:      u32,
	news:       u32, // rises when a Tcp_Recv or Ws_Recv that found nothing would find something, or there is room after a Tcp_Send or Ws_Send that had too little
	port:       u32, // from the client
	hops:       u32, // from the client, for Ping
	secure:     b32, // from the client, for Tcp_Open: the certificate has to be for that host, and all goes through TLS 1.3
	kind:       Ws_Kind, // both ways, for Ws_Send and Ws_Recv
	is_last:    b32,
	routed:     b32, // from the client, for Tcp_Listen: hosts beyond our link can connect, too. Only for those that may. Security 3.31
	text:       [NET_TEXT_BYTES_MOST]u8,
	data:       [NET_DATA_BYTES]u8,
}

// A client's end of one
Net :: struct {
	channel: ^Net_Channel,
	id:      u32,
	region:  sys.Handle,
	peer:    sys.Handle,
}

net_open :: proc "contextless" (m: ^Message) -> Net {
	return {connect(Net_Channel, m), m.id, m.region, m.peer}
}

// Lets go of one that init was asked for.
net_leave :: proc "contextless" (n: ^Net) {
	id := n.id
	connection_close(n.channel, size_of(Net_Channel) / sys.PAGE_BYTES, n.region, n.peer)
	n^ = {}
	g_start.request.id = id
	request(.Close)
}

// Sends a request that is in the channel. The response is there once net_answered says so.
net_ask :: proc "contextless" (n: ^Net, op: Net_Op, text := "") -> bool {
	c := n.channel
	if op != .More {
		if len(text) > NET_TEXT_BYTES_MOST {
			return false
		}
		c.text_count = u32(copy(c.text[:], text))
	}
	c.op = op
	intrinsics.atomic_store(&c.turn, .Requested)
	sys.event_raise(n.peer)
	return true
}

net_answered :: proc "contextless" (n: ^Net) -> bool {
	return intrinsics.atomic_load(&n.channel.turn) == .Responded
}

// The name of a host as others know it, for a program that has to keep or compare it, or why there is none. It waits.
net_name :: proc "contextless" (n: ^Net, host: string, into: []u8) -> (name, problem: string) {
	if !net_ask(n, .Name, host) {
		return "", "The name of the host is too long"
	}
	net_wait(n)
	c := n.channel
	if c.response != .End {
		return "", string(net_data(n))
	}
	return string(into[:copy(into, c.text[:min(c.text_count, NET_TEXT_BYTES_MOST)])]), ""
}

net_wait :: proc "contextless" (n: ^Net) {
	for !net_answered(n) {
		wake_wait()
	}
}

net_data :: proc "contextless" (n: ^Net) -> []u8 {
	return n.channel.data[:min(n.channel.data_count, NET_DATA_BYTES)]
}

// Asks for a page, or with `public_only` for one that is on the internet. `body` is as much of it as fits, and the service then wants the rest. Returns how much that was.
http_ask :: proc "contextless" (n: ^Net, method: Http_Method, url, fields: string, body: []u8 = nil, body_bytes: u64 = 0, public_only := false) -> (taken: int, ok: bool) {
	c := n.channel
	if len(fields) > NET_HEAD_BYTES_MOST {
		return
	}
	c.method, c.public_only = method, b32(public_only)
	c.head_count = u32(copy(c.data[:], fields))
	taken = copy(c.data[c.head_count:], body)
	c.data_count = c.head_count + u32(taken)
	c.body_bytes = max(body_bytes, u64(len(body)))
	return taken, net_ask(n, .Http, url)
}

// Opens a WebSocket.
ws_open :: proc "contextless" (n: ^Net, url, fields: string, public_only: bool) -> bool {
	c := n.channel
	if len(fields) > NET_HEAD_BYTES_MOST {
		return false
	}
	c.public_only = b32(public_only)
	c.head_count = u32(copy(c.data[:], fields))
	c.data_count = c.head_count
	return net_ask(n, .Ws_Open, url)
}

// Sends as much of a message as fits.
ws_send :: proc "contextless" (n: ^Net, kind: Ws_Kind, data: []u8, is_last: bool) {
	c := n.channel
	c.data_count = u32(copy(c.data[:], data))
	c.kind, c.is_last = kind, b32(is_last && int(c.data_count) == len(data))
	net_ask(n, .Ws_Send)
}

ws_close :: proc "contextless" (n: ^Net, code: u32 = 0, reason := "") {
	c := n.channel
	c.status, c.data_count = code, u32(copy(c.data[:], reason))
	net_ask(n, .Ws_Close)
}

// The next value of a field in a Head, from `at` on.
http_field :: proc "contextless" (head, name: string, at: ^int) -> (value: string, ok: bool) {
	for at^ < len(head) {
		end := at^
		for end < len(head) && head[end] != '\n' {
			end += 1
		}
		line := head[at^:end]
		at^ = end + 1
		if len(line) > len(name) && line[len(name)] == ':' && fmt.equal_fold(line[:len(name)], name) {
			value = line[len(name) + 1:]
			for value != "" && value[0] <= ' ' {
				value = value[1:]
			}
			for value != "" && value[len(value) - 1] <= ' ' {
				value = value[:len(value) - 1]
			}
			return value, true
		}
	}
	return
}
