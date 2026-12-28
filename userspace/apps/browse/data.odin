package browse

import "lib:net/url"

/*
Pictures that are in the page itself, as data URLs: https://www.rfc-editor.org/rfc/rfc2397.html#section-3
*/

// Finds such a picture, or makes one as if it had come from a server.
data_picture :: proc "contextless" (reference: string) -> (k: Key, ok: bool) {
	d := url.data_open(reference) or_return
	// It is far too long to be an address, so its hash stands for it.
	name: [len("data:") + 16]u8
	at := copy(name[:], "data:")
	hash := address_hash(reference)
	hex := "0123456789abcdef"
	for i in 0 ..< uint(16) {
		name[at + int(i)] = hex[hash >> (60 - 4 * i) & 15]
	}
	if k, ok = resource_find(string(name[:])); ok {
		return
	}
	if k, ok = resource_new(string(name[:]), part = true); !ok {
		return
	}
	r := resource_of(k)
	r.type, r.state = .Picture, .Body // so that nothing takes its place meanwhile
	part: [3 * 256]u8
	for {
		count, fine := url.data_next(&d, part[:])
		if !fine || !resource_add(r, part[:count]) {
			resource_fail(r, "The picture in the page is damaged")
			break
		}
		if count == 0 {
			r.state = .Done
			break
		}
	}
	return k, true
}
