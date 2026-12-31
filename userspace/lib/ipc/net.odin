#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:strings"
import "lib:sys"

/*
Requests to the network service. A long response comes in chunks: the client asks for each next one with More. A channel
handles one request at a time, so a program that needs several asks init for more channels. Services 4
*/
// [doc:services/04#4]

Net_Op :: enum u32 {
	None,
	Status, // a description of the network, for a person
	/*
	Sends one echo request to the host in `text`. `hops` is its hop limit, or 0 for the default. The End has a Ping_Result in
	`status`, the microseconds in `taken`, the host's address in `text`, and the address that responded in `data`.
	*/
	Ping,
	Host, // looks up the name in `text`, and describes the result in Notes
	Get, // fetches the URL in `text` for a person: anything but the page itself comes as a Note or Failed
	More, // asks for the next chunk of the response
	Cancel, // ends the request. Has no response
	Sync, // sets the clock from the time server in `text`, or from the default one
	Http, // as Get, but for a program: uses `method`, and always responds with a Head first
	// converts the host in `text` to its ASCII form: `münchen.de` to `xn--mnchen-3ya.de`. Services 57.4
	// [doc:services/57#57]
	Name,
	// One TCP connection per channel, until Tcp_Close or the next Tcp_Open. Only Tcp_Open waits
	Tcp_Open, // to `port` of the host in `text`, through TLS if `secure`
	Tcp_Send, // sends from `data`. The End has the number of bytes `taken`
	Tcp_Recv, // returns a Body, which is empty if nothing has arrived, or an End if the other side has closed
	Tcp_Close,
	// Needs Message.listens. Neither waits
	Tcp_Listen, // on `port`, for hosts on the local link, or with `routed` for all
	Tcp_Accept, // makes a waiting connection that of the channel: an End with its address in `data`. Or an empty Body, and `news` rises when one arrives
	// One WebSocket per channel, until its End is received, the next Ws_Open, or the client disconnects. Only Ws_Open waits.
	// Services 4.28 [doc:services/04#4]
	Ws_Open, // to the ws: or wss: URL in `text`, with header fields in `data` as for Http. The End has the server's `status` and fields. Only 101 means open
	Ws_Send, // sends from `data`, part of a message of this `kind`. The End has the bytes `taken`: send the rest again. An empty Body means no room, and `news` rises when there is some
	/*
	Returns a Body with part of a message: `kind` is None if nothing has arrived, and `is_last` marks the message's end. Or
	an End, with the close code in `status` and the reason in `data`. The code is 1006 if the connection broke.
	*/
	Ws_Recv,
	Ws_Close, // with the code in `status`, or 0, and the reason in `data`. Go on with Ws_Recv until the End
	// Needs Message.tunes. None of these waits
	Wifi, // returns a Wifi in `data`
	Wifi_Scan, // starts a scan
	Wifi_Join, // joins the network in `text`, which may be followed by a 0 and a passphrase. Without one, uses the saved passphrase
	Wifi_Leave, // disconnects, until the next start of the machine
}

Ping_Result :: enum u32 {
	Silent, // no response within a second
	Reply,
	Too_Far, // the hop limit ran out at the host that responded
	No_Way, // the host that responded has no route
}

Ws_Kind :: enum u32 {
	None,
	Text, // UTF-8, validated by the service. A character can be split between two parts of a message
	Binary,
}

WIFI_NETWORKS_MOST :: 32 // our choice: networks with different names
WIFI_FILE :: "wifi.ini" // beside the settings: the network to join at startup

Wifi_State :: enum u32 {
	None, // there is no wireless card, or a cable is used
	Starting,
	No_Firmware, // the card needs FIRMWARE_FILE
	Blocked, // by the machine's radio switch
	Failed,
	Idle,
	Connecting,
	Connected,
}

Wifi_Security :: enum u8 {
	Open,
	Wpa2, // with a passphrase
	Other, // not supported
}

Wifi_Network :: struct {
	name:       [32]u8, // the SSID, which can hold any bytes
	name_count: u8,
	channel:    u8,
	signal:     i8, // dBm
	security:   Wifi_Security,
}

Wifi :: struct {
	state:         Wifi_State,
	is_scanning:   b32,
	scans:         u32, // completed scans
	problem_count: u32,
	problem:       [96]u8, // why the last attempt to connect failed
	save_error:    Fs_Error, // why the network just joined could not be saved in WIFI_FILE
	current:       Wifi_Network, // the network in use, or the one it tries to join
	count:         u32,
	networks:      [WIFI_NETWORKS_MOST]Wifi_Network, // the strongest first
}

// What `data` holds. After a Note, Head, Body or Want the client goes on with More.
Response :: enum u32 {
	End, // the response is complete
	Note, // a line of progress, for a person
	Body, // a part of the page
	Failed, // the reason, as a line. Nothing follows
	Head, // the header fields, as lines. `status` is the HTTP status, and `text` the final URL after redirects
	Want, // the service needs the next part of the request's body: put it into `data`
}

// [spec:rfc-9110#9.3], and PATCH of https://www.rfc-editor.org/rfc/rfc5789.html
Http_Method :: enum u32 {
	Get,
	Head,
	Post,
	Put,
	Patch,
	Delete,
	Options,
}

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

// Whether a request may have a body. For GET and HEAD a body has no defined meaning.
// [spec:rfc-9110#9.3.1]
http_can_have_body :: proc "contextless" (method: Http_Method) -> bool {
	return method != .Get && method != .Head
}

NET_TEXT_BYTES_MOST :: 12 * 1024 // the longest URL, see lib:net/url
NET_DATA_BYTES      :: 64 * 1024
NET_HEAD_BYTES_MOST :: 16 * 1024 // our choice: header fields of a request

Net_Channel :: struct #align (4096) {
	turn:       Turn,
	op:         Net_Op,
	response:   Response,
	text_count: u32,
	data_count: u32,
	// Http, from the client: `data` holds header fields, each a line ending with \r\n, then the first part of the body
	method:     Http_Method,
	public_only: b32, // fail unless the host is on the public internet, for requests that a public page makes. Also for Tcp_Open and Ws_Open
	head_count: u32, // bytes of the fields
	body_bytes: u64, // of the whole body
	// To the client
	status:     u32,
	near:       b32, // with a Head: the page came from the local network, so its requests need no `public_only`
	taken:      u32,
	news:       u32, // rises when it is worth repeating a Recv or Accept that found nothing, or a Send that had too little room
	// From the client
	port:       u32,
	hops:       u32, // for Ping
	secure:     b32, // for Tcp_Open: use TLS 1.3, with a certificate that is valid for the host
	kind:       Ws_Kind, // both ways, as is the next, for Ws_Send and Ws_Recv
	is_last:    b32,
	// for Tcp_Listen: accept hosts beyond the local link. Needs Message.routed. Security 3.31 [doc:security#3]
	routed:     b32,
	text:       [NET_TEXT_BYTES_MOST]u8,
	data:       [NET_DATA_BYTES]u8,
}

// A client's side of a Net_Channel
Net :: struct {
	channel: ^Net_Channel,
	id:      u32,
	region:  sys.Handle,
	peer:    sys.Handle,
}

net_open :: proc "contextless" (m: ^Message) -> Net {
	return {connect(Net_Channel, m), m.id, m.region, m.peer}
}

// Sends a request, whose other fields are in the channel already. The response is there once net_answered returns true.
// False if `text` is too long.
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

// Converts a host to its ASCII form, for storing or comparing it, and waits for the result. `problem` says why it failed.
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

// Sends an HTTP request. Returns how many bytes of `body` fit into it: the service asks for the rest with Want. With only
// the first part in `body`, `body_bytes` is the size of the whole.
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

// False if `url` or `fields` is too long.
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

// Sends as much of `data` as fits into one request. The rest of the message goes into the next.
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

// Finds the next field called `name` in a Head, for fields that can occur more than once. Start with `at` 0.
http_field :: proc "contextless" (head, name: string, at: ^int) -> (value: string, ok: bool) {
	for at^ < len(head) {
		end := at^
		for end < len(head) && head[end] != '\n' {
			end += 1
		}
		line := head[at^:end]
		at^ = end + 1
		if len(line) > len(name) && line[len(name)] == ':' && strings.equal_fold(line[:len(name)], name) {
			return strings.trim_controls(line[len(name) + 1:]), true
		}
	}
	return
}
