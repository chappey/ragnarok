# Writing a Program

Everything needed to write, build, and run a userspace program on Ragnarök. Together with [abi.md](abi.md), this covers the full runtime surface.

## 1 Building and Running

- **1.1 Build:** Put your Odin package in a folder and run `odin run meta -- app <folder>` from the repository root. Output is `build/programs/<folder>.exe`. The first 16 bytes of the folder name are embedded in the PE header for process lists and logs.
- **1.2 Install and run:** Inside Ragnarök, copy the binary into `/programs` (e.g., `mkdir /programs`, `wget http://<host>/hello.exe /programs/hello.exe`) and launch it with `run /programs/hello.exe`. Executables in `/programs` on any volume also appear in the launcher (`Super+R`).
- **1.3 Capabilities:** By default, `run` gives a program only a window and the system font. Pass explicit flags *before* the program path to grant anything else:

| `run` option | Grants | Access via |
|---|---|---|
| `--file <path>`, `--dir <path>` | One file or directory subtree (repeatable; missing paths are still opened so `.Open` reports status; `lib:ui/app` stores up to 9) | `app.g_folders` (in argument order) |
| `--net`, `--audio` | Network service, audio playback stream | `ipc/net.odin`, `ipc/audio.odin` |
| `--tcp` | The same, with connections of any kind as well (Services 4.14) | `ipc/net.odin` |
| `--telemetry` | Kernel telemetry and `wm` frame counters | `ipc.telemetry_map()`, `ipc.desktop_map()` |
| `--launch` | Spawning child programs with a subset of your rights | Section 7.6 |
| `--clipboard` | Reading/writing the clipboard while focused | `ipc/window.odin` |
| `--record` | Giving orders to `record`, as `rec` does (Services 54.8) | `ipc/record.odin` |

- **1.4 Pipe utilities:** Programs without a window can run inside shell pipelines (`cat a.txt | /programs/upper.exe`) using the byte-stream helpers in `ipc/stream.odin`.

## 2 Runtime Rules and Current Limitations

- **2.1 Freestanding Odin:** Import only `base:intrinsics` and `lib:`. There is no `core:`, no heap allocator, and today all procedures are `proc "contextless"` (except `program_main`, which is `proc "c"`).
- **2.2 Stack and memory:**
  - *Stack:* **256 KiB**, all of it committed from the start, with unmapped space below. Only `browse` has more (`stack_of` in `meta/build/build.odin`), as pages can be nested deeply. Buffers of a few KiB are fine as locals; put anything of tens of KiB in a global, a `@(static)` local, or pages.
  - *Pages:* `ipc.memory_new(bytes) -> [^]u8` returns zeroed pages or ends the program, which then says "Not enough memory" when there are no pages and "Too many memory mappings" when there is no mapping left; `ipc.memory_try` returns an error instead, for programs that have something to lose. `ipc.memory_free(at, bytes)` gives them back.
  - *Mappings:* Each live allocation takes one of a task's 128 mappings, so for many small things take one large buffer and hand it out with a `dsa.Arena` (Services 30.4).
  - *Limit:* A program may have an eighth of the machine's memory, but never less than 128 MiB, so four of them at their limit leave half of it on any machine with 1 GiB or more. `browse` may have a quarter, as large sites need it for their scripts (`memory_part` in `init`). `ipc.memory_most()` says how much that is, for programs that share it out. Fixed sizes have to fit into `ipc.MEMORY_LEAST`.
- **2.3 Global initialization:** Globals may only use zero or constant initializers; freestanding builds skip Odin's runtime init, so dynamic global initializers silently stay zero. Mark constant lookup tables `@(rodata)`.
- **2.4 Faults:** Bounds failures, bad pointers, and failed type assertions kill only your task and report failure to whoever launched it. The log of the kernel (`log`, or `boot.log`) says at which address (`RIP`) and up to 16 callers, the nearest first. `crash` shows the same with the names of the procedures (Services 92).
- **2.5 Untrusted input:** Treat all file contents and IPC inputs as hostile. Validate sizes, guard arithmetic against overflow, bound all loops, and surface errors cleanly in the UI instead of crashing.
- **2.6 Formatting and vet:** Use tabs; the build enforces `-strict-style`. Note that `-vet` only checks packages under `kernel/` and `userspace/`, so external app folders are not vet-checked for unused declarations.
- **2.7 Event-driven drawing:** Never spin in a busy loop. Redraw when state or input changes, then sleep in `app.wait()`.
- **2.8 Reuse existing libraries:** Check `lib:math` (Services 29) for math/geometry/PRNG/noise and `lib:dsa` (Services 30) for sorting, `Arena`s and generational `Pool`s before writing your own.

## 3 Minimal Windowed Example

```odin
// Lists a folder. Try: run --dir / /programs/hello.exe
package hello

import "lib:ipc"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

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

*(A real program reads the directory once into its own buffer rather than re-listing it on every redraw.)*

## 4 Window Boilerplate: `lib:ui/app`

```
open       (start, title)                       initializes window; exits if no window was granted
next       () -> (event, key, ok)               pull iterator over pending input; exits on window close
wait       (deadline_us = 0)                    blocks until an event arrives or ipc.now_us() >= deadline_us
begin      (ground = theme.BG) -> bool          starts a frame with cleared cell grid; false if size is not ready
end        ()                                   flushes changed cells/rows to wm
row        (number, ground) -> []font.Cell      row slice of app.g_grid (.rows, .columns); empty if out of range
put        (cells, column, text, color) -> int  writes text, returning ending column (clips at row end)
put_number (cells, column, value, width, color) -> int
cell_at    (event) -> (column, row)             converts mouse pixel coordinates to grid coordinates
Globals:   g_grid, g_target, g_folders, g_folder_count, g_trouble[:g_trouble_count], g_sound, g_sound_peer, g_meanwhile
```

- **4.1 Keys:** `key: keys.Key` is the key that was pressed or repeats, or `0`. Characters of a US keyboard are their ASCII codes, and Enter, Tab, Backspace and Escape too (`\n`, `\t`, `0x08`, `0x1B`, also as `keys.ENTER`, `TAB`, `BACKSPACE`, `ESCAPE`). `UP`, `DOWN`, `LEFT`, `RIGHT`, `HOME`, `END`, `PAGE_UP`, `PAGE_DOWN` and `DELETE` are above `0xFF`, so they are no character and no Control key. Modifiers are bits on top: `case keys.CONTROL | 'd':` (always with the small letter), `keys.ALT | 'b'`. `SHIFT` is only set on the keys that move and `DELETE`, as characters show it already. A `case` matches exactly, so `keys.LEFT` is the arrow without modifiers. `u8(key)` is the character once `key` is known to be in `' ' ..= '~'`. The raw HID usage is in `event.code`. `Super` is reserved for `wm`.
- **4.2 Events:** `event.kind` is `.Key`, `.Button` (`code == 1` is left button, `down`), `.Motion`, `.Wheel` (`y` lines, positive = up), `.Focus`, `.Blur`, `.Paste` (payload in `ipc.clip_pasted()`), `.Drop` (after `ipc.drop_accept(.Reads)`: files in `app.g_dropped[:app.g_dropped_count]`, which `app.dropped_take()` puts in the place of `g_folders` and `app.dropped_forget()` gives back), `.Chosen` (4.6), `.Pad` and `.Stick` (game pads; `lib:ui/game` keeps their state for you), or `.Motion_Relative`. `ipc.clip_copy(bytes)` and `ipc.clip_request()` require `--clipboard`; user-triggered `Super+Shift+V` paste always works. Pictures go by `app.image_begin`, `image_copy`, `image_paste` and `image_close`, with the same right. `.Button` and `.Motion` coordinates are window-relative pixels. Calling `ipc.mouse_capture(true)` requests pointer lock starting after the next key/click in the window, delivering `.Motion_Relative`; `Super` or `ipc.mouse_capture(false)` ends it. During long work, pump `app.next()` periodically so window close remains responsive.
- **4.3 Direct pixel drawing:** Each `font.Cell` holds `character`, `color`, `ground`, and `cursor` (`.Block`, `.Bar`, `.Underline`). For raw pixel rendering, write `0x00RRGGBB` values into `app.g_target.pixels[y * pitch + x]` between `app.begin()` and `ipc.window_show(0, height)` (skipping `app.end()`, and redrawing completely since the cell grid does not track raw pixel dirty state). `lib:draw` and `font.text_put` draw directly onto `app.g_target`.
- **4.4 Text and resizing:** UTF-8, one cell per code point, no terminal escape codes. `put_number` right-aligns a `u64` in `width` cells. Window dimensions can change at any time (roughly a few cells up to ~160x40); check `g_grid.rows`/`columns` after each `begin()`.
- **4.5 Visual conventions:** Pull colors from `lib:ui/theme` when you draw, as the user can change them at any time (`BG`, `SURFACE`, `SELECTED`, `HOVER`, `FG`, `FG_HI`, `MUTED`, `MUTED_HI`, `BORDER`, `ACCENT`, `OK`, `WARN`, `ERR`). Standard app keys follow Helix/Vim (`h j k l`, `g`/`G`, `/`, `q`/Escape), with the bottom row as a `SURFACE` status bar.
- **4.6 Asking for a file:** `app.choose_open(".txt .md")`, with `writes = true` to change it and `many = true` for up to 8, or `app.choose_save("report.txt", ".txt")`. `app.choose_folder()` asks for a folder with all below it, with `writes = true` to change that. Call them when a key or a button says so, within 2 s, or they are refused. They return at once, and a `.Chosen` event follows in any case. There is one wish at a time: until that event they return `false` and change nothing (`app.is_choosing()`), so note what a wish is for only if they return `true`. Whoever takes events without `app.next` asks `app.chosen_counts(event)` about each `.Chosen`. Then `app.chosen_take()` returns the next file as an `app.Folder`, or `ok = false` if the user took none. Its files are opened by the path `""`, and `root` says where it is. What is in a folder has a path from there, such as `"notes/a.txt"`. A program that takes what is dropped calls `app.chosen_drop()` instead, and goes on as with a `.Drop`. To save, `ipc.save_begin(&save, &file.files, "")` writes it whole or not at all; that it is there already the user knows. `ipc.files_leave(&file.files)` gives it back, which matters, as a program gets only 16 at a time. No `--dir` is needed for this (Services 5.30).
- **4.7 Leading out:** `app.address_open("https://...")` asks the user to open that in `browse`, and `app.place_show(&f.files, path)` shows a file or folder below one of `app.g_folders` in `files`; for a file from `chosen_take` it takes that itself, `app.place_show(&file)`. Neither needs a right, both count only within 2 s of a key or a click, and nothing comes back. They return `false` for what is no address, too long, or in none of the folders. Services 5.31, Security 3.35

```odin
case keys.CONTROL | 'o': app.choose_open(".txt .md")
```
```odin
if event.kind == .Chosen {
	if file, ok := app.chosen_take(); ok {
		text_read(&file.files)
		ipc.files_leave(&file.files)
	}
}
```

## 5 Immediate-Mode UI: `lib:ui`

Use the cell grid for text-heavy apps (`terminal`, `edit`). For panels, buttons, lists, and dialogs, use `lib:ui`: draw the whole window each frame; each widget call renders and reports user interaction in one step.

```odin
// Three rows to pick from. Try: run /programs/pick.exe
package pick

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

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
			} else {
				ui.list_key(&g_list, key)
			}
			if event.kind == .Button {
				view_draw() // process click before a second button event overwrites it
			}
		}
		if stale || idle { // wakeup with no input event may signal a window resize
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

- **5.1 Layout:** Start from `g_ui.surface.clip` (`draw.Rect` in pixels) and carve sub-rectangles with `draw.split_top`, `split_bottom`, `split_left`, `split_right`, and `draw.inset`. Size text areas with `ui.columns(c, n)`, `ui.line_height(c)`, and `ui.line_take(c, &area)`. Empty rectangles are safe no-ops.
- **5.2 Widgets:** `panel` and `status_bar` return interior rects; `label` supports `.Left`, `.Center`, `.Right`, and `.Tail` (keeps the end on overflow); `label_next` slices from the left; `number` formats integers; `button` returns `true` on click; `meter` draws a bar; `slider` returns `(value, .None | .Held | .Done)`; `text_input` displays a `ui.Field` driven by `field_key`/`field_text`; to draw in a part only, set `c.surface = draw.clipped(c.surface, r)` and put the old surface back. For modal confirmation, call `dialog_begin(c)` before widgets and `dialog(c, question, about, yes)` after; `dialog` and `dialog_key` return `.Yes`, `.No`, or `.None`.
- **5.3 Lists:** Set `list.count`; for other entries assign a new `ui.List`, so that no click takes one that was not drawn yet. `list.picked` stays clamped in range. `list` handles wheel/click selection and returns `.Picked` or `.Again` (click on already-selected row). Iterate visible rows with `ui.list_row(&rows)`. Set `plain = true` for read-only lists. `list_key` handles `j k g G`, `Ctrl+D`/`Ctrl+U`, arrows, and Page Up/Down (set `letters = false` when typing into a field).
- **5.4 `ui.Phrase`:** 128-byte fixed buffer for building short UI labels (`phrase_add`, `phrase_number`, `phrase_text`).
- **5.5 Redraw efficiency:** `ui.event` returns `false` for pointer motion that crosses no interactive region, keeping idle apps asleep. `app.frame_end` diffs against the previous frame and flushes only changed rows. Set `app.g_meanwhile` to run periodic work (e.g., refilling audio) between heavy frame steps. For custom shapes on `g_ui.surface`, use `lib:draw` (`fill`, `rounded_rect`, `stroke`, `line`, `circle`, `triangle`, `blit`, `stretch`, `sprite`).

## 6 Games: `lib:ui/game`

Real-time apps use `lib:ui/game` instead of `lib:ui/app` (Services 31). A short but complete example follows; `userspace/apps/games/tetris` is the larger one, with sound, pause, and a canvas as large as the window (Services 35).

```odin
// Arrows move it. Try: run /programs/dot.exe
package dot

import "lib:draw"
import "lib:ipc"
import "lib:math"
import "lib:ui/game"
import "lib:ui/theme"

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

- **6.1 Loop structure:** Keep simulation inside `for game.tick()` (fixed timestep) and rendering inside `game.draw_begin()`.
- **6.2 Input:** `is_down`, `was_pressed`, `was_released` take `game.Key`, `game.Button`, or `game.Pad` (written out, as in `game.Pad.South`); `stick(.Left)` is a stick of the game pad; `pointer()` gives canvas pixels; `wheel()` gives scroll lines. Call these inside `tick()`. For mouse-look, call `mouse_capture(true)` and read `motion()`.
- **6.3 Text:** `text_draw(canvas, x, y, size, text, color)` and `text_size(size, text)`.
- **6.4 Pause:** `is_paused()` is `true` as long as the keys are elsewhere, unless `runs_unseen` is set. There are no ticks then, and one picture is drawn as it begins, which can say so.
- **6.5 Audio (`--audio`):** `sound_play(sound, volume, pan, speed, loops)` mixes resampled clips; `music_play` takes a frame-generator procedure (Services 31.6). Both are no-ops without `--audio`.

## 7 Files, Time, Launching, and Telemetry: `lib:ipc`

```
fs_call (&files, op, path = "", name = "") -> Fs_Error    fs_error_text(error) converts to string
fs_read (&files, offset, bytes = 65536) -> (data, error)  reads from open file; empty slice means EOF
fs_load (&files, into) -> (count, error)                  reads entire open file into caller buffer
now_us () -> u64    now_unix () -> i64                    convert with time.date(unix) -> [6]u32
arg_next (&at) -> (arg, ok)                               start with at := 0
font_request (.Sans) -> []u8                              also .Serif, .Mono, .Sans_Bold, .Serif_Bold; nil if missing. Keep it (Services 2.8)
exit (parts..)                                            non-empty parts mark failure and set status message
g_start.code = 1                                          exit code for caller (0 default, 2 on failure)
status_set (parts..)                                      up to 160 bytes of status text for caller
fmt.bprintf (buffer[:], "%s: %i", name, n) -> string      from lib:fmt (%s %i %x %f %v %%; UTF-8 safe truncation)
```

- **7.1 Reading:** `fs_read` may return short chunks; only 0 bytes indicates EOF. Returned slices remain valid until the next `fs_*` call on that channel. Paths are relative to the granted folder (`""` = the folder itself, or the single granted file); `.`, `..`, and redundant slashes are rejected.
- **7.2 Metadata and listing:** `.Open` populates `files.channel` (`size`, `is_directory`, `modified` Unix timestamp or `0`). `.Next` iterates directory entries until `.Not_Found`. `Fs_Error` values: `.None`, `.Not_Found`, `.No_Volume`, `.Broken`, `.Refused`, `.Exists`, `.Not_Empty`, `.Full`, `.Busy`, `.No_Memory`, `.Not_Open`. Limits: `PATH_BYTES_MOST = 1024`, `NAME_BYTES_MOST = 765` (255 units of UTF-16, Services 3.13). Only one file or directory is open per `ipc.Files` connection at a time.
- **7.3 Writing (`files.writable`):** `.Create` -> loop setting `channel.count` and filling `channel.data.bytes` (65536 bytes for all chunks except the last) + `.Write` -> `.Keep` (atomic commit) or `.Forget` (abort). Other ops: `.Remove`, `.Rename` (with `name`), `.Make_Directory`, `.Move` (`ipc.fs_move`, to another path below the same connection). To change a file where it is: `ipc.fs_write_at` and `ipc.fs_truncate`, which are not atomic (Services 3.8). To hear of changes: keep what `ipc.fs_watch` returns, and ask `ipc.fs_changed` after each wake (Services 3.7).
- **7.4 Arguments:** Granted files/folders also appear in `arg_next` in order as canonical `<volume>:/<path>` strings (`1:/notes`). Argument slices stay valid for the life of the process.
- **7.5 `app.Folder`:** Holds `files` (`ipc.Files`: `channel`, `volume: u32`, `writable: bool`) and `root[:root_count]`. Filenames are up to 255 units of UTF-16, at most 765 bytes of UTF-8; lookup is case-insensitive.
- **7.6 Spawning children (`--launch`):** `run_begin(flags)` -> `run_add("edit")` -> `run_give(&folder.files, "sub/a.txt", folder = false)` -> `run_end()` -> `request(.Run) -> Fs_Error`. Pass `run_give` first to execute a binary from a granted volume. Flags can only delegate rights you already hold (plus `.Read_Only` to attenuate). If a child fails later, `app.wait()` wakes and `app.g_trouble[:app.g_trouble_count]` holds its status message (clear `g_trouble_count = 0` once displayed).
- **7.7 Audio (`--audio`):** `app.g_sound` is the shared stream (`nil` if no sound card). Push `[2]i16` 48 kHz stereo frames with `ipc.audio_write(app.g_sound, app.g_sound_peer, frames) -> written`, then `app.wait()` when full. `audio_take_back` drops unconsumed buffered audio; `softer` (up to `1 << 16`) scales stream volume.
- **7.8 Telemetry (`--telemetry`):** `t := ipc.telemetry_map()` (`nil` if not granted); call `telemetry_refresh(t)` before reading (~1 ms round-trip). Exposes `now_us`, `cores: u32`, `tasks: u32`, `cpu` (its name), `idle_us`, `pages_free`, `pages_all` (4 KiB), `threads` (`ipc.Thread_Info`: `name`, `state`, `core: u32`, `ran_us`, `memory` in pages: `own` and at `most`, and `shared` with whoever made it), and `vectors` (`ipc.Vector_Info`: `name`, `count`). Compute CPU load by diffing two snapshots. `d := ipc.desktop_map()` + `ipc.desktop_read(d)` returns a consistent snapshot of `wm` counters (`frames`, `pixels_flushed`, `compose_last_us`, `compose_max_us`, `flush_wait_last_us`, and per-window `width`, `height`, `draws`, `last_us`, `max_us`, `rows_last`; Services 5.14).
