package tool

// The registry itself. A new tool gets a line in Id and one here, and what runs it (`g_runners` in the
// terminal, or `program_main` in tools) does not compile or run without it.

Id :: enum u8 {
	// Files
	Ls,
	Cat,
	Cp,
	Mv,
	Rm,
	Mkdir,
	Wallpaper,
	// Text, from bytes to bytes
	Grep,
	Sed,
	Head,
	Tail,
	Cut,
	Wc,
	Sort,
	Hex,
	Sha256,
	Diff,
	Patch,
	// The network
	Net,
	Ping,
	Wget,
	// Sound
	Play,
	Tone,
	Vol,
	// The machine
	Log,
	Irq,
	Threads,
	Mem,
	Pci,
	Disks,
	Parts,
	Reboot,
	Halt,
	// The terminal
	Help,
	Cd,
	Run,
	Exit,
}

@(rodata)
tools := [Id]Tool {
	.Ls = {
		name   = "ls",
		about  = "list folders",
		args   = {{"path", .Path, .Any, false}},
		flags  = {{name = "r", about = "with all in them", feeder = true}},
		grants = {.Read},
	},
	.Cat = {
		name   = "cat",
		about  = "print files",
		args   = {{"path", .Path, .Some, false}},
		grants = {.Read},
	},
	.Cp = {
		name   = "cp",
		about  = "copy files",
		args   = {{"path", .Path, .Some, false}, {"to", .Path, .One, false}},
		grants = {.Read, .Write},
	},
	.Mv = {
		name   = "mv",
		about  = "rename or move files",
		args   = {{"path", .Path, .Some, false}, {"to", .Path, .One, false}},
		grants = {.Read, .Write},
	},
	.Rm = {
		name   = "rm",
		about  = "remove files and empty folders",
		args   = {{"path", .Path, .Some, false}},
		grants = {.Read, .Write},
	},
	.Mkdir = {
		name   = "mkdir",
		about  = "make folders",
		args   = {{"path", .Path, .Some, false}},
		grants = {.Write},
	},
	.Wallpaper = {
		name   = "wallpaper",
		about  = "put a PNG picture behind the windows",
		args   = {{"path", .Path, .One, false}},
		grants = {.Read, .Launch},
	},
	.Grep = {
		name   = "grep",
		about  = "lines that match a pattern",
		args   = {{"pattern", .Text, .One, false}, {"path", .Path, .Any, false}},
		flags  = {
			{name = "i", about = "letters match in either case"},
			{name = "n", about = "with the number of each line"},
			{name = "v", about = "the lines that do not match"},
			{name = "c", about = "only how many there are"},
			{name = "l", about = "only the names of files with one"},
			{name = "o", about = "only the parts that match"},
			{name = "r", about = "all files in folders", feeder = true},
			{name = "F", about = "the pattern is plain text"},
			{name = "E", about = "changes nothing: patterns are always extended"},
		},
		kind   = .Stream,
		grants = {.Read},
	},
	.Sed = {
		name   = "sed",
		about  = "change, pick or drop lines",
		args   = {{"script", .Text, .One, false}, {"path", .Path, .Any, false}},
		flags  = {
			{name = "n", about = "print only what the script says"},
			{name = "E", about = "changes nothing: patterns are always extended"},
		},
		kind   = .Stream,
		grants = {.Read},
	},
	.Head = {
		name   = "head",
		about  = "the first lines",
		args   = {{"path", .Path, .Any, false}},
		flags  = {{name = "n", about = "how many, or else 10", value = "count", type = .Number}},
		kind   = .Stream,
		grants = {.Read},
	},
	.Tail = {
		name   = "tail",
		about  = "the last lines, or all from one on",
		args   = {{"path", .Path, .Any, false}},
		flags  = {{name = "n", about = "how many, or else 10; +5 is all from line 5 on", value = "count", type = .Number}},
		kind   = .Stream,
		grants = {.Read},
	},
	.Cut = {
		name   = "cut",
		about  = "fields or characters of each line",
		args   = {{"path", .Path, .Any, false}},
		flags  = {
			{name = "f", about = "which fields, such as 1,3-5", value = "fields"},
			{name = "c", about = "which characters, instead of fields", value = "places"},
			{name = "d", about = "what is between fields, or else a tab", value = "sign"},
			{name = "w", about = "any spaces are between fields"},
		},
		kind   = .Stream,
		grants = {.Read},
	},
	.Wc = {
		name   = "wc",
		about  = "count lines, words and bytes",
		args   = {{"path", .Path, .Any, false}},
		flags  = {
			{name = "l", about = "only lines"},
			{name = "w", about = "only words"},
			{name = "c", about = "only bytes"},
		},
		kind   = .Stream,
		grants = {.Read},
	},
	.Sort = {
		name   = "sort",
		about  = "sort lines",
		args   = {{"path", .Path, .Any, false}},
		flags  = {
			{name = "n", about = "by number"},
			{name = "r", about = "backwards"},
			{name = "u", about = "without doubles"},
			{name = "k", about = "by this field and what follows", value = "field", type = .Number},
		},
		kind   = .Stream,
		grants = {.Read},
	},
	.Hex = {
		name   = "hex",
		about  = "show bytes",
		args   = {{"path", .Path, .Any, false}},
		kind   = .Stream,
		grants = {.Read},
	},
	.Sha256 = {
		name   = "sha256",
		about  = "sums that tell files apart",
		args   = {{"path", .Path, .Any, false}},
		kind   = .Stream,
		grants = {.Read},
	},
	.Diff = {
		name   = "diff",
		about  = "how two texts differ, as a patch",
		args   = {{name = "old", type = .Path}, {name = "new", type = .Path}},
		kind   = .Stream,
		grants = {.Read},
	},
	.Patch = {
		name   = "patch",
		about  = "change a file as a patch says",
		args   = {{name = "file", type = .Path, given = true}, {name = "patch", type = .Path, count = .Optional}},
		kind   = .Stream,
		grants = {.Read, .Write},
	},




	.Net = {
		name   = "net",
		about  = "describe the network, or set the clock by it",
		args   = {{"sync", .Literal, .Optional, false}, {"host", .Host, .Optional, false}},
		grants = {.Net},
	},
	.Ping = {
		name   = "ping",
		about  = "ask a host for four answers",
		args   = {{"host", .Host, .One, false}},
		grants = {.Net},
	},
	.Wget = {
		name   = "wget",
		about  = "get a page, and save it if there is a path",
		args   = {{"url", .Url, .One, false}, {"path", .Path, .Optional, false}},
		grants = {.Net, .Write},
	},
	.Play = {
		name   = "play",
		about  = "play a WAV file",
		args   = {{"path", .Path, .One, false}},
		grants = {.Read, .Audio},
	},
	.Tone = {
		name   = "tone",
		about  = "play a note for a second",
		args   = {{"hertz", .Number, .Optional, false}},
		grants = {.Audio},
	},
	.Vol = {
		name   = "vol",
		about  = "set the volume of everything",
		args   = {{"percent", .Number, .One, false}},
		grants = {.Audio, .Volume},
	},
	.Log     = {name = "log", about = "print the kernel log", grants = {.Telemetry}},
	.Irq     = {name = "irq", about = "count the interrupts", grants = {.Telemetry}},
	.Threads = {name = "threads", about = "list the threads", grants = {.Telemetry}},
	.Mem     = {name = "mem", about = "print physical memory use", grants = {.Telemetry}},
	.Pci     = {name = "pci", about = "list PCI devices", grants = {.Telemetry}},
	.Disks   = {name = "disks", about = "list disks", grants = {.Telemetry}},
	.Parts   = {name = "parts", about = "list partitions", grants = {.Telemetry}},
	.Reboot  = {name = "reboot", about = "reset the machine", grants = {.Power}},
	.Halt    = {name = "halt", about = "power off", grants = {.Power}},
	.Help = {
		name  = "help",
		about = "list all of this, or describe one",
		args  = {{"name", .Tool, .Optional, false}},
		kind  = .Prompt,
	},
	.Cd = {
		name   = "cd",
		about  = "go to a folder, or tell the current one",
		args   = {{"folder", .Folder, .Optional, false}},
		kind   = .Prompt,
		grants = {.Read},
	},
	.Run = {
		name   = "run",
		about  = "start a program in a window, with what the options give it",
		args   = {{"program", .Program, .One, false}, {"argument", .Text, .Any, false}},
		flags  = {
			{name = "file", about = "this file", value = "path", type = .Path},
			{name = "dir", about = "all in this folder", value = "path", type = .Folder},
			{name = "net", about = "the network", grants = {.Net}},
			{name = "audio", about = "sound", grants = {.Audio}},
			{name = "telemetry", about = "what the kernel counts", grants = {.Telemetry}},
			{name = "launch", about = "the right to start programs", grants = {.Launch}},
			{name = "clipboard", about = "the clipboard", grants = {.Clipboard}},
		},
		kind   = .Prompt,
		grants = {.Launch},
	},
	.Exit = {name = "exit", about = "close this terminal", kind = .Prompt},
}

@(rodata)
apps := [?]App {
	{
		name  = "edit",
		about = "a text editor",
		args  = {{"path", .Path, .One, false}},
	},
	{
		name   = "files",
		about  = "look through folders and change them",
		args   = {{"folder", .Folder, .Optional, false}},
		grants = {.Launch},
		alone  = true,
	},
	{
		name  = "imgview",
		about = "show a PNG picture",
		args  = {{"path", .Path, .One, false}},
	},
	{
		name   = "sysmon",
		about  = "watch processors, memory and threads",
		grants = {.Telemetry},
		alone  = true,
	},
	{
		name  = "terminal",
		about = "one more of these",
		alone = true,
	},
	{
		name    = "launcher",
		about   = "choose a program or window: Super+R",
		overlay = true,
	},
}