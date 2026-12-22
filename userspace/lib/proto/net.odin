package proto

/*
The network: the response to a request comes in chunks, each of which the client asks for. Services 4
*/

Net_Op :: enum u32 {
	None,
	Status, // describe the network
	Ping, // the host in `text`
	Get, // the page at the URL in `text`
	More, // go on after a response
	Cancel, // no more of it. This gets no response
	Sync, // set the clock by the time server in `text`, or by the usual one
}

// What `data` holds. More may follow after a Note or a Body.
Response :: enum u32 {
	End, // nothing: that was all
	Note, // a line for whoever reads along
	Body, // a part of the page
	Failed, // a line saying why. Nothing follows
}

NET_TEXT_BYTES_MOST :: 2048 // our choice
NET_DATA_BYTES      :: 64 * 1024

Net_Channel :: struct #align (4096) {
	turn:       Turn,
	op:         Net_Op,
	response:   Response,
	text_count: u32,
	data_count: u32,
	text:       [NET_TEXT_BYTES_MOST]u8,
	data:       [NET_DATA_BYTES]u8,
}
