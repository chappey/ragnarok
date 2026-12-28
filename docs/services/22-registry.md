## 22 Utility & App Registry: `userspace/lib/system/registry`

- **22.1 Separation:** Utilities have no window and emit plain text; apps own a window (Architecture, "Utilities vs. Apps").
- **22.2 Single source of truth:** Each utility or app has one constant `Entry` specifying name, summary, options, arguments, and required capabilities, or, for a utility that does several things, `verbs`: an `Entry` for each first word. Each app has a `Category` for the launcher (`System`, `Accessories`, `Media`, `Games`; `Programs` is for those in `/programs` on other volumes).
- **22.3 Utility kinds:** `Stream` (between two pipes, in `tools` or in the `program` that the entry names), `Builtin` (executed by the terminal/runner), and `Prompt` (interactive terminal state such as `cd`, `help`, `run`, `exit`).
- **22.4 Metadata, not authority:** Required capability flags tell runners what to request; they never bypass Security 3.1 or 3.14.
- **22.5 Option syntax:** Short flags (`-a`, `-abc`, `-fval`, `-f val`, but a path is always a word of its own), long flags (`--flag`), and `--` option terminator. For `head` and `tail`, `-5` is short for `-n 5`. Utilities with zero defined options treat leading `-` arguments as plain text.
- **22.6 Exhaustiveness:** Terminal dispatch maps the utility enum exhaustively so unregistered utilities cannot compile and dead entries are caught at build time.
- **22.7 Plain text output:** Utilities never emit ANSI/color codes; presentation belongs to the terminal window (9.12). The exceptions are a utility with `colors`, and only if `utility.screen_size` finds a screen (22.13), and `grep` and `diff` with `--color=always` (7.12).
- **22.8 Fed vs. given arguments:** Registry marks whether a stream utility's file arguments are fed through stdin (`grep`, `sed`) or granted as confined filesystem connections: `given` ones to read only, and those of the types `Output` and `Output_Folder` to write as well (`Output_Twice` is such a folder on two connections, for two files at once). A path behind an option, such as `-o <file>`, is always granted.
- **22.9 File-or-folder apps:** Apps accepting either (like `play`) get an exact single-file or directory connection depending on what the path resolves to.
- **22.10 Utilities in programs of their own:** What only one utility needs, such as a decoder, stays out of `tools`. Such a utility has a line in `Id`, an entry with `program`, `nil` in `g_runners`, and its folder in `PROGRAMS`. `utility.open` checks its words against the entry and pairs each path with its connection; what it puts out, how it fails, and how it saves a file is the same code as in `tools`.
- **22.11 A folder to write to:** An entry can name one (`makes`), and whoever starts the app then gives it that folder on the first volume it can write to as a whole, as the last one, and makes it if need be. With `reads` the arguments themselves are given only to read.
- **22.12 Utilities that talk:** `talks` marks a utility that reads whatever comes in front of it, and at a prompt may ask for the screen and the keys (`utility.screen_size`, `utility.screen_take`). `makes` names a folder that it gets on the first volume that can be written, made if it is missing, as for apps. An argument of the type `Far_Path` or `Far_Output` is a file that the utility is given, unless it is `user@host:path`, which is only a word. A `Page`, for `browse`, is a file or an address with `://` in it. A `Text` of an app, such as what `read` is to look for, is a word as well.
- **22.13 What a utility looks at:** `looks` names files and folders at the top of a volume that a utility gets only to read, each from the first volume that has it. `wants` is a right that it gets if whoever runs it has that, and otherwise does without. `colors` lets it put out colors (9.16). `near` names something, such as `.git`: whoever starts the utility looks for the nearest folder that has it, from the current one up, but never above what it holds itself, and gives the utility that folder, only to read, with the way down from there to where the user is. An option of the type `Near`, as in `git -C <folder>`, begins elsewhere. *(Trade-off: `.git` at the top of a volume gives the utility all of that volume to read.)*

```
open       :: proc(start: ^ipc.Start) -> (id: Id, verb: string, operands: []Word)
option     :: proc(name: string) -> (value: Word, given: bool)
put        :: proc {put_bytes, put_string}
save_begin :: proc(f: ^ipc.Files, path, name: string)
fail       :: proc(parts: ..string) -> !
finish     :: proc(code: u32 = 0) -> !
```
