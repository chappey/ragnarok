package typed

import "lib:encoding/hex"
import "lib:encoding/ini"

// What a person may type for a wireless network, for all who ask for it. Apart from lib:net/wifi, as they join none.

NAME_MOST :: 32 // bytes. IEEE 802.11-2020, 9.4.2.2

PASSPHRASE_MOST :: 64 // the 63 characters of one, or 64 digits

PASSPHRASE_RULE :: "It takes 8 to 63 characters, or 64 hexadecimal digits"

// As master_key takes it. IEEE 802.11-2020, J.4
passphrase_is_good :: proc "contextless" (text: string) -> bool {
	if len(text) < 8 || len(text) > PASSPHRASE_MOST {
		return false
	}
	for c in transmute([]u8)text {
		if len(text) == 64 ? hex.digit_value(c) > 15 : c < ' ' || c > '~' {
			return false
		}
	}
	return true
}

NOT_KEPT :: "Its name or passphrase does not fit into wifi.ini, so it is forgotten at a restart"
NOT_SAVED :: "It could not be saved in wifi.ini, so it is forgotten at a restart: " // and why

// Whether both survive as lines of the file that keeps them. Any bytes can be a name. Services 4.18
// [doc:services/04#4], 38
is_kept :: proc "contextless" (name, passphrase: string) -> bool {
	buffer: [256]u8
	w := ini.Writer{into = buffer[:]}
	return ini.put(&w, "network", "ssid", name) == .None && ini.put(&w, "network", "passphrase", passphrase) == .None
}