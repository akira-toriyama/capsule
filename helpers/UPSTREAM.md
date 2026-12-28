# helpers — upstream tracking

The north star is *push shared responsibilities upstream, don't
re-implement*. These helpers exist only to fill a real gap in
[peekaboo](https://github.com/openclaw/Peekaboo) (the family's adopted
GUI-verification CLI).

## `click.swift` — KEEP: the gap has moved from buttons to delivery

It started as a middle-click, which peekaboo 3.9.4 did not have. peekaboo
4.11.1 has `click --middle` and `drag --button right` (`--help`, 2026-12-28),
so the upstream ask of the first version of this file is answered. What the
gates still take from `click.swift`, and peekaboo's `--help` does not offer:

- **It ends when the window server has taken every event**, and says so with
  its exit status (docs/design.md §A synthetic event needs its sender alive).
- **A drag with corners and a hold**, that prints the time of each phase. The
  films pick their frames by these marks.
- **Its moves show a cursor that a typed key has hidden** (docs/design.md §A typed
  key hides the cursor).
- **It does not depend on the image.** `verify.sh` ships it over the share, so
  a gate sends the same events to an image with peekaboo 3.9.4 and to one with
  4. The flags of peekaboo's `click`, `drag` and `type` changed between the two.

Delete it when peekaboo has the first three.

## `window-place.swift` — KEEP while peekaboo gives up on a loaded host

`peekaboo window set-bounds` does the same on an idle one. 4.11.1 first lists the
running apps, within a limit of its own, and fails when the guest is slow
(docs/design.md §peekaboo).

## `winlist.swift` — DROPPED (obsolete), intentionally not carried

The prior session hand-rolled a `CGWindowListCopyWindowInfo`-by-pid tool
because a window on a second display (x=3376) couldn't be located. That
is **already covered** by peekaboo 4:

```
peekaboo window list --pid <pid> --json
```

returns per-window bounds by raw pid. The prior "couldn't find it" was
almost certainly `--app` name-resolution, not a capability gap.
