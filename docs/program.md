# Writing a program

All it takes to write a program for Ragnarök, on one page. Together with [abi.md](abi.md) it needs no other reading, and nothing in the kernel has to change.

## 1 Building and running

- **1.1** A program is a folder with Odin files of one package. `odin run meta -- app <folder>`, from the top of the repository, makes `build/<name of the folder>.exe`. Its first 16 characters are shown in lists.
- **1.2** In the system: `mkdir /programs`, then `wget http://<host>/hello.exe /programs/hello.exe` and `run /programs/hello.exe`. Programs in `/programs` of any volume are also in the launcher, Super+R.
- **1.3** A program gets a window and the font. It gets more only if whoever starts it says so, before the name:

| Option of `run` | The program gets | Where |
|---|---|---|
| `--file <path>`, `--dir <path>` | That file, or all in that folder. Can be repeated. A path that is not there is given too, and `.Open` says so | `app.g_folders`, in this order |
| `--net`, `--audio` | The network, a stream of sound | `proto/net.odin`, `proto/audio.odin` |
| `--telemetry` | What the kernel counts | `proto.telemetry_map()` |
| `--launch` | It may start programs, and pass on what it has itself | 5.6 |
| `--clipboard` | It can put text on the clipboard and ask for it | `proto/window.odin` |

- **1.4** Without a window, a program can be a part of a line, such as `cat a.txt | /programs/upper.exe`. It reads and writes the streams in `proto/stream.odin`.

## 2 Rules

- **2.1** Import only `base:intrinsics` and `lib:`. There is no `core:`, no heap, no `context` and no `fmt`: every procedure is `proc "contextless"`, except `program_main`.
- **2.2** The stack has 32 KiB. Anything above 4 KiB is a global, a `@(static)` local, or comes from `proto.memory_new(bytes) -> [^]u8`: zeroes, or the end of the program if there is no more. It cannot be given back. A task has at most 128 MiB.
- **2.3** A global begins with zeroes or a constant; other initial values are silently lost. For constant tables use `@(rodata)`.
- **2.4** An index out of range, a bad address or a failed `x.(T)` ends the program, and no other. Whoever started it is told.
- **2.5** All that comes from files or other programs can be wrong. Check a size before using it, add only what cannot overflow, and give each loop an end. Say what is wrong in the window and go on.
- **2.6** The build runs with `-vet -strict-style`: tabs, no unused names, no shadowing that vet dislikes, and no unused procedures.
- **2.7** Never spin. Draw when something has changed, then `app.wait()`.

## 3 A whole program

```odin
// Lists a folder. Try: run --dir / /programs/hello.exe
package hello

import "lib:app"
import "lib:keys"
import "lib:proto"
import "lib:theme"

g_picked: int

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
	app.open(start, "hello")
	for {
		for event, key in app.next() {
			switch key {
			case 'j', keys.DOWN:   g_picked += 1
			case 'k', keys.UP:     g_picked = max(g_picked - 1, 0)
			case 'q', keys.ESCAPE: proto.exit()
			}
			if event.kind == .Button && event.down {
				_, g_picked = app.cell_at(event)
			}
		}
		draw()
		app.wait()
	}
}

draw :: proc "contextless" () {
	if !app.begin() {
		return
	}
	defer app.end()
	if app.g_folder_count == 0 {
		app.put(app.row(0), 0, "Start it with --dir and a folder", theme.WARN)
		return
	}
	folder := &app.g_folders[0]
	error := proto.fs_call(&folder.files, .Open)
	for line := 0; error == .None; line += 1 {
		if error = proto.fs_call(&folder.files, .Next); error != .None {
			break
		}
		c := folder.channel
		cells := app.row(line, theme.SELECTED if line == g_picked else theme.BG)
		app.put(cells, 0, string(c.name[:min(c.name_count, proto.NAME_BYTES_MOST)]), theme.ACCENT if c.is_directory else theme.FG)
		app.put_number(cells, 50, c.size, 10, theme.MUTED_HI)
	}
}
```

(A real one reads the folder once into an array of its own, and not for each picture.)

## 4 The window: `lib:app`

```
open  (start, title)                       first of all; ends the program if it has no window
next  () -> (event, key, ok)               what the user did; ends the program when the window is closed
wait  (deadline_us = 0)                    until something is new, or until that time of proto.now_us()
begin (ground = theme.BG) -> bool          a new picture: an empty grid. False: there is no size yet
end   ()                                   shows what has changed
row   (number, ground) -> []font.Cell      a row of app.g_grid, which has .rows and .columns; {} below the end
put   (cells, column, text, color) -> int  the column behind it, as if the row had no end; what is outside is cut
put_number (cells, column, value, width, color) -> int
cell_at (event) -> (column, row)           where the mouse is; perhaps outside the grid
g_grid, g_target, g_folders, g_folder_count, g_trouble[:g_trouble_count]
```

- **4.1 Keys:** `key: u8` is a character of a US keyboard, or 0, which it also is when a key goes up. Enter is `\n`, Escape `0x1B`, Backspace `0x08`, Tab `\t`, Control-A to Control-Z are 1 to 26. The arrows are Control-P (up, `0x10`), Control-N (down, `0x0E`), Control-B (left, `0x02`) and Control-F (right, `0x06`); Home is `0x01`, End `0x05`, Delete `0x04`, which is also Control-D. Page Up and Down are only in `event.code`, as `0x4B` and `0x4E` (HID usages). `lib:keys` has names for all of these, such as `keys.UP`. Super belongs to the window manager.
- **4.2 Events:** `event.kind` is `.Key`, `.Button` (`code` 1 is left, `down`), `.Motion`, `.Wheel` (`y` lines, up is positive), or `.Paste`, for which `proto.clip_pasted()` has the text. `proto.clip_copy(bytes)` offers text to the clipboard after a key or a click, and `proto.clip_request()` asks for a `.Paste`; both do nothing without `--clipboard`. The user can always paste, by Super+Shift+V. For `.Button` and `.Motion`, `x` and `y` are pixels from the top left of the window; a wheel turns where the mouse was last. While something takes long, call `app.next()` now and then, or the window cannot be closed.
- **4.3 Pixels:** a `font.Cell`, from `lib:font`, has a rune as `character`, `color`, `ground` and `cursor` (`.Block`, `.Bar`, `.Underline`). To draw pictures, use `app.g_target` instead of the grid: `pixels[y * pitch + x]` is `0x00RRGGBB`, with `width` and `height`. `app.begin()` leaves the old pixels there, and `proto.window_show(top, end)` shows the rows of pixels from `top` up to `end`. Draw between `app.begin()` and `proto.window_show(0, height)`, and leave out `app.end()`; draw everything each time, as the grid does not know what it lost. `draw.fill(app.g_target, {x, y, width, height}, color)` from `lib:draw` fills, and `font.text_put(&app.g_grid.renderer, app.g_target, x, y, character, color, ground)` draws one character of `g_grid.width` by `g_grid.height` pixels.
- **4.4 Text** is UTF-8, one cell for each character, and nothing in it is a command. Numbers are `u64`, set to the right in `width`. A part of a row, such as `cells[10:20]`, is a row too. The font has box drawing and block elements, which can leave a seam between cells; a `ground` does not. The user decides how large the window is, from a few cells up to about 160 by 40, and can change that at any time: the next `begin` has the new size.
- **4.5 Looks:** colors come from `lib:theme` only: `BG`, `SURFACE` (bars and panels), `SELECTED` and `HOVER` (grounds), `FG`, `FG_HI`, `MUTED`, `MUTED_HI` (text), `BORDER`, `ACCENT`, `OK`, `WARN`, `ERR`. Keys follow Helix and Vim: `h j k l`, `g` and `G`, `/`, and `q` or Escape to leave. The last row is a status line on `SURFACE`.

## 5 Files, time and other programs: `lib:proto`

```
fs_call (&files, op, path = "", name = "") -> Fs_Error    fs_error_text(error) says it in words
fs_read (&files, offset, bytes = 65536) -> (data, error)  of what is open; empty at the end
now_us () -> u64    now_unix () -> i64    date (unix) -> [6]u32: year, month, day, hour, minute, second
arg_next (&at) -> (arg, ok)                               begin with at := 0
exit (parts..)                                            with parts: it failed, and they say why
status_set (parts..)                                      a word for whoever started it, up to 160 bytes
format_u64 (&buffer, value) -> string                     buffer: [20]u8
```

- **5.1** `fs_read` may give less than was asked for; only nothing at all is the end. The data is valid until the next call. `path` is inside the folder that was given: `""` is the folder itself, `a/b.txt` something in it. `.`, `..`, and a slash too many are refused. A single file is always `""`.
- **5.2** `.Open` a file or folder; then `files.channel` has `size` and `is_directory`. `.Next` gives the entries of an open folder one by one: `name`, `name_count`, `size`, `is_directory`; `.Not_Found` is the end, while from `.Open` it means what it says. Errors are `.None`, `.Not_Found`, `.No_Volume`, `.Broken` (the disk or the volume), `.Refused`, `.Exists`, `.Not_Empty`, `.Full` and `.Busy`. A path has at most `PATH_BYTES_MOST` = 1024 bytes with the root, a name `NAME_BYTES_MOST` = 255. Opening something ends the listing before, so finish that first. Only one thing is open at a time.
- **5.3** To write, where `files.writable`: `.Create`, then for each chunk set `channel.count`, fill `channel.data.bytes` and call `.Write` (all but the last with 65536 bytes), then `.Keep`. Or `.Forget`. Also `.Remove`, `.Rename` with a `name`, `.Make_Directory`.
- **5.4** Files and folders that were given are arguments too, in their place among the others and as a whole path, such as `1:/notes`: the number of the volume, then the way from its top. Of `run`, they come first. An argument stays valid.
- **5.5** An `app.Folder` has `files` (`proto.Files`: `channel`, `volume: u32`, `writable: bool`), and `root: [..]u8` with `root_count: int`, the path on its volume without a slash in front. A name is up to 255 bytes of UTF-8. Volumes find names in any case, and may list them in capitals.
- **5.6** To start a program, given `--launch`: `run_begin({})`, `run_add("edit")`, then for a file `run_give(&folder.files, "sub/a.txt")`, or with `folder = true` for a folder, then `run_end()`, and `request(.Run) -> Fs_Error`. The path is below that `app.Folder`, and `""` is all of it. The flags in `run_begin` are what else you have and pass on, such as `{.Net}`. `run_give` as the first word starts a program from there. `.Refused` means that you may not. If the program fails later, `app.wait()` returns and `app.g_trouble` says why; set `g_trouble_count` to 0 once it is shown. `run_add` and `run_give` are false if the request is too long. A name without a slash is a program of the system, such as `edit` or `imgview`, and gets no more than such a file.
- **5.7** Telemetry: `t := proto.telemetry_map()`, nil if it was not given. `telemetry_refresh(t)` before reading it returns when all of it is new, within a millisecond or so. It has `now_us` (the same clock as `proto.now_us()`), `cores: u32`, `idle_us` (of all cores together), `pages_free` and `pages_all` of 4 KiB, and the arrays `threads` of `proto.Thread_Info` (`name`, `state`, `core: u32`, `ran_us`) and `vectors` of `proto.Vector_Info` (`name`, `count`: interrupts). What has no type here is `u64`. `state` is `.Ready`, `.Running` or `.Waiting`; with `.None` there is no such thread, or not any more. Several can have the same name, and each core has a thread `idle`. `name_text(&entry.name)` is a `proto.Name` as text; an empty one is no entry. Loads are differences between two readings.
