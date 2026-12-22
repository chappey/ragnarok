package meta

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../userspace/lib/crypto/certificate"

ROOTS :: "userspace/programs/net/roots.bin"

// Makes the list of authorities that TLS trusts from a PEM bundle, such as the one of Mozilla that
// comes with Git and curl. Each is the DER of its name and of its key, with 16 bits of length before
// either. Those with a key that we cannot check are left out.
roots_make :: proc(bundle: string) {
	out: [dynamic]u8
	kept, left := 0, 0
	rest := string(read_file(bundle))
	for {
		start := strings.index(rest, "-----BEGIN CERTIFICATE-----")
		end := strings.index(rest, "-----END CERTIFICATE-----")
		if start < 0 || end < start {
			break
		}
		text, _ := strings.remove_all(rest[start + len("-----BEGIN CERTIFICATE-----"):end], "\n")
		text, _ = strings.remove_all(text, "\r")
		rest = rest[end + len("-----END CERTIFICATE-----"):]
		data, err := base64.decode(text)
		c: certificate.Certificate
		if err != nil || certificate.certificate_read(data, &c) != .None || c.not_after < time.time_to_unix(time.now()) {
			left += 1
			continue
		}
		for part in ([2][]u8{c.subject, c.key_info}) {
			append(&out, u8(len(part) >> 8), u8(len(part)))
			append(&out, ..part)
		}
		kept += 1
	}
	if kept == 0 {
		fail("no certificates in %s", bundle)
	}
	if err := os.write_entire_file(ROOTS, out[:]); err != nil {
		fail("cannot write %s: %v", ROOTS, err)
	}
	fmt.printfln("Wrote %s: %d authorities, %d left out", ROOTS, kept, left)
}
