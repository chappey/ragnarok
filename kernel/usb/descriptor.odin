#+private
package usb

// Parses the descriptors in a configuration.

import "kernel:dsa"

// Reads the next descriptor. `body` starts after the length and the type. [spec:usb-2.0#9.5]
descriptor_next :: proc "contextless" (r: ^dsa.Reader) -> (type: u8, body: dsa.Reader, ok: bool) {
	start := r.at
	length := int(dsa.reader_read(r, u8))
	type = dsa.reader_read(r, u8)
	if length < 2 || !dsa.reader_skip(r, length - 2) {
		return
	}
	return type, {data = r.data[start:][:length], at = 2}, true
}

// [spec:usb-2.0#9.6.5]
Interface_Descriptor :: struct {
	number, alternate, class, subclass, protocol: u8,
}

interface_read :: proc "contextless" (body: dsa.Reader) -> (d: Interface_Descriptor, ok: bool) {
	r := body
	d.number = dsa.reader_read(&r, u8)
	d.alternate = dsa.reader_read(&r, u8)
	dsa.reader_skip(&r, 1) // bNumEndpoints
	d.class = dsa.reader_read(&r, u8)
	d.subclass = dsa.reader_read(&r, u8)
	d.protocol = dsa.reader_read(&r, u8)
	return d, !r.failed
}

// [spec:usb-2.0#9.6.6]
Endpoint_Descriptor :: struct {
	address:  u8, // the top bit is set for IN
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

// Not ok if the endpoint number or the packet size is 0.
endpoint_read :: proc "contextless" (body: dsa.Reader) -> (d: Endpoint_Descriptor, ok: bool) {
	r := body
	d.address = dsa.reader_read(&r, u8)
	d.kind = Endpoint_Kind(dsa.reader_read(&r, u8) & 3)
	d.packet = dsa.reader_read(&r, u16)
	d.interval = dsa.reader_read(&r, u8)
	return d, !r.failed && d.address & 0xF != 0 && d.packet & 0x7FF != 0
}

// Whether this is an interrupt IN endpoint, as keyboards, mice and hubs use.
endpoint_reports :: proc "contextless" (d: Endpoint_Descriptor) -> bool {
	return d.kind == .Interrupt && d.address & 0x80 != 0
}
