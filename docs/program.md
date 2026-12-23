# Writing a program

All it takes to write a program for Ragnarök, on one page. Together with [abi.md](abi.md) it needs no other reading, and nothing in the kernel has to change.

## 1 Building and running

- **1.1** A program is a folder with Odin files of one package. `odin run meta -- app <folder>`, from the top of the repository, makes `build/<name of the folder>.exe`. Its first 16 characters are shown in lists.
- **1.2** In the system: `mkdir /programs`, then `wget http://<host>/hello.exe /programs/hello.exe` and `run /programs/hello.exe`. Programs in `/programs` of any volume are also in the launcher, Super+R.
- **1.3** A program gets a window and the font. It gets more only if whoever starts it says so, before the name:

| Option of `run` | The program gets | Where |
|---|---|---|
| `--file <path>`, `--dir <path>` | That file, or all in that folder. Can be repeated. A path that is not there is given too, and `.Open` says so. `lib:app` keeps the first nine | `app.g_folders`, in this order |
| `--net`, `--audio` | The network, a stream of sound | `ipc/net.odin`, `ipc/audio.odin` |
| `--telemetry` | What the kernel counts, and the window manager | `ipc.telemetry_map()`, `ipc.desktop_map()` |
| `--launch` | It may start programs, and pass on what it has itself | 7.6 |
| `--clipboard` | It can put text on the clipboard and ask for it | `ipc/window.odin` |

- **1.4** Without a window, a program can be a part of a line, such as `cat a.txt | /programs/upper.exe`. It reads and writes the streams in `ipc/stream.odin`.

## 2 Rules

- **2.1** Import only `base:intrinsics` and `lib:`. There is no `core:`, no heap and no `context`: every procedure is `proc "contextless"`, except `program_main`.
- **2.2** The stack has 32 KiB. Anything above 4 KiB is a global, a `@(static)` local, or comes from `ipc.memory_new(bytes) -> [^]u8`: zeroes, or the end of the program if there is no more. It cannot be given back. A task has at most 128 MiB.
- **2.3** A global begins with zeroes or a constant; other initial values are silently lost. For constant tables use `@(rodata)`.
- **2.4** An index out of range, a bad address or a failed `x.(T)` ends the program, and no other. Whoever started it is told.
- **2.5** All that comes from files or other programs can be wrong. Check a size before using it, add only what cannot overflow, and give each loop an end. Say what is wrong in the window and go on.
- **2.6** Use tabs. The build runs with `-strict-style`, which refuses such things as a semicolon that is not needed. `-vet` looks only at the packages in `kernel/` and `userspace/` of the repository, so nobody tells you of unused names in your own.
- **2.7** Never spin. Draw when something has changed, then `app.wait()`.
- **2.8** Look for a function in `lib:math` first (Services 29): `sin`, `atan2`, `sqrt`, `pow`, `floor`, `lerp`, `length`, boxes that touch, easing, random numbers and most else that a game needs. `lib:dsa` sorts, and has a `Pool` for things that come and go (Services 30).

## 3 A whole program

```odin
// Lists a folder. Try: run --dir / /programs/hello.exe
package hello

import "lib:app"
import "lib:ipc"
import "lib:keys"
import "lib:theme"

g_picked: int

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "hello")
	for {
		for event, key in app.next() {
			switch key {
			case 'j', keys.DOWN:   g_picked += 1
			case 'k', keys.UP:     g_picked = max(g_picked - 1, 0)
			case 'q', keys.ESCAPE: ipc.exit()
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
	error := ipc.fs_call(&folder.files, .Open)
	for line := 0; error == .None; line += 1 {
		if error = ipc.fs_call(&folder.files, .Next); error != .None {
			break
		}
		c := folder.channel
		cells := app.row(line, theme.SELECTED if line == g_picked else theme.BG)
		app.put(cells, 0, string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)]), theme.ACCENT if c.is_directory else theme.FG)
		app.put_number(cells, 50, c.size, 10, theme.MUTED_HI)
	}
}
```

(A real one reads the folder once into an array of its own, and not for each picture.)

## 4 The window: `lib:app`

```
open  (start, title)                       first of all; ends the program if it has no window
next  () -> (event, key, ok)               what the user did; ends the program when the window is closed
wait  (deadline_us = 0)                    until something is new, or until that time of ipc.now_us()
begin (ground = theme.BG) -> bool          a new picture: an empty grid. False: there is no size yet
end   ()                                   shows what has changed
row   (number, ground) -> []font.Cell      a row of app.g_grid, which has .rows and .columns; {} below the end
put   (cells, column, text, color) -> int  the column behind it, as if the row had no end; what is outside is cut
put_number (cells, column, value, width, color) -> int
cell_at (event) -> (column, row)           where the mouse is; perhaps outside the grid
g_grid, g_target, g_folders, g_folder_count, g_trouble[:g_trouble_count], g_sound and g_sound_peer (7.7), g_meanwhile
```

- **4.1 Keys:** `key: u8` is a character of a US keyboard, or 0, which it also is when a key goes up. Enter is `\n`, Escape `0x1B`, Backspace `0x08`, Tab `\t`, Control-A to Control-Z are 1 to 26. The arrows are Control-P (up, `0x10`), Control-N (down, `0x0E`), Control-B (left, `0x02`) and Control-F (right, `0x06`); Home is `0x01`, End `0x05`, Delete `0x04`, which is also Control-D. Page Up and Down are only in `event.code`, as `0x4B` and `0x4E` (HID usages). `lib:keys` has names for all of these, such as `keys.UP`. Super belongs to the window manager.
- **4.2 Events:** `event.kind` is `.Key`, `.Button` (`code` 1 is left, `down`), `.Motion`, `.Wheel` (`y` lines, up is positive), `.Focus` and `.Blur` as the window gets the keys and loses them, or `.Paste`, for which `ipc.clip_pasted()` has the text. `ipc.clip_copy(bytes)` offers text to the clipboard after a key or a click, and `ipc.clip_request()` asks for a `.Paste`; both do nothing without `--clipboard`. The user can always paste, by Super+Shift+V. For `.Button` and `.Motion`, `x` and `y` are pixels from the top left of the window; a wheel turns where the mouse was last. After `ipc.mouse_capture(true)` and the next key or click in the window there is no pointer, and `.Motion_Relative` says in `x` and `y` by how much the mouse moved. Super gives it back to the user, and `ipc.mouse_capture(false)` does so too. While something takes long, call `app.next()` now and then, or the window cannot be closed.
- **4.3 Pixels:** a `font.Cell`, from `lib:font`, has a rune as `character`, `color`, `ground` and `cursor` (`.Block`, `.Bar`, `.Underline`). To draw pictures, use `app.g_target` instead of the grid: `pixels[y * pitch + x]` is `0x00RRGGBB`, with `width` and `height`. `app.begin()` leaves the old pixels there, and `ipc.window_show(top, end)` shows the rows of pixels from `top` up to `end`. Draw between `app.begin()` and `ipc.window_show(0, height)`, and leave out `app.end()`; draw everything each time, as the grid does not know what it lost. `draw.fill(app.g_target, {x, y, width, height}, color)` from `lib:draw` fills, and `font.text_put(&app.g_grid.renderer, app.g_target, x, y, character, color, ground)` draws one character of `g_grid.width` by `g_grid.height` pixels.
- **4.4 Text** is UTF-8, one cell for each character, and nothing in it is a command. Numbers are `u64`, set to the right in `width`. A part of a row, such as `cells[10:20]`, is a row too. The font has box drawing and block elements, which can leave a seam between cells; a `ground` does not. The user decides how large the window is, from a few cells up to about 160 by 40, and can change that at any time: the next `begin` has the new size.
- **4.5 Looks:** colors come from `lib:theme` only: `BG`, `SURFACE` (bars and panels), `SELECTED` and `HOVER` (grounds), `FG`, `FG_HI`, `MUTED`, `MUTED_HI` (text), `BORDER`, `ACCENT`, `OK`, `WARN`, `ERR`. Keys follow Helix and Vim: `h j k l`, `g` and `G`, `/`, and `q` or Escape to leave. The last row is a status line on `SURFACE`.

## 5 Panels, lists and buttons: `lib:ui`

A grid is quick to draw and right for text. For a window made of parts there is `lib:ui`: each picture draws all of them anew, and the call that draws a part also says what the user did with it.

```odin
// Three rows to pick from. Try: run /programs/pick.exe
package pick

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:keys"
import "lib:theme"
import "lib:ui"

@(rodata)
g_names := [3]string{"Urd", "Verdandi", "Skuld"}
g_list := ui.List{count = len(g_names)}
g_chosen := -1
g_ui: ui.Context

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "pick")
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			if key == 'q' || key == keys.ESCAPE {
				ipc.exit()
			} else if key == '\n' {
				g_chosen = g_list.picked
			} else if key != 0 || event.kind == .Key && event.down {
				ui.list_key(&g_list, key, event.code)
			}
			if event.kind == .Button {
				view_draw() // before a second click can replace this one
			}
		}
		if stale || idle { // waking for nothing may mean a new size
			view_draw()
		}
		app.wait()
	}
}

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	defer app.frame_end(&g_ui)
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	status := ui.status_bar(&g_ui, &area)
	if ui.button(&g_ui, draw.split_right(&status, ui.columns(&g_ui, 8)), "Choose") {
		g_chosen = g_list.picked
	}
	ui.label(&g_ui, status, g_names[g_chosen] if g_chosen >= 0 else "Nothing yet", theme.MUTED_HI)
	rows, click := ui.list(&g_ui, ui.panel(&g_ui, area), &g_list)
	if click == .Again {
		g_chosen = g_list.picked
	}
	for row, index in ui.list_row(&rows) {
		ui.label(&g_ui, row, g_names[index])
	}
}
```

- **5.1 Places** are a `draw.Rect` in pixels. Begin with `g_ui.surface.clip` and cut parts off its sides: `draw.split_top`, `split_bottom`, `split_left` and `split_right(&area, pixels)` return the part and leave the rest, and `draw.inset(r, pixels)` is smaller at each side. `ui.columns(c, n)` is the width of `n` characters, `ui.line_height(c)` the height of a row, and `ui.line_take(c, &area)` takes one off the top. Everything is cut to its place, and an empty one is allowed.
- **5.2 Parts:** `panel` and `status_bar` return the area inside. `label` has `.Left`, `.Center`, `.Right` or `.Tail`, which keeps the end of a text that is too long; `label_next` takes its place off the left. `number` is a label too. `button` is true once it was clicked. `meter(c, r, part, whole, color)` is a bar, and `slider(c, r, part, whole)` one that the pointer sets: it returns the value and `.None`, `.Held` or `.Done`. `text_input(c, r, prompt, &field)` shows a `ui.Field`, which `field_key` types into and `field_text` reads. `clip_push` and `clip_pop` go around what must not leave a place. While there is a question to answer, call `dialog_begin(c)` before all other parts and `dialog(c, question, about, yes)` after them; both it and `dialog_key(key)` return `.Yes`, `.No` or `.None`.
- **5.3 Lists:** set `count`; `picked` is always one of the entries, or 0. `list` follows the wheel and the pointer, and returns `.Picked` for a click on another row and `.Again` for one on the row that was picked already. Then draw the rows that `list_row` gives, which are those in sight. `plain = true` is a list to look at only. `list_key` knows `j k g G`, Control-D and Control-U, the arrows and the page keys; with `letters = false` only the last two, for a window where letters are typed.
- **5.4 Text** from pieces is a `ui.Phrase`, 128 bytes: `phrase_add(&p, "a", "b")`, `phrase_number(&p, value, digits)`, `phrase_text(&p)`.
- **5.5** `ui.event` is false for motion that changes nothing, so a program that draws only when it is told to stays idle. `app.frame_end` shows only rows of pixels that are different, so nothing flickers. A picture of a large window takes long: if `app.g_meanwhile` is set, it is called between the steps. For other shapes, `lib:draw` has `fill`, `rounded_rect`, `stroke`, `line`, `circle`, `triangle`, `blit`, `stretch` and `sprite`, to be drawn on `g_ui.surface`.

## 6 Games: `lib:game`

What draws all the time uses `lib:game` instead of `lib:app` (Services 31). `userspace/programs/snake` is a whole one. This moves a dot:

```odin
// Arrows move it. Try: run /programs/dot.exe
package dot

import "lib:draw"
import "lib:game"
import "lib:ipc"
import "lib:math"
import "lib:theme"

g_place := math.Vector2{160, 100}

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	game.open(start, "dot", {width = 320, height = 200, rate = 60})
	for game.next() {
		for game.tick() {
			g_place += {game.axis(.Left, .Right), game.axis(.Up, .Down)}
			if game.was_pressed(.Escape) {
				game.quit()
			}
		}
		if canvas, ok := game.draw_begin(); ok {
			draw.fill(canvas, canvas.clip, theme.BG)
			draw.circle(canvas, {int(g_place.x), int(g_place.y)}, 8, theme.ACCENT)
		}
	}
	ipc.exit()
}
```

- **6.1 The loop** has these three parts in this order. All that changes the game belongs in `tick`, which is always the same span of time, and nothing of it in the drawing.
- **6.2 Input:** `is_down`, `was_pressed` and `was_released` take a `game.Key` or a `game.Button`. `pointer()` is in pixels of the canvas, and `wheel()` in lines. They mean something only inside of `tick`. A game that looks around with the mouse calls `mouse_capture(true)` and reads `motion()`, in steps of the mouse.
- **6.3 Text:** `text_draw(canvas, x, y, size, text, color)`, and `text_size(size, text)` for how much room it takes. Stay with one size.
- **6.4** `is_paused()` is true for one picture while the keys are elsewhere, so that it can say so.
- **6.5 Sound,** given `--audio`: `sound_play(sound, volume, pan, speed, loops)` plays samples of any rate, and `music_play` takes a procedure that makes frames (Services 31.6). Without sound both do nothing.

## 7 Files, time and other programs: `lib:ipc`

```
fs_call (&files, op, path = "", name = "") -> Fs_Error    fs_error_text(error) says it in words
fs_read (&files, offset, bytes = 65536) -> (data, error)  of what is open; empty at the end
fs_load (&files, into) -> (count, error)                  all that is open, as far as it has room
now_us () -> u64    now_unix () -> i64                    lib:time makes a date of it: time.date(unix) -> [6]u32
arg_next (&at) -> (arg, ok)                               begin with at := 0
exit (parts..)                                            with parts: it failed, and they say why
g_start.code = 1                                          a code for whoever started it; 0 without, 2 if it failed without one
status_set (parts..)                                      a word for whoever started it, up to 160 bytes
fmt.bprintf (buffer[:], "%s: %i", name, n) -> string      from lib:fmt. Also %x, %f and %v; cut if there is no room
```

- **7.1** `fs_read` may give less than was asked for; only nothing at all is the end. The data is valid until the next call. `path` is inside the folder that was given: `""` is the folder itself, `a/b.txt` something in it. `.`, `..`, and a slash too many are refused. A single file is always `""`.
- **7.2** `.Open` a file or folder; then `files.channel` has `size`, `is_directory` and `modified` (Unix time, for `time.date`, which gives year, month, day, hour, minute and second; 0: not known). `.Next` gives the entries of an open folder one by one: `name`, `name_count`, `size`, `is_directory`, `modified`; `.Not_Found` is the end, while from `.Open` it means what it says. Errors are `.None`, `.Not_Found`, `.No_Volume`, `.Broken` (the disk or the volume), `.Refused`, `.Exists`, `.Not_Empty`, `.Full` and `.Busy`. A path has at most `PATH_BYTES_MOST` = 1024 bytes with the root, a name `NAME_BYTES_MOST` = 255. Opening something ends the listing before, so finish that first. Only one thing is open at a time.
- **7.3** To write, where `files.writable`: `.Create`, then for each chunk set `channel.count`, fill `channel.data.bytes` and call `.Write` (all but the last with 65536 bytes), then `.Keep`. Or `.Forget`. Also `.Remove`, `.Rename` with a `name`, `.Make_Directory`.
- **7.4** Files and folders that were given are arguments too, in their place among the others and as a whole path, such as `1:/notes`: the number of the volume, then the way from its top. Of `run`, they come first. An argument stays valid.
- **7.5** An `app.Folder` has `files` (`ipc.Files`: `channel`, `volume: u32`, `writable: bool`), and `root: [..]u8` with `root_count: int`, the path on its volume without a slash in front. A name is up to 255 bytes of UTF-8. Volumes find names in any case, and may list them in capitals.
- **7.6** To start a program, given `--launch`: `run_begin({})`, `run_add("edit")`, then for a file `run_give(&folder.files, "sub/a.txt")`, or with `folder = true` for a folder, then `run_end()`, and `request(.Run) -> Fs_Error`. The path is below that `app.Folder`, and `""` is all of it. The flags in `run_begin` are what else you have and pass on, such as `{.Net}`; with `.Read_Only` it cannot change the files. `run_give` as the first word starts a program from there. `.Refused` means that you may not. If the program fails later, `app.wait()` returns, and after the next `app.begin()` or `app.frame_begin()` `app.g_trouble` says why; set `g_trouble_count` to 0 once it is shown. `run_add` and `run_give` are false if the request is too long. A name without a slash is a program of the system, such as `edit` or `imgview`, and gets no more than such a file.
- **7.7** Sound, given `--audio`: `app.g_sound` is a stream, or nil without a card. `ipc.audio_write(app.g_sound, app.g_sound_peer, frames) -> int` adds `ipc.Frame`s, which are `[2]i16`, left and right, at 48 kHz, and returns how many found room; then `app.wait()` until there is more. `audio_take_back` drops what still waits. `softer` in the stream, up to `1 << 16`, makes it quieter.
- **7.8** Telemetry: `t := ipc.telemetry_map()`, nil if it was not given. `telemetry_refresh(t)` before reading it returns when all of it is new, within a millisecond or so. It has `now_us` (the same clock as `ipc.now_us()`), `cores: u32`, `idle_us` (of all cores together), `pages_free` and `pages_all` of 4 KiB, and the arrays `threads` of `ipc.Thread_Info` (`name`, `state`, `core: u32`, `ran_us`) and `vectors` of `ipc.Vector_Info` (`name`, `count`: interrupts). What has no type here is `u64`. `state` is `.Ready`, `.Running` or `.Waiting`; with `.None` there is no such thread, or not any more. Several can have the same name, and each core has a thread `idle`. `name_text(&entry.name)` is a `ipc.Name` as text; an empty one is no entry. Loads are differences between two readings. `d := ipc.desktop_map()` has what the pictures cost, nil without a screen; `ipc.desktop_read(d)` is a copy that is whole, with `frames`, `pixels_flushed`, `compose_last_us`, `compose_max_us`, `flush_wait_last_us` and `windows[:count]`, each with `width`, `height`, `draws`, `last_us`, `max_us` and `rows_last` (Services 5.14).
