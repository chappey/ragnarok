#+vet !unused-procedures
package mesh

import "../../encoding/ini"
import "../../fmt"

/*
mesh.ini: who this machine is, and who may do what here. It has no secrets, as the key of the machine is in a file beside
it. What is not understood gives nobody anything. Services 76.3

  [node]
  name = laptop
  hub = hub.example.org:47111     the one that this machine stays connected to
  hub_key = <64 digits>
  listen = 47111                  others can connect to this machine, too
  routed = true                   also those that are not on the same link. Security 3.31
  relays = true                   it is a hub

  [peer desk]
  key = <64 digits>
  rights = rpc fs cpu
  export = 1:/notes               a folder for fs and cpu, as often as needed
  reads = 1:/photos               the same, only to read
*/

PORT         :: 47111 // our choice
PEERS_MOST   :: 32 // our choice
EXPORTS_MOST :: 8 // our choice

Export :: struct {
	path:   string,
	writes: bool,
}

Peer :: struct {
	name:    string,
	key:     Public_Key,
	rights:  Services,
	exports: [EXPORTS_MOST]Export,
	export_count: int,
	seen:    u64, // when something last came from it, or 0
}

// All texts lie in what was read.
Config :: struct {
	name:    string,
	hub:     string, // the host
	hub_port: u16,
	hub_key: Public_Key,
	port:    u16, // 0: nobody can connect to us
	routed:  bool,
	relays:  bool,
	peers:   [PEERS_MOST]Peer,
	count:   int,
}

// `text` has to stay. Returns what is wrong with the file, or "": then nothing has changed.
config_read :: proc "contextless" (c: ^Config, text: string) -> string {
	@(static) fresh: Config
	fresh = {}
	r := ini.reader(text)
	for section, key, value in ini.next(&r) {
		if section == "node" {
			switch key {
			case "name":
				if !is_name(value) {
					return "The name of a machine has 1 to 32 small letters, digits or -"
				}
				fresh.name = value
			case "hub":
				ok: bool
				if fresh.hub, fresh.hub_port, ok = address_read(value); !ok || fresh.hub == "" {
					return "hub is a host and a port"
				}
			case "hub_key":
				ok: bool
				if fresh.hub_key, ok = key_read(value); !ok {
					return "hub_key is a key, of 64 digits"
				}
			case "listen":
				port, ok := fmt.parse_u64(value)
				if !ok || port == 0 || port > 65535 {
					return "listen is a port"
				}
				fresh.port = u16(port)
			case "routed": fresh.routed = value == "true"
			case "relays": fresh.relays = value == "true"
			}
			continue
		}
		if len(section) < 6 || section[:5] != "peer " {
			continue
		}
		name := section[5:]
		if !is_name(name) {
			return "The name of a machine has 1 to 32 small letters, digits or -"
		}
		peer: ^Peer
		for &p in fresh.peers[:fresh.count] {
			if p.name == name {
				peer = &p
			}
		}
		if peer == nil {
			if fresh.count == PEERS_MOST {
				return "There are more than 32 machines"
			}
			peer = &fresh.peers[fresh.count]
			fresh.count += 1
			peer.name = name
		}
		switch key {
		case "key":
			ok: bool
			if peer.key, ok = key_read(value); !ok {
				return "key is a key, of 64 digits"
			}
		case "rights":
			for rest := value; rest != ""; {
				word := word_take(&rest)
				for known, service in service_names {
					if word == known {
						peer.rights += {service}
					}
				}
			}
		case "export", "reads":
			if peer.export_count == EXPORTS_MOST {
				return "A machine has at most 8 exports"
			}
			peer.exports[peer.export_count] = {value, key == "export"}
			peer.export_count += 1
		}
	}
	if fresh.name == "" {
		return "[node] needs a name"
	}
	if fresh.hub != "" && fresh.hub_key == {} {
		return "hub needs a hub_key"
	}
	for &p, i in fresh.peers[:fresh.count] {
		if p.key == {} {
			return "Each [peer] needs a key"
		}
		for other in fresh.peers[:i] {
			if other.key == p.key {
				return "Two machines have the same key"
			}
		}
		if old := peer_find(c, p.key); old >= 0 {
			p.seen = c.peers[old].seen
		}
	}
	c^ = fresh
	return ""
}

// Its place in the list, or -1.
peer_find :: proc "contextless" (c: ^Config, key: Public_Key) -> int {
	for p, i in c.peers[:c.count] {
		if p.key == key {
			return i
		}
	}
	return -1
}

peer_named :: proc "contextless" (c: ^Config, name: string) -> ^Peer {
	for &p in c.peers[:c.count] {
		if p.name == name {
			return &p
		}
	}
	return nil
}

is_name :: proc "contextless" (text: string) -> bool {
	for i in 0 ..< len(text) {
		switch text[i] {
		case 'a' ..= 'z', '0' ..= '9', '-':
		case: return false
		}
	}
	return text != "" && len(text) <= NAME_MOST
}

key_read :: proc "contextless" (text: string) -> (key: Public_Key, ok: bool) {
	if len(text) != 2 * KEY_BYTES {
		return
	}
	for i in 0 ..< len(text) {
		digit := fmt.hex_digit(text[i])
		if digit > 15 {
			return {}, false
		}
		key[i / 2] = key[i / 2] << 4 | digit
	}
	return key, key != {}
}

key_text :: proc "contextless" (key: Public_Key) -> (text: [2 * KEY_BYTES]u8) {
	digits := "0123456789abcdef"
	for b, i in key {
		text[2 * i], text[2 * i + 1] = digits[b >> 4], digits[b & 15]
	}
	return
}

// "host:port", "host", or ":port". An IPv6 address with a port has brackets around it.
address_read :: proc "contextless" (text: string) -> (host: string, port: u16, ok: bool) {
	colon, colons := -1, 0
	for i in 0 ..< len(text) {
		if text[i] == ':' {
			colon = i
			colons += 1
		}
	}
	host = text
	bracket := len(text) > 0 && text[0] == '['
	port = PORT
	if colons == 1 || bracket && colon > 0 && text[colon - 1] == ']' {
		value, good := fmt.parse_u64(text[colon + 1:])
		if !good || value == 0 || value > 65535 {
			return
		}
		host, port = text[:colon], u16(value)
	}
	if bracket {
		if len(host) < 3 || host[len(host) - 1] != ']' {
			return
		}
		host = host[1:len(host) - 1]
	}
	return host, port, true
}

@(private)
word_take :: proc "contextless" (rest: ^string) -> string {
	text, end := rest^, 0
	for end < len(text) && text[end] != ' ' {
		end += 1
	}
	rest^ = text[min(end + 1, len(text)):]
	return text[:end]
}