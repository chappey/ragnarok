package wasm_tool

import "lib:ipc"
import "lib:strconv"
import "lib:system/utility"

@(private="file")
NEVER :: ~u64(0) // the hash of nothing that was looked at

/*
Runs the module each time its source has changed, until somebody stops the line. The service of the volume tells of
changes, so this sleeps in between and looks at nothing. Services 67.9
*/
watch :: proc "contextless" (module, source: utility.Word) -> ! {
	seen_source, seen_module := ipc.fs_watch(source.files), ipc.fs_watch(module.files)
	module_read(module)
	last := NEVER
	for {
		// A module may write its own source, and a save may change nothing: only other contents count.
		if now := source_hash(source); now != last {
			last = now
			if now == 0 {
				say(source.text, " is not there")
			} else {
				run_told(source.text)
			}
		}
		for !ipc.fs_changed(source.files, &seen_source) {
			if ipc.fs_changed(module.files, &seen_module) {
				module_read(module)
				last = NEVER
				break
			}
			if utility.unwanted() {
				utility.finish()
			}
			ipc.wake_wait()
		}
	}
}

run_told :: proc "contextless" (name: string) {
	begun := ipc.now_us()
	g_error_count = 0
	code, error := run()
	if g_error_count > 0 {
		say(string(g_errors[:g_error_count]))
	}
	if error != "" {
		say(error)
	}
	digits: [2][20]u8
	took := strconv.format_u64(&digits[0], (ipc.now_us() - begun) / 1000)
	if code != 0 {
		say("failed with ", strconv.format_u64(&digits[1], u64(code)), " after ", took, " ms. Waiting for ", name)
	} else {
		say("done in ", took, " ms. Waiting for ", name)
	}
}

say :: proc "contextless" (parts: ..string) {
	utility.put("wasm: ")
	for part in parts {
		utility.put(part)
	}
	utility.put("\n")
	utility.flush()
}

// Tells contents apart: FNV-1a, http://www.isthe.com/chongo/tech/comp/fnv/. 0: there is no such file.
source_hash :: proc "contextless" (source: utility.Word) -> u64 {
	f := source.files
	if ipc.fs_call(f, .Open) != .None || f.channel.is_directory {
		return 0
	}
	hash := u64(14695981039346656037)
	at := u64(0)
	for {
		data, error := ipc.fs_read(f, at)
		if error != .None {
			return 0
		}
		if len(data) == 0 {
			return max(hash, 1)
		}
		for c in data {
			hash = (hash ~ u64(c)) * 1099511628211
		}
		at += u64(len(data))
	}
}
