## 95 Drums: `userspace/lib/media/drums`

- **95.1 What a beat is:** Four patterns of 8 drums by 16 or 32 steps, four steps to a beat, a chain of up to 16 of them, a level for each drum, and a swing. A step has no hit, a plain one, or a loud one. The drums are those that `lib:media/midi` makes (84.5), and the closed hat ends the open one. One pattern is there from the start.
- **95.2 When a step is:** `step_frame` says it for each step from the start of the chain, in whole frames, and nothing is added up on the way, so no tempo drifts. Swing is the part of two steps that the first one takes: 50 % is even, 66 % close to a triplet, 75 % the most. `run` begins what begins at a frame and says how many frames can go by until the next step, so whoever calls it needs a call that ends there (82.2).
- **95.3 As text:** The sections `[drums]` and `[drums 1]` to `[drums 4]` of a file (38), with a line for each drum such as `bass = X..x..x...x.....`. Nothing in it is trusted.
- **95.4 As a song:** `to_song` makes a song of `lib:media/song` (88) of the chain: each drum is a sound and a track, and each step a row. The swing becomes a delay of whole ticks, of which a row has 6, so it is up to a twelfth of a step off.
- **95.5 Checked:** Whole chains at five tempos and four swings have each step at its frame and none twice, and in the sound each drum begins there.
