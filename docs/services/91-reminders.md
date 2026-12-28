## 91 Reminders and Alarms: `userspace/services/remind`, `userspace/lib/system/alarms`

- **91.1 Purpose:** Events are told and alarms and timers ring whether or not a window is open. `remind` is a program without one: `wm` opens it from the fixed table as soon as the settings are read from a volume, and again at most once a minute if it has ended. If that happens three times in a row, as with too little memory, `wm` leaves it at that until the settings are read again, and tells the user only of the first. A run of an hour begins a new row. The next `wm` takes over the `remind` that runs. Nobody else does it, so nothing is told twice: `calendar` says nothing itself, and a timer is either in the window of `clock` or in the file (44.11).
- **91.2 What it tells:** At its start and at midnight, the first event of the day that is still to come and how many more there are. When an event begins, its title with one chime, which do-not-disturb leaves out. When an alarm or a timer is due, its name and the bells of `clock` for a minute, also with do-not-disturb, as the user has set it for just this. The sound ends with a click on the notice, when the list of notices opens, and with any key at the lock (5.27).
- **91.3 File:** `alarms.ini` on the first writable volume. `clock` writes it, `remind` only reads it, and it can be changed in `edit`:

```
[alarms]
1 = 07:00 weekdays Wake up            or daily, weekend, mon,thu
2 = off 09:15 2026-12-26 Call Ann     once, and turned off

[timers]
1 = runs 1798266600 240 - Tea         ends at this Unix time, of 240 s
2 = rests 60 1500 work2 Pomodoro      paused with 60 s left of 1500, the second part of work
```

- **91.4 Waking:** It sleeps until the next thing is due, but at most a minute, as the clock may be set meanwhile. It watches the folder of the events and the file of the alarms (`fs_watch`), and reads them once they were quiet for 0.2 s. What is due between two looks is told, so a minute that was slept through is not lost; a clock that jumps by more than 5 minutes tells nothing of what is in between. It has some 1.1 MiB of memory of its own, a quarter of it for the text of the events, and half a MiB that it shares.
- **91.5 Another time zone:** Two looks are told apart by UTC, so a user who chooses another city passes nothing of what is in between, and what comes by the new clock is told, also if it was so late before. Where summer time begins in the city of the user, what is in the hour that is left out is due at its end. *(Trade-off: the hour that comes twice in autumn is told twice, as each time it is as late as the alarm says.)*
- **91.6 What `wm` gets:** The page `Agenda`: the days with events of the month that is on show, a bit each, up to five lines of today, and a ring of notices. `wm` tells it the month, the time zone, whether it is quiet, and how often the user has silenced it.
- **91.7 Left out:** Reminders some time before an event, an alarm while the machine is off, and what was due while it was.
