## 78 3D Viewer: `userspace/apps/scene`

- **78.1 What it shows:** A model from an `.obj` or `.glb` file, or one of three scenes made in code: a valknut above a rune stone by a fjord, spheres from plastic to metal and smooth to rough, and tori around a cube. Files come from `files`, the terminal (`scene model.obj`), or by dropping them on the window. If one cannot be shown the window says why, and shows the first scene.
- **78.2 Files beside a model:** An OBJ names its materials, and those name pictures. They are only looked for in the folder that came with it, or among what was dropped together, never by an absolute path. A model has at most 24 MiB and each file beside it 12 MiB, so that all of it fits into the 128 MiB of a program.
- **78.3 Keys:** `1` `2` `3` change the scene, `+` and `-` how many tori there are, `m` the light (PBR, Phong, Gouraud, Flat, Normals, Depth), `w` wires, `s` shadows, `c` whether backs are left out, `x` half of the pixels in each direction, `Space` stops all movement, `r` puts the camera back, and `h` hides the numbers. The arrows move the camera ahead, back, and to the sides.
- **78.4 Flying:** While `Shift` or the right mouse button is held, `W` `A` `S` `D` fly ahead, left, back, and right, and `Q` and `E` down and up. *(Trade-off: `w` and `s` have two meanings. A tap toggles wires and shadows, as the first letter of each, and flying needs the other hand.)*
- **78.5 Mouse:** Dragging turns the camera around what it looks at, dragging with the right button moves both, and the wheel goes closer or farther.
- **78.6 When it draws:** At most 60 pictures a second, and none before the window manager has taken the last one, so a window that is minimized or on another workspace costs next to nothing. While all stands still it only draws when something changes. A window of more than 2560 by 1440 pixels gets half of them in each direction.
- **78.7 The numbers** are pictures a second, triangles drawn and given, and the time of each stage (77.5), new twice a second. A small window has only the first.

---
