#+vet !unused-procedures
/*
The registry of all utilities and apps: what each does, takes and needs. Help, completion, the check of what
was typed and the options of a utility all come from here, so no other list of them exists. Services 22
*/
package registry

import "lib:ipc"
import "lib:strings"

// What a word means.
Type :: enum u8 {
	Text,
	Literal, // the name of the argument itself
	Number,
	Path, // of a file or folder
	Folder,
	Either, // a file, or a folder and all in it, for an app: whoever starts it looks which it is
	Either_New, // the same, or a file that is not there yet
	Output, // a file that a stream utility makes or changes
	Output_Folder, // the same for all in a folder
	Output_Twice, // the same on two connections, for a utility that writes two files there at once. See Word
	Far_Path, // a Path that is given, or a file on another machine, which is only a word. See is_far
	Far_Output, // the same with an Output
	Page, // a Path that is given, or the address of a page, which is only a word. See is_address
	Host,
	Url,
	Utility, // the name of a utility or app
	Program, // a name or a path. All words behind it are for that program
	Near, // a folder from which the one that the utility is `near` is looked for, in place of the current one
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
	given: bool, // to a stream utility: it can read the file or folder itself, instead of being fed what is in it
}

Flag :: struct {
	name:   string, // behind one dash if it is a letter, else behind two, or one
	about:  string,
	value:  string, // the name of what has to follow, if anything
	type:   Type, // of that. A stream utility is given every file that it names
	needed: bool, // the program does nothing without it
	many:   bool, // it can come more than once, and each counts. See option_next
	feeder: bool, // for whoever feeds the utility: it says which files, and not what to do with them
	grants: ipc.Run_Flags, // what it gives to a program that is started
}

Entry :: struct {
	name:  string,
	about: string,
	args:  []Arg,
	flags: []Flag,
	verbs: []Entry, // instead of those two: the first word says which of these the rest is for
	bare:  bool, // it also means something without any of them
	// For one of a utility that is `near` something: it is given that folder to write as well, but never a whole volume
	writes: bool,
	starts: bool, // and it makes the first such thing, so it gets the folder where it begins, whatever is in it
}

// What whoever runs a utility must hold.
Grant :: enum u8 {
	Read,
	Write,
	Net,
	Tcp,
	Audio,
	Telemetry,
	Launch,
	Power,
	Volume,
	Record,
}
Grants :: bit_set[Grant; u16]

@(rodata)
grant_names := [Grant]string {
	.Read      = "files to read",
	.Write     = "files to write",
	.Net       = "the network",
	.Tcp       = "the network, with any kind of connection",
	.Audio     = "sound",
	.Telemetry = "telemetry",
	.Launch    = "starting programs",
	.Power     = "the power switch",
	.Volume    = "the volume of all",
	.Record    = "the right to record",
}

Kind :: enum u8 {
	Builtin, // done by whoever runs the line
	Stream, // a program between two pipes, which is fed the files among its words
	Prompt, // changes the terminal it is typed in, and means nothing anywhere else
}

// Without a window and without questions: the same words give the same result.
Utility :: struct {
	using entry: Entry,
	kind:        Kind,
	grants:      Grants, // for Stream: only if it is given files
	program:     string, // for Stream: the one that it is alone in, or "" if it is in `tools`
	makes:       string, // as for an App: it gets this folder behind the files among its words
	talks:       bool, // it reads whatever comes in front of it, and at a prompt it may ask for the screen and the keys
	wants:       Grants, // for Stream: what it gets if whoever runs it has that, and does without otherwise. Only .Net
	looks:       []string, // for Stream: files and folders at the top of a volume that it is given to read. See LOOKS_MOST
	near:        string, // for Stream: it is given the nearest folder, from the current one up, that has something of this name, to read, or for an Entry that `writes` also to write
	colors:      bool, // for Stream: it may put out colors if utility.screen_size says that there is a screen
}

// Where the launcher lists an app.
Category :: enum u8 {
	System,
	Accessories,
	Media,
	Games,
	Programs, // what is not of the system
}

@(rodata)
category_names := [Category]string {
	.System      = "System",
	.Accessories = "Accessories",
	.Media       = "Media",
	.Games       = "Games",
	.Programs    = "Programs",
}

// A program with a window, for a person.
App :: struct {
	using entry: Entry,
	category:    Category,
	grants:      ipc.Run_Flags, // besides the files among its arguments. .Audio: if whoever starts it has that
	alone:       bool, // it makes sense without arguments
	overlay:     bool, // only the window manager opens it
	direct:      bool, // it needs nothing but a window and its grants, so the launcher starts it itself instead of asking the window manager
	makes:       string, // a folder that it writes to, on the first volume that whoever starts it can write to
	reads:       bool, // it is only given its arguments to read
}

// Gives an app what it opens. A playlist is given as the folder that it is in, behind which comes its name, as the
// files that it names are of no use without that. For the caller of ipc.run_begin.
app_give :: proc "contextless" (f: ^ipc.Files, path: string, folder, reads: bool) -> bool {
	if folder || !is_playlist(path) {
		return ipc.run_give(f, path, folder, reads)
	}
	slash := len(path)
	for slash > 0 && path[slash - 1] != '/' {
		slash -= 1
	}
	return ipc.run_give(f, path[:max(slash - 1, 0)], true, reads) && ipc.run_add(path[slash:])
}

is_playlist :: proc "contextless" (path: string) -> bool {
	return strings.ends_fold(path, ".m3u") || strings.ends_fold(path, ".m3u8")
}

// -- Looking things up --

utility_find :: proc "contextless" (name: string) -> (id: Id, ok: bool) {
	for &t, i in utilities {
		if t.name == name {
			return i, true
		}
	}
	return
}

AWAY :: #config(AWAY, "") // names of apps with commas between them, from meta/build/build.odin: no system has them

// All apps that the system has: start with at := 0.
app_next :: proc "contextless" (at: ^int) -> (app: ^App, ok: bool) {
	for at^ < len(apps) {
		app = &apps[at^]
		at^ += 1
		if !is_away(app.name) {
			return app, true
		}
	}
	return nil, false
}

@(private)
is_away :: proc "contextless" (name: string) -> bool {
	rest := AWAY
	for rest != "" {
		end := 0
		for end < len(rest) && rest[end] != ',' {
			end += 1
		}
		if rest[:end] == name {
			return true
		}
		rest = rest[min(end + 1, len(rest)):]
	}
	return false
}

app_find :: proc "contextless" (name: string) -> ^App {
	at := 0
	for a in app_next(&at) {
		if a.name == name {
			return a
		}
	}
	return nil
}

// A utility or an app, or nil. Only for a utility it says what that needs.
entry_find :: proc "contextless" (name: string) -> (entry: ^Entry, grants: Grants) {
	if id, ok := utility_find(name); ok {
		return &utilities[id], utilities[id].grants
	}
	if app := app_find(name); app != nil {
		entry = app
	}
	return
}

flag_find :: proc "contextless" (e: ^Entry, name: string) -> ^Flag {
	for &f in e.flags {
		if f.name == name {
			return &f
		}
	}
	return nil
}

verb_find :: proc "contextless" (e: ^Entry, name: string) -> ^Entry {
	for &v in e.verbs {
		if v.name == name {
			return &v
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

// The same for a word, with what the word itself decides.
arg_for :: proc "contextless" (e: ^Entry, place: int, word: string) -> (arg: Arg, ok: bool) {
	at := arg_at(e, place)
	if at == nil {
		return
	}
	arg = at^
	#partial switch arg.type {
	case .Far_Path:   arg.type, arg.given = .Text if is_far(word) else .Path, true
	case .Page:       arg.type, arg.given = .Url if is_address(word) else .Path, true
	case .Far_Output: arg.type = .Text if is_far(word) else .Output
	}
	return arg, true
}

// True for "https://host/path" and the like, which no path can be.
is_address :: proc "contextless" (word: string) -> bool {
	return strings.find_fold(word, "://") > 0
}

// Whether it is user@host:path. A path here has its : before any @.
is_far :: proc "contextless" (word: string) -> bool {
	at := false
	for i in 0 ..< len(word) {
		if word[i] == '@' {
			at = true
		} else if word[i] == ':' {
			return at
		}
	}
	return false
}

is_file :: proc "contextless" (type: Type) -> bool {
	return type == .Path || type == .Folder || type == .Either || type == .Either_New || type == .Output || type == .Output_Folder || type == .Output_Twice
}

is_folder :: proc "contextless" (type: Type) -> bool {
	return type == .Folder || type == .Output_Folder || type == .Output_Twice
}

// Whether what stands there is given to be written to.
is_output :: proc "contextless" (type: Type) -> bool {
	return type == .Output || type == .Output_Folder || type == .Output_Twice
}

// Whether a stream utility gets a connection to the file or folder that stands there.
is_given :: proc "contextless" (a: Arg) -> bool {
	return is_output(a.type) || (a.given && is_file(a.type))
}

// Whether a stream utility gets what is in the file that stands there, and does not hear of the word itself.
is_fed :: proc "contextless" (a: Arg) -> bool {
	return a.type == .Path && !a.given
}

// Whether a utility can work on what comes through a pipe, instead of on files that are named.
reads_input :: proc "contextless" (t: ^Utility) -> bool {
	if t.talks {
		return true
	}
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

// How many arguments there have to be. `told`: only those that a stream utility hears of.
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
	Verb,
}

// Goes through the words behind a name. Start with only `entry` set.
Reader :: struct {
	entry:    ^Entry, // from the word on that is a verb, that one
	operands: int, // so far
	pending:  ^Flag, // the next word is its value
	plain:    bool, // no more options
}

// Tells what the next word is, and what it means. An operand too many is a Path, for utilities that take any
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
	if len(r.entry.verbs) > 0 {
		if verb := verb_find(r.entry, word); verb != nil {
			r.entry = verb
			return .Verb, .Text
		}
		return .Unknown, .Text
	}
	arg, ok := arg_for(r.entry, r.operands, word)
	r.operands += 1
	if !ok {
		return .Operand, .Path
	}
	r.plain |= arg.type == .Program
	return .Operand, arg.type
}

@(private)
option_read :: proc "contextless" (r: ^Reader, word: string) -> Word_Kind {
	if name := word[2 if word[1] == '-' else 1:]; word[1] == '-' || (len(name) > 1 && flag_find(r.entry, name) != nil) {
		flag := flag_find(r.entry, name)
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
			if i + 1 < len(word) && is_file(flag.type) { // a path has to be a word of its own to be given
				return .Unknown
			}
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

// Whether an option has a letter for whoever feeds the utility.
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

// What may follow the name, such as "[-lwc] [path...]". Long options are only mentioned, unless they are needed.
usage :: proc "contextless" (e: ^Entry, buffer: []u8) -> string {
	count := 0
	put :: proc "contextless" (buffer: []u8, count: ^int, parts: ..string) {
		for part in parts {
			count^ += copy(buffer[count^:], part)
		}
	}
	letters, words := false, false
	for f in e.flags {
		words |= len(f.name) > 1 && !f.needed
		if len(f.name) == 1 && f.value == "" {
			put(buffer, &count, "" if letters else "[-", f.name)
			letters = true
		}
	}
	put(buffer, &count, "] " if letters else "")
	for f in e.flags {
		if len(f.name) == 1 && f.value != "" && !f.needed {
			put(buffer, &count, "[-", f.name, " ", f.value, "] ")
		}
	}
	put(buffer, &count, "[options] " if words else "")
	for v, i in e.verbs {
		put(buffer, &count, "|" if i > 0 else "[" if e.bare else "", v.name)
	}
	put(buffer, &count, "" if len(e.verbs) == 0 else " ...] " if e.bare else " ... ")
	@(static, rodata) before := [Count]string{.One = "<", .Optional = "[", .Some = "<", .Any = "["}
	@(static, rodata) after := [Count]string{.One = "> ", .Optional = "] ", .Some = "...> ", .Any = "...] "}
	for a in e.args {
		put(buffer, &count, before[a.count], a.name, after[a.count])
	}
	for f in e.flags {
		if f.needed {
			put(buffer, &count, "-" if len(f.name) == 1 else "--", f.name, " ")
			if f.value != "" {
				put(buffer, &count, "<", f.value, "> ")
			}
		}
	}
	return string(buffer[:max(count - 1, 0)])
}
