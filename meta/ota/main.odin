package ota

import "core:crypto"
import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// Remote control, pairing, OTA deployment, and mesh networking: odin run meta/ota -- <command>

BUILD_DIR       :: "build"
CACHE_DIR       :: BUILD_DIR + "/cache"
SYSTEM_IMAGE    :: BUILD_DIR + "/ragnarok.img"
KEY_FILE        :: BUILD_DIR + "/lms.key"
PUBLIC_FILE     :: CACHE_DIR + "/lms.pub"
PUPPET_FILE     :: BUILD_DIR + "/puppet.key"
PUPPET_BYTES    :: 32
FIRMWARE_FOLDER :: BUILD_DIR + "/firmware"
FIRMWARE_FILE   :: FIRMWARE_FOLDER + "/iwlwifi-8265-36.ucode"

Digest :: [32]u8

USAGE :: `Commands:
  rpc [--port=<port>] [--host=<ip> [--key=build/puppet.key]] <method> [json]
             send a request to a local VM (default port 47110) or a machine on the network; - reads JSON from
             stdin, and 'rpc describe' lists all methods
  rpc screenshot [f.png [x,y,w,h]]
             save what is on its screen, or a part of it
  rpc get <path there> <path here>
  rpc put <path here> <path there>
             transfer a file of any size, where a path there is such as 1:/notes/a.txt
  pair [--key=build/puppet.key] [--show]
             ask for the key that a machine shows in its settings, and keep it for 'rpc' and 'deploy'; or show
             ours, to be typed there
  deploy [--host=<ip> [--key=build/puppet.key]] [--reboot] [--full] [--firmware=<path> | --no-firmware]
             build the signed system via 'meta' and deploy it to a running machine. Only changed files are sent,
             or all with --full. Extra build flags (--fast, --release, --debug, --rebuild, --all, -j<n>) are
             forwarded to 'meta'
  mesh <command>
             be part of a mesh of machines that know each other by their keys, with build/mesh/mesh.ini, or
             another folder with --dir=<folder>. A path there begins with a volume, such as 1:/notes
    keygen [--name=<name>]          make the key of this computer, and say what others put into their lists
    hub [--listen=:47111] [--peers=<file>]
                                    be the one that others connect to, and through which they reach each other
    status                          who is there, since when, and how it is reached
    rpc --peer=<name> <method> [json]
    deploy --peer=<name> [--reboot] as the commands of that name do
    ls | get | put | mkdir | rm --peer=<name> <path> [<path>]
                                    list, bring, take there, make a folder, remove
    cpu --peer=<name> [--input] <tool> [arguments]
                                    run a line of tools there; --input gives it what comes in here
             All but the first two take --hub=<host:port> instead of the hub in the list, and those with a
             --peer take --at=<host:port> to reach it without one
`

main :: proc() {
	context.allocator = context.temp_allocator // short-lived process: never free
	if err := os.set_working_directory(#directory + "/../.."); err != nil {
		fail("cannot enter the repository root: %v", err)
	}
	os.make_directory_all(BUILD_DIR)

	command := os.args[1] if len(os.args) > 1 else ""
	rest := os.args[min(len(os.args), 2):]
	switch command {
	case "rpc":
		to: Rpc_Target
		to, rest = rpc_target_read(rest)
		if len(rest) > 0 && strings.has_prefix(rest[0], "--") {
			fail("unknown option '%s'\n%s", rest[0], USAGE)
		}
		rpc(to, rest[0] if len(rest) > 0 else "", rest[1] if len(rest) > 1 else "", rest[2] if len(rest) > 2 else "")
	case "pair":
		pair(rest)
	case "mesh":
		mesh_command(rest)
	case "deploy":
		deploy(rest)
	case "help", "":
		fmt.print(USAGE)
	case:
		fail("unknown command '%s'\n%s", command, USAGE)
	}
}

fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprint("Error: ")
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

read_file :: proc(path: string) -> []u8 {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", path, err)
	}
	return data
}

write_file :: proc(path: string, data: []u8) {
	if err := os.write_entire_file(path, data); err != nil {
		fail("cannot write %s: %v", path, err)
	}
}

concat :: proc(parts: ..[]string) -> []string {
	all: [dynamic]string
	for p in parts {
		append(&all, ..p)
	}
	return all[:]
}

option_split :: proc(arg: string) -> (name, value: string) {
	at := strings.index_byte(arg, '=')
	return arg if at < 0 else arg[:at], "" if at < 0 else arg[at + 1:]
}

port_read :: proc(text: string) -> int {
	port, ok := strconv.parse_int(text, 10)
	if !ok || port < 1 || port > 65535 {
		fail("'%s' is not a port", text)
	}
	return port
}

digest_of :: proc(data: []u8) -> (digest: Digest) {
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, data)
	sha2.final(&h, digest[:])
	return
}

put :: proc(b: []u8, off: int, v: $T) {
	v := v
	copy(b[off:], (cast([^]u8)&v)[:size_of(T)])
}

size_text :: proc(bytes: i64) -> string {
	if bytes < 1e9 {
		return fmt.tprintf("%.1f MB", f64(bytes) / 1e6)
	}
	return fmt.tprintf("%.1f GB", f64(bytes) / 1e9)
}

// The secret that a machine and this computer share.
puppet_key :: proc(make := false, path := PUPPET_FILE) -> []u8 {
	if make && !os.exists(path) {
		key: [PUPPET_BYTES]u8
		crypto.rand_bytes(key[:])
		f, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_EXCL, {.Read_User, .Write_User})
		if err != nil {
			fail("cannot make %s: %v", path, err)
		}
		n, write_err := os.write(f, key[:])
		os.close(f)
		if write_err != nil || n != len(key) {
			fail("cannot write %s: %v", path, write_err)
		}
	}
	if !os.exists(path) {
		fail("there is no %s, which has the key of the machine. 'pair' makes it from the one that the settings there show", path)
	}
	key := read_file(path)
	if len(key) != PUPPET_BYTES {
		fail("%s is not a key", path)
	}
	return key
}

// Takes the key that a machine shows, or shows ours for typing it there. Services 71.6
pair :: proc(args: []string) {
	path, shows := PUPPET_FILE, false
	for arg in args {
		name, value := option_split(arg)
		switch {
		case name == "--key" && value != "": path = value
		case arg == "--show":                shows = true
		case:                                fail("unknown option '%s'\n%s", arg, USAGE)
		}
	}
	if shows {
		key := puppet_key(make = true, path = path)
		for b, i in key {
			fmt.printf("%s%02x", " " if i > 0 && i % 4 == 0 else "", b)
		}
		fmt.println()
		return
	}
	if os.exists(path) {
		fail("%s is there already, for the machines that have it. --key=<path> puts another key elsewhere, and 'pair --show' shows this one, to be typed into the settings of the machine", path)
	}
	key: [PUPPET_BYTES]u8
	count := 0
	for c in transmute([]u8)line_ask("The key that the machine shows: ") {
		digit := strings.index_byte("0123456789abcdef", c | 0x20)
		switch {
		case c == ' ': continue
		case digit < 0, count == 2 * PUPPET_BYTES:
			fail("a key has %d digits, of 0 to 9 and a to f", 2 * PUPPET_BYTES)
		}
		key[count / 2] = key[count / 2] << 4 | u8(digit)
		count += 1
	}
	if count != 2 * PUPPET_BYTES {
		fail("a key has %d digits, and those were %d", 2 * PUPPET_BYTES, count)
	}
	f, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_EXCL, {.Read_User, .Write_User})
	if err != nil {
		fail("cannot make %s: %v", path, err)
	}
	n, write_err := os.write(f, key[:])
	os.close(f)
	if write_err != nil || n != len(key) {
		os.remove(path)
		fail("cannot write %s: %v", path, write_err)
	}
	fmt.printfln("Wrote %s. 'rpc --host=<ip> windows' tries it, with the address that the machine shows", path)
}

// A line from the input, where no history keeps it.
line_ask :: proc(question: string) -> string {
	fmt.eprint(question)
	line: [dynamic]u8
	for {
		c: [1]u8
		n, err := os.read(os.stdin, c[:])
		if err != nil || n == 0 || c[0] == '\n' {
			break
		}
		append(&line, c[0])
	}
	return strings.trim_right(string(line[:]), "\r")
}
