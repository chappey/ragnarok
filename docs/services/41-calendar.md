## 41 Calendar: `userspace/apps/calendar`

- **41.1 Window:** The week with its hours, an agenda of what comes, or the month with its weeks from Sunday to Saturday, and the chosen day with its events beside it, or below it in a narrow window. The day is left out if there is no room for it. In large cells the events of a day have their titles, in small ones a dot each, up to three. Words like `#work` in a title are categories, each with a color from its letters.
- **41.2 Keys:** Arrows or `h j k l` move the day, `[` and `]` (or Page Up and Page Down) the month, `{` and `}` the year, `g` and `G` go to the ends of the month, and `t` to today. `m`, `w`, and `a` show the month, the week, and the agenda. `Tab` picks the next event of the day, `n` or Enter adds one, `e` changes the picked one, `d` deletes it after a question, `c` shows one category alone, `q` quits. The wheel goes through the months. The years are 1 to 9999.
- **41.3 File:** `events.txt` in `/calendar/` on the first writable volume, UTF-8 of at most 256 KiB, a line for each event:

```
2026-12-24 14:30 45 Dentist     a time, how many minutes, and the title
2026-12-24 14:30 Dentist        nobody said how long
2026-12-25 Office closed        no time: all day
*-03-14 Birthday of Ann         every year, all day
*-12-31 23:00 60 Fireworks      every year, with a time
2026-01-31/month Rent           every month
2026-01-05/2week/2026-06-30 9:15 15 Call #work   every other week, up to a day
```

- **41.4 Details of a line:** `lib:system/calendar` reads them. The date begins one, and spaces or tabs follow. A first word with digits and a `:` has to be a time, and a number behind that is always the minutes, up to 1440: `14:30 0 7 dwarfs` keeps a title that begins with a number. A line has at most 512 bytes and no control characters. An event is on the day where it begins, even if it goes on past midnight.
- **41.5 Repeats and short months:** `/day`, `/week`, `/month`, or `/year` stand right behind the date, with a number for every so many, and a last day if there is one. Months and years count from the first day. What is on a day that a month does not have, such as the 31st or `*-02-29`, is on its last one, so it is never missing.
- **41.6 Adding:** What is typed is such a line without its date, for the chosen day, with a `*` in front for every year: `14:30 45 Dentist`, `* Birthday of Ann`. `Tab` goes through the repeats. What it will be stands below it, or an error after Enter, and then nothing that was typed is lost. Closing the window saves it like Enter, and the window stays if there is an error. Another day can be clicked meanwhile. Characters that the keyboard does not have can be pasted.
- **41.7 Nothing is lost:** Comments (`#`) and lines that are not understood stay byte for byte, and so do the ends of lines. A new event goes behind the last line, and deleting takes out one line. Before each change the file is read again, so what was written in `edit` meanwhile stays too; it is also read when somebody else has changed it. The bar says which line is not understood.
- **41.8 Saving:** The whole file at once (`Create`, `Write`, `Keep`). A file that is too large or cannot be read is not shown and not written, and one that would become too large stays as it was. There is no limit for the number of events but that of the file.
- **41.9 Time:** Days and times are those of the user's clock: today follows the UTC offset (39.4), and the file has no zone, so events do not move when the offset changes. The program sleeps until there is input or the next midnight.
- **41.10 A certain day:** `calendar 2026-12-24` begins there, which the month below the clock uses. If it is open already, `wm` sends it the event `Day` instead, and that is ignored while something is being typed.
- **41.11 Isolation:** Its one folder and a window (Security 3.8). From a prompt it has no folder, and only shows the days, but `run --dir /calendar 0:/programs/calendar.exe` gives it one.
- **41.12 Left out:** Leaving out one day of a repeated event, events over several days, zones, iCalendar files, and a search (use `grep`).
