## 30 Shared Userspace Structures: `userspace/lib/dsa`

- **30.1 Scope:** Non-allocating generic structures shared by multiple userspace programs (separate from `kernel/dsa`, Foundations 3/5/8, because userspace and kernel never cross-import).
- **30.2 Sorting:** `sort` is in-place heapsort ($O(N \log N)$ worst case, unstable); `sort_few` is stable insertion sort for small $N$.
- **30.3 Generational `Pool`:** Fixed-capacity `N` slots returning generational `Handle`s; stale handles resolve to `nil`, and live items have stable addresses.
- **30.4 `Arena`:** `arena_push` returns zeroed, aligned bytes from a buffer of the caller's, or `nil` when full; `arena_reserve` skips the zeroing. Everything goes at once with `used = 0`, or back to an earlier point with `arena_temp_begin` / `arena_temp_end`.
- **30.5 Promotion rule:** Keep a data structure local to its program until a second program genuinely needs it.
