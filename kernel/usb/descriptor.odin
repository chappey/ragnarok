#+private
package usb

// Descriptors: what a device says about itself, read one after the other out of its configuration.

import "kernel:dsa"

// Takes the next one off. Its reader starts after the length and the type. USB 2.0, 9.5
descriptor_next :: proc "contextless" (r: ^dsa.Reader) -> (type: u8, body: dsa.Reader, ok: bool) {
	start := r.at
	length := int(dsa.reader_read(r, u8))
	type = dsa.reader_read(r, u8)
	if length < 2 || !dsa.reader_skip(r, length - 2) {
		return
	}
	return type, {data = r.data[start:][:length], at = 2}, true
}

// USB 2.0, 9.6.5
Interface_Descriptor :: struct {
	number, alternate, class, subclass, protocol: u8,
}

interface_read :: proc "contextless" (body: dsa.Reader) -> (d: Interface_Descriptor, ok: bool) {
	r := body
	d.number = dsa.reader_read(&r, u8)
	d.alternate = dsa.reader_read(&r, u8)
	dsa.reader_skip(&r, 1) // how many endpoints
	d.class = dsa.reader_read(&r, u8)
	d.subclass = dsa.reader_read(&r, u8)
	d.protocol = dsa.reader_read(&r, u8)
	return d, !r.failed
}

// USB 2.0, 9.6.6
Endpoint_Descriptor :: struct {
	address:  u8, // the top bit is set if it sends
	kind:     Endpoint_Kind,
	packet:   u16, // wMaxPacketSize
	interval: u8,
}

Endpoint_Kind :: enum u8 {
	Control,
	Isochronous,
	Bulk,
	Interrupt,
}

// Not ok if it has no number or takes nothing.
endpoint_read :: proc "contextless" (body: dsa.Reader) -> (d: Endpoint_Descriptor, ok: bool) {
	r := body
	d.address = dsa.reader_read(&r, u8)
	d.kind = Endpoint_Kind(dsa.reader_read(&r, u8) & 3)
	d.packet = dsa.reader_read(&r, u16)
	d.interval = dsa.reader_read(&r, u8)
	return d, !r.failed && d.address & 0xF != 0 && d.packet & 0x7FF != 0
}

// Whether it is one that keyboards, mice and hubs report by.
endpoint_reports :: proc "contextless" (d: Endpoint_Descriptor) -> bool {
	return d.kind == .Interrupt && d.address & 0x80 != 0
}
