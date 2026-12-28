## 34 Minesweeper: `userspace/apps/games/mines`

- **34.1 Levels:** Beginner (9x9, 10 mines), Intermediate (16x16, 40), and Expert (30x16, 99), by `1`–`3` or the buttons at the bottom. `4` asks for columns, rows, and mines, up to 60x40, with nine cells left free at least. `r` or the button at the top begins anew.
- **34.2 First cell:** The mines are laid when the first cell is opened, and never in that cell or around it, so every game begins with an area and not with a guess. Every other choice of cells is as likely (Knuth's Algorithm S, with `lib:math`'s `Random`).
- **34.3 Opening:** A cell that touches no mine opens all around it, by a list with room for the board instead of recursion. Flags are never opened, neither by that nor by a click.
- **34.4 Chord:** On an open number with as many flags around it as it says, opens all its other cells. One wrong flag loses.
- **34.5 Mouse:** Left opens as it goes up, right flags as it goes down. Middle, or left and right together, is a chord.
- **34.6 Keys:** Arrows or `h j k l` move the cursor, `Space` or Enter opens, `f` flags, `c` is a chord, `q` quits. The pointer takes the cursor along, so the keys also act on the cell below it.
- **34.7 End:** Won when all cells without a mine are open; the mines get their flags. After a loss all mines are shown, and wrong flags are crossed out.
- **34.8 Clock:** Runs from the first opened cell to the end, up to 999 seconds. Only then does the program wake once a second; otherwise it sleeps until there is input.
- **34.9 Best times:** Those of the three levels are in `[mines]` of `scores.ini` (35.8), in milliseconds. That file and a window are all that it gets (Security 3.8).
- **34.10 Left out:** Question marks, sound, and boards that can always be solved without a guess.
