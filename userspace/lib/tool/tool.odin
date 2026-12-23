#+vet !unused-procedures
/*
The registry of all tools and apps: what each does, takes and needs. Help, completion, the check of what
was typed and the options of a tool all come from here, so no other list of them exists. Services 22
*/
package tool

import "lib:ipc"

// What a word means.
Type :: enum u8 {
	Text,
	Literal, // the name of the argument itself
	Number,
	Path, // of a file or folder
	Folder,
	Either, // a file, or a folder and all in it, for an app: whoever starts it looks which it is
	Host,
	Url,
	Tool, // the name of a tool or app
	Program, // a name or a path. All words behind it are for that program
}

Count :: enum u8 {
	One,
	Optional,
	Some, // one or more
	Any,
}

Arg :: struct {
	name:  string,
	type:  Type,
	count: Count,
	given: bool, // to a stream tool: it can use the file or folder itself, instead of being fed what is in it
}

Flag :: struct {
	name:   string, // behind one dash if it is a letter, else behind two
	about:  string,
	value:  string, // the name of what has to follow, if anything
	type:   Type, // of that
	feeder: bool, // for whoever feeds the tool: it says which files, and not what to do with them
	grants: ipc.Run_Flags, // what it gives to a program that is started
}

Entry :: struct {
	name:  string,
	about: string,
	args:  []Arg,
	flags: []Flag,
}

// What whoever runs a tool must hold.
Grant :: enum u8 {
	Read,
	Write,
	Net,
	Audio,
	Telemetry,
	Launch,
	Power,
	Volume,
}
Grants :: bit_set[Grant; u8]

@(rodata)
grant_names := [Grant]string {
	.Read      = "files to read",
	.Write     = "files to write",
	.Net       = "the network",
	.Audio     = "sound",
	.Telemetry = "telemetry",
	.Launch    = "starting programs",
	.Power     = "the power switch",
	.Volume    = "the volume of all",
}

Kind :: enum u8 {
	Builtin, // done by whoever runs the line
	Stream, // a program between two pipes, which is fed the files among its words
	Prompt, // changes the terminal it is typed in, and means nothing anywhere else
}

// Without a window and without questions: the same words give the same result.
Tool :: struct {
	using entry: Entry,
	kind:        Kind,
	grants:      Grants, // for Stream: only if it is given files
}

// Where the launcher lists an app.
Category :: enum u8 {
	System,
	Utilities,
	Media,
	Games,
	Programs, // what is not of the system
}

@(rodata)
category_names := [Category]string {
	.System    = "System",
	.Utilities = "Utilities",
	.Media     = "Media",
	.Games     = "Games",
	.Programs  = "Programs",
}

// A program with a window, for a person.
App :: struct {
	using entry: Entry,
	category:    Category,
	grants:      ipc.Run_Flags, // besides the files among its arguments. .Audio: if whoever starts it has that
	alone:       bool, // it makes sense without arguments
	overlay:     bool, // only the window manager opens it
}

// -- Looking things up --

tool_find :: proc "contextless" (name: string) -> (id: Id, ok: bool) {
	for &t, i in tools {
		if t.name == name {
			return i, true
		}
	}
	return
}

app_find :: proc "contextless" (name: string) -> ^App {
	for &a in apps {
		if a.name == name {
			return &a
		}
	}
	return nil
}

flag_find :: proc "contextless" (e: ^Entry, name: string) -> ^Flag {
	for &f in e.flags {
		if f.name == name {
			return &f
		}
	}
	return nil
}

// What stands at a place among the arguments, or nil. If one of them repeats there is no end.
arg_at :: proc "contextless" (e: ^Entry, place: int) -> ^Arg {
	if place < len(e.args) {
		return &e.args[place]
	}
	for a in e.args {
		if a.count >= .Some {
			return &e.args[len(e.args) - 1]
		}
	}
	return nil
}

// Whether a stream tool gets what is in the file that stands there, and does not hear of the word itself.
is_fed :: proc "contextless" (a: Arg) -> bool {
	return a.type == .Path && !a.given
}

// Whether a tool can work on what comes through a pipe, instead of on files that are named.
reads_input :: proc "contextless" (t: ^Tool) -> bool {
	fed := false
	for a in t.args {
		if t.kind == .Stream && is_fed(a) {
			fed = true
			if a.count == .One || a.count == .Some {
				return false
			}
		}
	}
	return fed
}

// How many arguments there have to be. `told`: only those that a stream tool hears of.
args_least :: proc "contextless" (e: ^Entry, told := false) -> (least: int) {
	for a in e.args {
		least += 1 if (a.count == .One || a.count == .Some) && !(told && is_fed(a)) else 0
	}
	return
}

// -- Reading a line --

Word_Kind :: enum u8 {
	Option,
	Unknown, // looks like an option, but there is none like it
	Value, // of the option before it
	Operand,
}

// Goes through the words behind a name. Start with only `entry` set.
Reader :: struct {
	entry:    ^Entry,
	operands: int, // so far
	pending:  ^Flag, // the next word is its value
	plain:    bool, // no more options
}

// Tells what the next word is, and what it means. An operand too many is a Path, for tools that take any
// number of files.
word_read :: proc "contextless" (r: ^Reader, word: string) -> (kind: Word_Kind, type: Type) {
	if flag := r.pending; flag != nil {
		r.pending = nil
		return .Value, flag.type
	}
	if !r.plain && len(word) > 1 && word[0] == '-' && len(r.entry.flags) > 0 {
		if word == "--" {
			r.plain = true
			return .Option, .Text
		}
		return option_read(r, word), .Text
	}
	arg := arg_at(r.entry, r.operands)
	r.operands += 1
	if arg == nil {
		return .Operand, .Path
	}
	r.plain |= arg.type == .Program
	return .Operand, arg.type
}

@(private)
option_read :: proc "contextless" (r: ^Reader, word: string) -> Word_Kind {
	if word[1] == '-' {
		flag := flag_find(r.entry, word[2:])
		if flag == nil || len(flag.name) == 1 {
			return .Unknown
		}
		r.pending = flag if flag.value != "" else nil
		return .Option
	}
	if is_count(r.entry, word) {
		return .Option
	}
	for i in 1 ..< len(word) {
		flag := flag_find(r.entry, word[i:i + 1])
		if flag == nil {
			return .Unknown
		}
		if flag.value != "" { // the rest is the value, or else the next word
			r.pending = flag if i + 1 == len(word) else nil
			break
		}
	}
	return .Option
}

// Whether it is short for a number behind -n, as -5 is.
is_count :: proc "contextless" (e: ^Entry, word: string) -> bool {
	n := flag_find(e, "n")
	return n != nil && n.value != "" && word[1] >= '0' && word[1] <= '9'
}

// Whether an option has a letter for whoever feeds the tool.
has_feeder :: proc "contextless" (e: ^Entry, word: string) -> bool {
	for i in 1 ..< len(word) {
		flag := flag_find(e, word[i:i + 1])
		if flag == nil || flag.value != "" {
			break
		}
		if flag.feeder {
			return true
		}
	}
	return false
}

// -- Text for people --

// What may follow the name, such as "[-lwc] [path...]". Long options are only mentioned.
usage :: proc "contextless" (e: ^Entry, buffer: []u8) -> string {
	count := 0
	put :: proc "contextless" (buffer: []u8, count: ^int, parts: ..string) {
		for part in parts {
			count^ += copy(buffer[count^:], part)
		}
	}
	letters, words := false, false
	for f in e.flags {
		words |= len(f.name) > 1
		if len(f.name) == 1 && f.value == "" {
			put(buffer, &count, "" if letters else "[-", f.name)
			letters = true
		}
	}
	put(buffer, &count, "] " if letters else "")
	for f in e.flags {
		if len(f.name) == 1 && f.value != "" {
			put(buffer, &count, "[-", f.name, " ", f.value, "] ")
		}
	}
	put(buffer, &count, "[options] " if words else "")
	@(static, rodata) before := [Count]string{.One = "<", .Optional = "[", .Some = "<", .Any = "["}
	@(static, rodata) after := [Count]string{.One = "> ", .Optional = "] ", .Some = "...> ", .Any = "...] "}
	for a in e.args {
		put(buffer, &count, before[a.count], a.name, after[a.count])
	}
	return string(buffer[:max(count - 1, 0)])
}
