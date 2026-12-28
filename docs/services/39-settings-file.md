## 39 Settings: `1:/settings.ini` and `userspace/lib/system/settings`

- **39.1 File:** `settings.ini` at the top of the first writable volume, as in section 38. Without it, or without any of its lines, everything is as in the table. A value out of its range counts as missing.

| Section | Key | Values | Without it |
|---|---|---|---|
| `appearance` | `theme` | `dark`, `light`, `contrast` | `dark` |
| | `wallpaper` | A file in `/wallpapers/` of any volume, such as `0:/wallpapers/aurora.png` | That of the system |
| | `font_scale` | `1` to `2`, with up to two decimals | `1` |
| | `bar_position` | `top`, `bottom` | `top` |
| `windows` | `small_float` | `true` or `false`: small apps float (5.18) | `true` |
| `input` | `repeat_delay_ms` | `100` to `2000` | `400` |
| | `repeat_rate_ms` | Between two repeats, `10` to `500` | `33` |
| | `mouse_sensitivity` | Percent, `10` to `500` | `100` |
| `clock` | `city` | A city of `lib:time`, such as `Berlin`: its clock is that of the user, with summer time | None |
| | `utc_offset_min` | Without a city: `-720` to `840` | `0` |
| | `hour_24` | `true`, `false` | `false` |
| | `clock_seconds` | `true` or `false`: also the seconds in the bar | `false` |
| `capture` | `fps` | Pictures a second at most, `1` to `60` | `20` |
| | `max_height` | `120` to `1080` | `1080` |
| | `jpeg_quality` | `20` to `95` | `75` |
| | `replay_seconds` | `5` to `60` | `30` |
| | `pointer` | `true`, `false` | `true` |
| | `gain_db` | Of the sound in the file, `-20` to `20` | `0` |
| | `countdown` | `true` or `false`: three seconds before a recording | `false` |
| `browse` | `bookmarks_bar` | `true` or `false`: the row below the address (65.17) | `true` |
| `guide` | `visible` | `true` or `false`: the raven comes with the desktop (75) | `true` |
| | `tour_done` | `true` or `false`: it does not offer its tour at the start any more | `false` |
| `open` | An ending, such as `txt` | The app that opens such files (23.21), up to 32 of them | The usual one (23.2) |
| `lock` | `passphrase` | Up to 128 characters that a US keyboard has: opens the lock (5.27) | Any key opens it |

- **39.2 One reader:** Only `wm` reads the file, except for `capture`, which only `record` reads (54.7), `browse`, which only that program does, `open`, which whoever opens files does (23.21), and `guide`, which the raven watches (75.4): when it starts, and when a program raises `saves` in its `Window` (`ipc.settings_saved`), at most four times a second. Any program may do that, as it leads to nothing but the same file being read again.
- **39.3 No waiting:** `wm` sends its requests with `fs_begin` and looks at the response when it wakes for it, so a slow disk never stops the desktop.
- **39.4 Programs:** `wm` writes `Preferences` (theme, key repeat, UTC offset, city, 12 or 24 hours) into each `Window` before its first size, and again when they change. `settings.follow` takes them over. Font scale works through the text size that every window is told.
- **39.5 Wallpaper:** `wm` hands the path to `init` (`Backdrop`), which has it drawn as any other (17.4). It takes only paths in `/wallpapers/`.
- **39.6 Time:** The offset is for the eyes only. Files, the network, and all that programs tell each other stay in UTC, and so do names of files with a time in them, what utilities print, and dates inside of a file in `inspect`. Lists show `2026-12-25 14:05` or `2026-12-25 2:05 PM`, titles `Friday, 25 December`. With a `city` the offset follows it: `wm` works out the one of now from the table in `lib:time`, looks again whenever it wakes, and tells the windows when summer time begins or ends. `settings.date_here` gives the date of another time with the offset that the city had then, so a file from July keeps its hour in December. What `calendar` keeps are days and hours as the user sees them, with no offset, so they do not move. *(Trade-off: the table knows 57 cities and only the rules of today; pages in `browse` and the tables of `sheet` use the offset of now for all times.)*
