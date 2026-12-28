## 31 Game Framework: `userspace/lib/ui/game`

- **31.1 Loop:** Thin fixed-timestep wrapper over `lib:ui/app`: `next()` sleeps and pumps audio/events, `tick()` steps simulation at fixed `rate`, and `draw_begin()` returns a software canvas when a redraw is due.
- **31.2 Catch-up cap:** Clock-driven ticks (no drift), capped at 4 catch-up ticks per frame so slow machines slow down cleanly instead of spiraling.
- **31.3 Scaling:** Fixed virtual resolution; integer-scaled square pixels by default, or stretched to a requested `aspect` ratio with letterbox bars. Flushes only dirty rows.
- **31.4 Input snapshotting:** Input is latched per tick; brief presses between ticks are guaranteed visible for at least one tick.
- **31.5 Focus pause:** Pauses simulation and audio when focus leaves the window unless `runs_unseen` is set.
- **31.6 Audio mixing:** Mixes up to 16 concurrent sound effects (volume, pan, pitch; 17th evicts oldest) plus an optional music callback, buffering 100 ms ahead automatically inside `next()`.
- **31.7 Mouse capture:** `mouse_capture(want)` deduplicates state changes so games can simply call it every tick with their desired state; `motion()` returns per-tick deltas (5.15).
- **31.8 Game pads:** `is_down`, `was_pressed`, and `was_released` also take a `game.Pad`, whose buttons go by where they are (`South` is A on one pad and a cross on another), and `stick(.Left)` tells where a stick is, up to a length of 1 and exactly 0 around the middle. The kernel makes all pads look alike (Drivers 7.5), `wm` gives them to the window with the keys, and all pads together are one. *(Trade-off: two people cannot play against each other, and the triggers are only buttons.)*
