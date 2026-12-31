package bridge

import "lib:encoding/json"
import "lib:fmt"
import "lib:ipc"
import "lib:system/registry"

// All that somebody needs to know who has never seen this system. It comes from the registry, so it is
// always what the prompt has as well. [doc:services/22-registry#22], [doc:services/24-bridge#24] (24.4)

describe :: proc "contextless" (_: []json.Value) -> bool {
	ipc.telemetry_refresh(g_telemetry)
	w := &g_out
	result_begin()
	text_put("os", "Ragnarok")
	text_put("version", ipc.VERSION)

	json.name(w, "methods")
	json.array_begin(w)
	for m in g_methods {
		json.object_begin(w)
		text_put("name", m.name)
		text_put("summary", m.about)
		json.name(w, "params")
		json.array_begin(w)
		for p in m.params {
			json.text_put(w, p.name)
		}
		json.array_end(w)
		json.name(w, "example")
		json.object_begin(w)
		for p in m.params {
			if p.example != "" {
				json.name(w, p.name)
				json.raw_put(w, transmute([]u8)p.example)
			}
		}
		json.object_end(w)
		json.object_end(w)
	}
	json.array_end(w)

	json.name(w, "tools")
	json.array_begin(w)
	for &t in registry.utilities {
		json.object_begin(w)
		entry_put(&t)
		bool_put("callable", t.kind != .Prompt && t.grants & {.Launch, .Power, .Volume} == {})
		bool_put("stdin", registry.reads_input(&t))
		@(static, rodata) names := [registry.Grant]string {
			.Read = "read", .Write = "write", .Net = "net", .Tcp = "net", .Audio = "audio",
			.Telemetry = "telemetry", .Launch = "launch", .Power = "power", .Volume = "volume", .Record = "record",
		}
		json.name(w, "needs")
		json.array_begin(w)
		for name, grant in names {
			if grant in t.grants {
				json.text_put(w, name)
			}
		}
		json.array_end(w)
		json.object_end(w)
	}
	json.array_end(w)

	json.name(w, "apps")
	json.array_begin(w)
	at := 0
	for a in registry.app_next(&at) {
		if !a.overlay {
			json.object_begin(w)
			entry_put(a)
			json.object_end(w)
		}
	}
	json.array_end(w)

	json.name(w, "volumes")
	json.array_begin(w)
	for &f in g_files {
		if f.channel == nil || f.volume >= ipc.PARTITIONS_MOST {
			continue
		}
		p := g_telemetry.partitions[f.volume]
		count := 0
		for count < len(p.name) && p.name[count] != 0 {
			count += 1
		}
		path: [24]u8
		json.object_begin(w)
		text_put("path", fmt.bprintf(path[:], "%i:/", f.volume))
		text_put("name", string(p.name[:count]))
		number_put("bytes", p.blocks * u64(p.block_size))
		if room, error := ipc.fs_room(&f); error == .None {
			number_put("free", room.free)
		}
		bool_put("writable", f.writable)
		json.object_end(w)
	}
	json.array_end(w)
	return true
}

entry_put :: proc "contextless" (e: ^registry.Entry) {
	w := &g_out
	buffer: [128]u8
	text_put("name", e.name)
	text_put("summary", e.about)
	text_put("usage", registry.usage(e, buffer[:]))
	json.name(w, "flags")
	json.array_begin(w)
	for f in e.flags {
		dashed: [32]u8
		n := copy(dashed[:], "-" if len(f.name) == 1 else "--")
		n += copy(dashed[n:], f.name)
		json.object_begin(w)
		text_put("name", string(dashed[:n]))
		text_put("summary", f.about)
		if f.value != "" {
			text_put("value", f.value)
			text_put("type", g_types[f.type])
		}
		json.object_end(w)
	}
	json.array_end(w)
	json.name(w, "args")
	json.array_begin(w)
	for a in e.args {
		@(static, rodata) counts := [registry.Count]string{.One = "one", .Optional = "optional", .Some = "one or more", .Any = "any"}
		json.object_begin(w)
		text_put("name", a.name)
		text_put("type", g_types[a.type])
		text_put("count", counts[a.count])
		json.object_end(w)
	}
	json.array_end(w)
	if len(e.verbs) > 0 {
		json.name(w, "verbs")
		json.array_begin(w)
		for &v in e.verbs {
			json.object_begin(w)
			entry_put(&v)
			json.object_end(w)
		}
		json.array_end(w)
	}
}

@(rodata)
g_types := [registry.Type]string {
	.Text          = "text",
	.Literal       = "this word",
	.Number        = "number",
	.Path          = "path",
	.Folder        = "folder",
	.Either        = "file or folder",
	.Either_New    = "file or folder",
	.Output        = "path of a file to write",
	.Output_Folder = "folder to write to",
	.Output_Twice  = "folder to write to",
	.Page          = "path of a file, or the address of a page",
	.Far_Path      = "path of a file, or user@host:path",
	.Far_Output    = "path of a file to write, or user@host:path",
	.Host          = "host",
	.Url           = "url",
	.Utility       = "utility",
	.Program       = "program",
	.Near          = "folder",
}
