# capsule

![platform](https://img.shields.io/badge/platform-macOS%2026%2B-lightgrey)
![tool](https://img.shields.io/badge/Tart-2.30%2B-blue)
![license](https://img.shields.io/badge/license-MIT-blue)
![status](https://img.shields.io/badge/status-working-brightgreen)

Reproducible, disposable **[Tart](https://tart.run)** macOS VMs for
**headless GUI verification** of the akira-toriyama Swift app family
(wand, sill, prism, facet, …).

Host-machine GUI automation steals focus, moves windows, and switches
Spaces — it disrupts the developer at the keyboard and is
non-deterministic (multi-display coords, toolchain drift, TCC
flakiness, cross-session repo collisions). capsule moves the whole
verify loop into a throwaway VM: **throw a capsule, a clean lab
appears; fold it away, it's gone.** The point is an environment
**Claude Code can drive end-to-end from the terminal, with zero host
disruption.**

## The loop (daily, cheap)

```
tart clone <base> <ephemeral>     # APFS copy-on-write — instant, ~0 disk
tart run  --no-graphics --dir=capsule:~/.tart/capsule-stage/<x>:ro <ephemeral>
  → drive with capsule-ax-dump (AX) + capsule-click (pointer, keys) + screencapture (pixels)
  → screenshot / AX-read the result
tart delete <ephemeral>           # reclaims only the delta
```

The share is one directory — the staged bundle plus its fixture — and
nothing else from the host.

Always `export TART_NO_AUTO_PRUNE=1` around the loop — a bare
`tart clone`/`pull` auto-prunes the OCI cache (100 GB LRU default) and
can silently evict your other VMs.

## Recipe, not image (ship both, recipe is the source of truth)

The **recipe** — `provision/*.sh` + `packer/base.pkr.hcl` — is the
diffable, reviewable, reproducible source. The baked ~30 GB image is a
**disposable local cache** (`tart export` → `.tvm`); it is never
committed and not pushed to a registry by default (`tart push` has no
layer reuse, so every re-bake would re-upload it whole —
[cirruslabs/tart#771](https://github.com/cirruslabs/tart/issues/771)).
This is the family north star applied to VMs: a pushed image is a
*stale brew-snapshot*; the recipe is the *source*.

> Baking never needs GitHub-hosted CI (Apple's Virtualization
> Framework nests **Linux** guests only, so a Tart macOS VM can't run
> on a hosted macOS runner). Bake **locally** on the host Mac — it runs
> inside an isolated VM over SSH and does **not** touch host apps, so
> baking is not host-disruptive. A self-hosted Apple-silicon runner can
> auto-bake later (that's how cirruslabs bakes its own base images).

## Status

✅ **Both commands work end to end (2026-08-03).** The table below lists
the racked profiles.

```
make bake                 # rare:  vanilla -> consented capsule-base-27, zero touches
make verify PROFILE=wand  # daily: host build -> clone -> drive -> assert -> destroy
```

`make verify PROFILE=<x>` builds the app from a detached worktree,
signs it ad-hoc, clones the baked base, launches the bundle from a
read-only share in a `--no-graphics` VM, drives it
(wand: `capsule-click` middle-clicks the tome open), asserts, captures
the pixels, and destroys the clone — no consent prompts, no host
windows, nothing typed by hand.

The guest runs macOS 27. `MACOS=26` picks the macOS 26 guest, for `make verify`
and for every other target:

```
make verify PROFILE=wand MACOS=26
```

The verdict names the macOS version and the image, and so does `guest.txt` in the
artifacts of the run.

A profile builds `origin/main` of its app, fetched at the start of each run.
To verify anything else, leave the profile alone and set a variable:

```sh
CAPSULE_REF=wo/topic CAPSULE_NAME=topic make verify PROFILE=facet  # a branch, pushed or not
CAPSULE_DEPS="sill=$HOME/.tart/capsule-deps/sill" make verify PROFILE=wand  # an unreleased package
CAPSULE_PATCH=/path/to/break.patch make verify PROFILE=perch  # a build that is broken on purpose
```

- `CAPSULE_NAME=topic` names the run `facet-topic`. Its clone, build tree,
  stage and artifacts are its own, so it can go beside another run of `facet`.
  It leaves the last three behind; remove them with
  `rm -rf ~/.tart/capsule-{work,stage}/facet-topic artifacts/facet-topic`.
- The `building` line of a run and its verdict name the ref, the commit, the
  local packages and the patch.
- A patched build that passes its gate exits 0, but its verdict is
  `PATCHED BUILD, not the product: the gate is green`, never `PASS`.
- `origin/<branch>` is fetched, and the run ends with exit 3 when that fails.
  Any other ref, such as `main`, is built as the app's checkout has it.

| profile | gate |
|---|---|
| `wand` | AX labels: the tome panel lists the fixture rows; a row's context menu deletes that row only, and a group or a tome without entries is gone; the child panels that the list and both toolbars open, and `wand tome --open`, list their entries; `shortcut-badge = false` holds in a child panel; a DnD sort moves the row, in a child panel too; `wand tome --open` has no context menu. Films every look of the tome |
| `wand-cast` | the rule that each right-button drag fires, on the window under its start; a shape without a rule fires none; the trail, the badge and the names on the cards are on the screen with the button down and gone after it; the fire burst and the fire decal are drawn at its end and leave. Films the trail, the cards and the fire effects |
| `wand-displays` | a cast on each of two displays, with the second one at the right of the main one, at its left and above it: the overlay is on the display of the stroke, and no pixel changes at the same place on the other |
| `facet` | AX labels: the tree sidebar lists the fixture workspaces |
| `facet-grid` | AX labels: the grid overlay lists the fixture workspaces as `index (label)` cells |
| `facet-rail` | AX labels: the rail strip lists the fixture workspaces as `index (label)` cells |
| `facet-isolate` | log + AX: `view --open grid` / `view --open rail` are refused on an isolate desktop, the tree still renders |
| `facet-degrade` | AX geometry: by-workspace degrade tree, header-drag probe |
| `facet-edit` | AX + keys: the tag editor (`t`) filters, a row right-click ▸ Rename replaces the selected name, Esc closes; a tree header ▸ Rename renames the workspace |
| `facet-shell` | AX geometry + log: the tree takes key; the pets window rides the panel +24 pt and outlives deactivation; a band drag moves a passive panel, a double-click restores `[tree]`, a right-click ▸ Search opens the field; the hover preview and the DnD prediction overlays appear and go; row clicks focus their windows (same app too); a row still takes the hover after the search field closed and after a window was dropped with the pointer over the tree |
| `sill-prism` | AX labels: the gallery shows the fixture theme + WidgetPage chrome; AX geometry: the window is inside the display, and the search field inside the window's content |
| `halo` | AX geometry: the ring hugs Calculator at +48/+48; an atomic-replace save moves it off Calculator, an in-place save brings it back, one reload each |
| `halo-ring` | the ring's own pixels and timing: it follows a drag and hugs after it, the default line and its light, the focus flash (also across a hot reload), the ring going and coming back, effect off with glow, the pets' lap, and the CPU at rest |
| `perch` | the app's own AX reader, a DNC round trip in the log, and the running daemon's hot reload: an atomic-replace save and an in-place save, one reload each |
| `perch-keys` | the screen after each key, and the app that was driven: hint mode narrows its pills, widens them on Backspace and presses the button of a label, with Cmd+Shift it labels again, a miss turns the pills red and ends the mode, Esc cancels; `--grid` narrows its cells too and clicks the button under the one picked; `--search` numbers the buttons that match a query and a digit presses one. No pill is left when a mode ends, and a mode that pressed nothing leaves the screen as it was |
| `glance` | AX labels, the panel's frame, the process: the titled panel shows the fixture rendered as Markdown and the HUD panel shows it as it is, both start at `--at` and are as high as their text; a drag on the title bar moves the panel; the wheel and the End key scroll, and so does Page Up right after the find bar closes; a click on Calculator, Esc, ⌘W, the close button and `--auto-close` each end the process, and `--sticky` outlives the click; Calculator keeps the front |
| `chord` | the daemon's query socket (`verify-tier = "daemon"`) |

A profile's `verify-tier` names the gate class: `ax` (the AX dump
alone), `screenshot` (AX gate plus a bonus pixel artifact), or
`daemon` (no AX surface at all; the app's own control channel gates).
Every `screenshot` profile, which is all of them but `chord`, fails before
it drives anything when the clone lacks the Screen Recording grant. The
grant expires about once a month, and a re-bake renews it. With the grant in
place, a bonus picture that cannot be taken fails nothing.
The gate of `halo-ring`, `perch-keys` and `wand-displays` is pixels, and so is
part of `wand-cast`'s. `halo-ring` samples them many times a second.
`perch-keys` finds the pills in single pictures, and samples them during a miss.
`wand-displays` takes a picture of each display. `wand` and `wand-cast` record
films for a comparison by eye. Only those of the fire effects and of the
overlay's default look are judged ([docs/design.md](docs/design.md) §Films of a
gesture).

**The app inherits the ssh-context Accessibility grant**, even when it
is signed ad-hoc, so there is no per-app TCC bake and no signing
identity. The condition is the launch: the bundle starts as a child of
the SSH session, never via `open`. Both facts and every other measured
one (AX answers ~25 s before the screen composites; the consent alert
covers the row it is trying to toggle) are recorded in
[docs/design.md](docs/design.md) §Verify loop; the gate classes are
measured in §The gate taxonomy, and a fresh clone's login (what it
reopens) and an app's slow first exec in §A fresh clone's login.

## Layout

| path | what |
|---|---|
| `packer/base.pkr.hcl` | recipe that bakes the shared core into an image |
| `provision/` | provision steps (a display of 1024×768 px at 1x, TCC bake-by-consent, a last login that leaves only Finder to reopen) |
| `helpers/click.swift` | a click, a double-click or a drag with any mouse button, a turn of the wheel, a key with or without Command, or a typed word, via CGEvent, waiting until the window server takes each event ([why not peekaboo](helpers/UPSTREAM.md)); `verify.sh` compiles it each run and ships it over the share |
| `helpers/ax-dump.swift` | raw AX-tree walker: every window of an app, panels included, a line per element with its labels and its frame |
| `helpers/window-place.swift` | puts an app's front window at a place and size, through AX; `verify.sh` compiles it each run and ships it over the share |
| `helpers/window-watch.swift` | samples one app's own pixels up to 60 times a second, follows a window and its overlay through a drag, and films a region of the screen around marked moments; the profiles that use it compile it each run |
| `helpers/virtual-display.m` | holds a second display at a chosen place in the guest, since `tart` gives a VM one display; `wand-displays` compiles it each run. Never run it on the host: it rearranges the displays there |
| `helpers/pixels.py` | runs on the host: how much of a rectangle of a picture has a colour, and what differs between two pictures |
| `profiles/` | per-app manifests: what to build, what the guest needs, which driver |
| `drivers/` | per-app drive+assert scripts; each defines `drive()` |
| `fixtures/` | config fixtures for acceptance runs (for glance, the text it gets on stdin) |
| `verify.sh` · `bake.sh` · `Makefile` | the loop + the rare local bake |

## Requirements

Host: `tart` 2.30+ on an Apple-silicon Mac (macOS 15+), `yq` + `jq` (profiles and JSON are
parsed host-side so the guest stays toolchain-free), `swiftc` and `clang` (Xcode or
the Command Line Tools; the helpers that ride the share are compiled each run).
Baking additionally needs `packer`, and `peekaboo` in the version that `bake.sh` pins
(`brew install openclaw/tap/peekaboo`), which it copies into the image. Baking and the profiles with `vnc = true`,
whose keys go over VNC, or `reads-pictures = true`, whose pictures are read on
the host, need `vncdotool` + `pillow` in a venv at
`~/.tart/capsule-venv` (override with `CAPSULE_VNCDO`).
