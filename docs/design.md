# capsule — design & decision record

Durable home for *why* capsule is shaped the way it is, and the live
record of what has actually been measured. The bring-up task
(`projects/t-8ffm`) closed on 2026-08-03 once `make bake` and
`make verify` were both proven from the committed recipe; this file is
the canon from there on. Every claim below was verified against a
primary source (GitHub/cirruslabs docs, Tart CLI `--help`, Apple docs,
or the local machine).

## Goal

An environment **Claude Code can drive end-to-end from the terminal**
to GUI-verify the family's macOS apps, with **zero host disruption** and
**deterministic** results. Host-machine GUI automation aborted a real
session (focus steal, window ops, Space switches) and is non-repeatable
(multi-display coords, toolchain drift, TCC flakiness, cross-session
repo collisions). A fixed, disposable VM removes every one of those
variables.

## The two decisions

### 1. A dedicated repo — YES, `capsule`

*(The argument as it stood on 2026-07-18.)* There were then **three
hand-made** Tart VMs (`facet-test-26`, `sill-focusprobe`,
`facet-test-rec` — identical 4CPU/8GB/50GB/1024×768 shells) built by
hand, three times, with the pattern captured nowhere. The right move is
to encode the *recipe*, not hand-build a fourth. **All three have since
been deleted** — which is the argument's own vindication: the pattern
was the durable thing, the VMs were not. The
per-app needs (patched-dependency build override, unpushed-branch rsync,
per-app fixture, per-app cert, middle-click helper, per-app driver) are
recurring and shared across ≥2 first-users plus the family — clearing
the "redundant across 2+ apps ⇒ shared infra" bar. A Packer recipe's
natural home is a git repo; a scratch dir is neither reviewable nor
reproducible.

**Name:** `capsule`. The *daily* operation is the ephemeral
copy-on-write clone→run→destroy loop; baking is *rare* and
CI-impossible on hosted runners. Name the thing you do every day (throw
a capsule, a lab appears; fold it, gone), not the rare bake. The name
fits the single-word craft-noun register (sill/wand/prism/facet/glyph/
furrow/…). Low-stakes and trivially reversible this early.

### 2. Image vs recipe — a FALSE dichotomy: ship both, recipe is source

The vendor-canonical `cirruslabs/macos-image-templates` pipeline is
exactly "recipe **and** image from one repo": `tart pull vanilla →
packer build (bakes) → tart push (distributes) → tart delete`. The HCL
is the reviewable input; the image is the cached output.

capsule keeps the **recipe in git** and treats the **~30 GB image as a
disposable local cache** (`tart export` → `.tvm`), not a git artifact
and not a default registry push, because:

- `tart push` has **no layer reuse** (`cirruslabs/tart#771`,
  closed-not-planned) → every re-bake re-uploads the whole image.
- Copy-on-write `tart clone` makes local re-clone ~free → the daily loop
  never needs a pulled image.
- GitHub-hosted CI **cannot bake** (below), so an auto-published image
  would just be a stale hand-baked blob.
- The load-bearing per-app inputs **can't be baked** anyway: wand's work
  is 17 **unpushed** commits on `feat/t-k4hf`, built against an
  **unreleased** sill patch (`t-cp90`). Those arrive at run time over a
  read-only virtiofs share.

This is the family north star ("source over a stale brew snapshot")
applied to VM infra: the pushed image is the stale snapshot; the recipe
is the source. `tart export`/`import` (a registry-free `.tvm`) is the
right way to move an image for a single-dev reality — the prior analysis
missed it.

## Verified facts that shaped the design

### CI / baking
- GitHub-**hosted** macOS runners can never run Tart: they are
  themselves Apple-VF VMs, and Apple's Virtualization Framework nests
  **Linux** guests only (M3/M4 + macOS 15+). Confirmed by GitHub's
  larger-runners doc + the Tart FAQ.
- **Self-hosted** Apple-silicon runners (the user's own Mac) or paid
  Cirrus Runners *can* bake — that's how cirruslabs bakes its own base
  images (monthly + per release, `runs-on: [self-hosted, macOS,
  ARM64]`). So auto-rebake is achievable *later*; it is not a reason
  against the repo. → *Corrects the prior "CI can't bake, so repo =
  recipe-not-auto-build", which was overstated.*
- Baking is **local-only, and proven**: `packer` (v1.15.4, re-measured
  2026-08-04) runs `make bake` on the host — ~1 min packer build plus
  the scripted consent, ~4 min end-to-end for macOS 26 (§Bake result,
  §Reproducibility) and ~8 min for macOS 27 (§The consent panes of macOS 27). GitHub-hosted CI still cannot bake — that
  judgment is unchanged; only the "never run / unverified DRAFT"
  status is history.

### TCC grants + signing (the "human-zero" premise)
- A grant matches its client by the client's code-signing requirement
  (**csreq**), which is its **signing identity** (bundle id + team/leaf
  cert). The match has **zero** hardware binding. → *Corrects the prior
  premise that a clone's "new random MAC/UUID" could invalidate grants
  — doubly wrong: `tart clone` **preserves** identity by default
  (randomization is an explicit `tart set --random-mac --random-serial`
  opt-in), AND TCC isn't hardware-keyed.*
- The grant TCC checks belongs to the **responsible process**. For a
  process started as a child of the SSH session, the responsible
  process is `/usr/libexec/sshd-keygen-wrapper`. Such an app is
  covered by the ssh-context grant even when it is signed ad-hoc. The same app
  launched through Launch Services (`open`, ppid 1) gets no grant (§An
  app the loop launches needs no signing identity).
- TCC state is on-disk SQLite (system db `/Library/Application
  Support/com.apple.TCC/TCC.db` for both Accessibility and Screen
  Recording), so it **rides along in a baked disk image** and survives
  clone.
- **Accessibility** bakes cleanly and **forever** — on-disk,
  csreq-keyed, no periodic re-prompt. wand needs only AX (event tap +
  `AXTarget`).
- **Screen Recording is the one fragile leg:** macOS Sequoia 15
  introduced a ~monthly re-confirmation dialog, still present in Tahoe
  26, suppressible only via MDM on a supervised device (unavailable to a
  throwaway VM). → *The prior plan listed "bake AX + Screen Recording"
  as a clean win but missed this. "Human-zero forever" is true for AX,
  false for SR.* Hence **two-tier verify** (default AX-only; screenshot
  is a within-window bonus), and re-bake refreshes the SR grant
  naturally.
- Pre-seeding TCC.db directly is impractical: the system db is
  SIP-protected, cirruslabs base images ship **SIP on**, and Tart can't
  script SIP-off (recovery mode has no SSH — `cirruslabs/tart#1072`).
  MDM/PPPC needs a supervised enrolled device and still can't silently
  allow Screen Recording. → the only viable mechanism is
  **bake-by-in-VM-consent** (pre-authorized).
- **The apps need no signing identity.** No recipe step installs
  one in the image, and every profile builds its app ad-hoc (§An app
  the loop launches needs no signing identity).

### peekaboo (the GUI-verification CLI)
- **The loop takes one thing from peekaboo: the clone's report of its TCC
  grants** (`permissions status --all-sources`). The bake reads the same report,
  and makes its failing AX request with `peekaboo see`. 3.9.4 and 4.11.1 print
  the report alike. Since 2026-12-29 (t-6pq4) the rest is `capsule-click`
  (pointer and keys), `capsule-place` (the frame of a window),
  `capsule-ax-dump` (the AX tree) and `screencapture`, for two reasons:
  - **The image carries peekaboo, and 4 takes other commands than 3.9.4.** It has
    no `image` and no `inspect-ui`, `drag` wants `--from` for `--from-coords`,
    `click` wants `--at` for `--coords`, and `type` has no `--return`. A driver
    that calls them fits one image only. The helpers ride the share.
  - **4.11.1 gives up on a loaded host.** `window set-bounds --app TextEdit`
    ended after 6 s with "Application inventory was unavailable while resolving
    'TextEdit'", in a macOS 27.3 clone at a load average of about 150 on the
    host. In three clones at a load average of 20 to 60 it took 1-7 s and worked.
- `winlist.swift` is **obsolete**: `peekaboo window list --pid <pid> --json`
  reports per-window bounds by pid. Dropped (not carried here).

### dotfiles / tooling
- Do **not** piggyback the verify env on `dotfiles/packages.nix`: it's a
  home-manager module (needs the flake), its CLI wrappers **hardcode**
  `/Volumes/workspace/...` host paths and need mise's go, `glyph` isn't
  in it at all, and it drags host-only tooling (1Password, docker/colima
  = a Linux VM *inside* the macOS VM, `tart` itself). → *Corrects the
  prior "bring packages.nix and furrow/pare/cifail/glyph come wholesale"
  — false for glyph and not VM-portable.* Cherry-pick a small verify
  subset instead.

### Operations
- `tart clone` is APFS copy-on-write (instant, ~0 disk until writes);
  boot-to-SSH ≈ 10 s; `tart delete` reclaims only the delta. The daily
  loop costs seconds.
- Get the working tree in via `tart run --dir=<path>:ro` (virtiofs;
  auto-mounts to `/Volumes/My Shared Files`). **Build on the host**
  (native arm64, signed ad-hoc), share the product read-only — keeps
  the baked image toolchain-free. Don't run write-heavy builds over the
  virtiofs mount.
- **Footgun:** `tart clone`/`pull` auto-prune the OCI cache (100 GB LRU
  default) — a naive clone could silently evict your other VMs,
  including `capsule-base` itself. Always set `TART_NO_AUTO_PRUNE=1` in
  the loop.
- The vanilla tahoe base is ~27 GB (local manifest). `make bake` pulls the
  vanilla image of its guest if it is absent; `tart list` says what is cached.

## Bring-up sequence (risk-gated)

*(The plan as written on 2026-07-18, kept because the sections below
report against it. Every step has since been executed — step 1 by hand
from a vanilla base because the hand-made VMs it names were gone by
then, steps 2 and 3 by `make bake` / `make verify`.)*

The biggest unknown is **not** TCC or the 27 GB pull (both de-risked
above); it is that the **integrated headless chain has never run once**
— can a `--no-graphics` VM render a non-activating NSPanel well enough
for peekaboo to screenshot/AX-read it, honoring a baked AX grant for a
host-built, cert-signed binary, with zero fresh consent?

0. **Done / unconditional:** rescue `helpers/click.swift` (this repo);
   drop `winlist.swift`; open the peekaboo `--middle` issue (async).
1. **The gate (cheapest experiment — an afternoon, no packer/no bake):**
   in an *existing* hand-made VM (`sill-focusprobe` / `facet-test-26`),
   install wand's persistent cert, host-build+sign a tome-enabled
   `Wand.app` (fixture: `fixtures/wand-tome.toml`), grant AX once,
   `tart clone` the consented VM (`TART_NO_AUTO_PRUNE=1`), and in the
   **clone** run fully headless: launch the signed bundle from a
   `--dir:ro` share, `helpers/click` middle-click, `peekaboo see` (AX) +
   `image` (screenshot).
   **PASS** = zero consent prompts in the clone, no `tapCreate failed`,
   the tome panel opens, the AX tree enumerates the rows (screenshot
   non-empty is a bonus). **FAIL** = any re-prompt, tapCreate failure,
   black/empty screenshot (headless WindowServer gap), or `see` not
   enumerating the panel. Do **not** install packer or bake until green.
2. **If green:** turn the manual steps into `packer/base.pkr.hcl` +
   `provision/*.sh`, `brew install packer`, prove `make bake` against
   the cached tahoe base.
3. **Use it:** unblock wand `t-k4hf` (5 items) and sill/prism `t-cp90`.
   Note wand `t-k4hf` is *also* blocked on the unreleased sill `t-cp90`
   patch — capsule solves *verification*, not *shipping*.

## Gate result — PASS (run 2026-08-03, all five criteria)

The hand-made VMs no longer existed, so the base was rebuilt from the
locally cached `ghcr.io/cirruslabs/macos-tahoe-vanilla:latest` (macOS
26.5, SIP on, 1024×768) as `capsule-gate-base`. Every claim below was
executed and observed this run, end-to-end from the terminal, zero host
windows, zero human touches:

1. **Zero consent prompts in the clone** — `peekaboo permissions status`
   reported AX + Screen Recording + Event Synthesizing all Granted at
   first SSH into the headless clone.
2. **No tapCreate failure across the path change** — `Wand.app` was
   granted AX at `~/Wand.app` in the base, then launched in the clone
   from the read-only virtiofs share (`/Volumes/My Shared Files/wandapp/`);
   the event tap still worked. Confirms the csreq grant is
   signature-keyed, not path-keyed.
3. **Tome panel opens headless** — `helpers/click` middle-click at
   (512,384) over SSH opened the 250×121 panel on the `--no-graphics`
   WindowServer (the design's biggest unknown — resolved YES).
4. **AX enumerates the rows** — `peekaboo inspect-ui --app Wand` returned
   10 elements: the panel, the frontmost-app header row, and the fixture
   rows Alpha / Beta / Sort (+ SF-symbol icons a.circle / b.circle).
5. **Bonus: non-empty screenshot** — `peekaboo image --mode screen`
   produced a real 2 MB capture showing the themed panel.

New verified facts (correcting / extending the notes above):

- **Consent bake IS scriptable, human-zero** — `tart run
  --vnc-experimental` + `vncdotool` (pip) drives the in-VM consent UI
  from the terminal with zero host windows: screenshot → click toggle →
  type the `admin` password. `provision/30-tcc-consent.md`'s "not
  scriptable" meant TCC.db seeding; the *click path* automates fine.
- **`sshd-keygen-wrapper` is the master key for ssh-driven tools**: after
  one failed AX attempt over SSH, macOS auto-registers
  `/usr/libexec/sshd-keygen-wrapper` in the Accessibility list — toggle
  it on and *every* binary run over SSH (peekaboo, click) inherits AX.
  For Screen Recording it must be added by hand (+ → ⌘⇧G → type the
  path), and it lands **pre-enabled, no password prompt**.
- **peekaboo `see --app` cannot window-target the tome panel**
  (`layer != 0` — non-activating NSPanels are filtered out of the
  shareable-window pipeline). Use `inspect-ui --app` for the AX tier and
  `image --mode screen` for pixels. The AX-tier default in this repo is
  therefore `inspect-ui`, not `see`. *(Superseded 2026-08-04: the AX tier
  runs on capsule's own `capsule-ax-dump` — see §Adding an app. peekaboo 4
  has neither command.)*
- **Don't invoke `python3`/dev tools inside the vanilla VM** — it pops
  the CLT install dialog (visible in the gate screenshot). Parse JSON on
  the host; keep the guest toolchain-free.
- vncdotool typing is lossy at full speed (`--delay 80`+ needed;
  path autocompletion in Go-to sheets can still mangle input — clear the
  field and retype when it does).

The ephemeral clone was deleted after the run, as designed. Evidence
screenshots live in the session scratchpad only; the durable record is
this section. The hand-made gate base was superseded by `make bake`
(below) and deleted.

## Bake result — `make bake` is zero-touch (2026-08-03)

The gate's manual steps are now the recipe, and one command produces a
consented base: **`make bake`** = packer build (~40 s) →
`provision/30-consent-core.sh` (scripted TCC consent over VNC) →
stopped, reusable `capsule-base`. Since 2026-12-15 a fourth stage,
`provision/40-tidy.sh`, logs in once more so that a clone's login
reopens nothing but Finder (§A fresh clone's login, and an app's first
exec). Verified by cloning the baked image
and observing, in the fresh clone: AX + Screen Recording + Event
Synthesizing all **Granted**, peekaboo 3.9.4 and `capsule-click`
present, and `image --mode screen` capturing successfully — with zero
prompts and zero host windows.

Design decisions this run settled:

- **The guest stays toolchain-free.** peekaboo (whole Cellar dir, so
  `@rpath` dylibs ride along) and the host-compiled helpers are
  shipped in as binaries; `capsule-click` left the image on 2026-12-15
  and rides the share instead, compiled by `verify.sh` each run (§A
  synthetic event needs its sender alive). Apps are built and signed on
  the host and arrive over a read-only share, and JSON is parsed on the
  host.
- **A per-host SSH key** (`~/.tart/capsule-ssh/`, generated on first
  bake, never in git) is seeded by the recipe, so the daily loop and
  the consent script drive VMs without password auth.
- **The bake is base-agnostic**: `macos-tahoe-vanilla` is enough — no
  need for the heavier `-base` variant.

Four failure modes hit and fixed while proving this (all encoded, none
left as tribal knowledge):

1. `scp` does not create destination directories → a `mkdir -p` shell
   provisioner must precede every `file` provisioner.
2. A trailing comment on a Makefile assignment keeps the spaces in the
   value → `tart pull "ghcr.io/…:latest "` fails to parse the name.
3. **`tart set --display` alone does not pin the resolution**:
   display-refit let the guest serve a 1280px-wide framebuffer while
   `tart get` still reported 1024x768, so every click coordinate was
   off. `--no-display-refit` is mandatory, and the script aborts if the
   measured framebuffer is not 1024 px wide.
4. **Fixed sleeps cannot drive the privacy panes.** Rows render seconds
   after the window opens, and the base image restores a Terminal
   window that can sit *on top* of System Settings (the click then
   lands in the shell and the password is typed at the prompt —
   `zsh: command not found: admin`). The script now pixel-probes an
   anchor (pane-white ⇒ Settings frontmost) plus the first row's dark
   icon before clicking, retries 3×, kills the restored Terminal, and
   the recipe disables window restore. Note the toggle itself is
   near-white whether on or off, so it cannot be its own probe —
   readiness must be read from the icon, and success from
   `peekaboo permissions status`, never from the pixels.

### The consent panes of macOS 27 (t-66tn, 2026-12-27)

**The grants of a macOS 27 image are the same two rows of the TCC database as on
macOS 26: `kTCCServiceAccessibility` and `kTCCServiceScreenCapture` for
`/usr/libexec/sshd-keygen-wrapper`. SIP stays on.** The way to the first one is
new. Read in a guest with macOS 27.3 (26C62), baked from
`macos-golden-gate-vanilla:27.3` with tart 2.30.6 on a host with macOS 27.3.1:

- **The Accessibility pane is called "System & App Protection Override".** Its
  list stays empty after a failed AX request, and no picture taken after one
  shows an alert. The "+" opens a menu with "Choose App…" and the clients that
  asked before. For the wrapper, a sheet offers "Choose Apps", which grants single
  apps, and "Override System Protections". The second one opens a list of five
  warnings, each with an OK of its own, and then asks for the password.
- **Wheel events over VNC did not scroll that list.** A drag of its scroller did.
- **The pictures of `tart run --vnc-experimental` are broken.** They show the upper
  half of the screen at twice its size, in wrong colours. The guest's display has
  extended dynamic range (`NSScreen` reports a maximum of 5.0), and the values
  that arrive look like half-precision floats, so the likely cause is a
  framebuffer of 8 bytes a pixel that the VNC server reads as 4.
- **That server can drop a move, or scale it for a display of 1280x720.** A move to
  (406,257) left the pointer at (325,274), and a click there selected Bluetooth in
  the sidebar. It happened in some connections and not in others; after a picture
  from the same server, the next move landed.
- **The password is asked for once in the life of System Settings.** A new process
  asks for it again at the "+" of the Screen Recording pane. The same goes for
  macOS 26.5, where the sheet is 20 pt lower.
- **The guest's own Screen Sharing gives good pictures**, on port 5900 with the
  account of the image. It took no pointer event from `vncdotool`. A connection
  that follows the last one within seconds can end without a picture. In a macOS
  26.5 guest it cost keys that went to tart's server: `admin` reached the password
  sheet with four characters, in two runs of the step.
- **A login can bring back a Finder window on Utilities**, seen once in five images. It
  covered System Settings, and it is white at the same points. Finder comes back
  without the window after `pkill -x Finder`.

So `provision/30-consent-core.sh` sends its clicks and keys to tart's server. It
reads the pictures of a macOS 27 guest from Screen Sharing, and those of a macOS 26
guest from tart's server, where they are good. Before each click it reads in the guest
where the pointer is. The steps of the Accessibility pane are there once for each
macOS (`ask_26`, `ask_27`). A bake of macOS 27 takes 8 to 9 minutes, 40 seconds
of them in packer.

## Verify loop — `make verify` closes the circle (2026-08-03)

`verify.sh` is no longer a skeleton: `make verify PROFILE=wand` builds
wand on the host, clones the baked base, drives the tome panel headless
in the clone, asserts the fixture rows in the AX tree, captures the
pixels, and destroys the clone. Observed end-to-end, repeatedly, on a
base baked the same day by `make bake`.

### Shape

| stage | where | what |
|---|---|---|
| profile | host | `profiles/<x>.toml` = the per-app variable surface (`yq -p toml`) |
| build | host | detached git worktree → ad-hoc-signed `.app` |
| stage | host | `~/.tart/capsule-stage/<x>/` — the only thing the guest sees |
| clone | host | `tart clone` + `--display 1024x768px --no-display-refit` (§The display) |
| lab | guest | assert user activity, wait for the login's reopen pass, refuse a clone that reopened any app but Finder |
| drive | host | `drivers/<x>.sh` defines `drive()`, uses the loop's helpers |
| assert | host | AX tier gates; pixels are a bonus artifact |

The **driver runs on the host** and reaches into the guest through
`vm` / `pb` / `click` / `keys` / `ax_dump` / `snap`, and through the
composed helpers that drivers share: `launch_and_wait`, `summon_until`,
`open_calculator`, `poll`, `ax_wait`, `ax_frame` / `ax_centre`,
`assert_labels`, `snap_bonus`, `film`, `cpu_of`. Each is in `verify.sh` because copies
in the drivers drift apart: until 2026-12-23 wand's and glance's parser of an
AX frame skipped an element left of the screen, and facet's did not. That keeps the guest
toolchain-free (JSON is parsed here) and keeps a driver readable as a
sequence of intentions rather than SSH quoting. A driver does not end the
apps that it started: the loop destroys the clone with them.

**Build in a detached worktree, not in the app's checkout.** The loop
does `git worktree add --detach ~/.tart/capsule-work/<x>` and builds
there, so it can build any ref of the app repo — including an unpushed
branch, since worktrees share the object store — without checking anything
out in the tree a human or another session has open. That was one of the
original reasons for capsule (a parallel session's `main` checkout
silently swapped the binary under a running acceptance test), and it
would have been reintroduced by a `git checkout` in the shared tree.
The cost is that **uncommitted work is not verified** — commit first, or
hand it over as a patch (`CAPSULE_PATCH`).

**A profile builds `origin/main`, and the loop fetches it first.** The
profiles named the local `main` until 2026-12-23. No one keeps that branch up
to date: on that day it was 8 to 31 commits behind in six app repos, and a
gate of glance failed on a commit that `origin/main` had already replaced
(t-z720). A fetch that fails ends the run, because the alternative is a
verdict on a version that nobody asked about.

**The build tree is the loop's own, so each build starts by resetting it.** A
build with a local package rewrites `Package.resolved` in it, and the next
checkout refused to overwrite that file (t-yv9m). The reset also takes back
the patch of a `CAPSULE_PATCH` run. `.build` stays, for incremental builds.

**The build uses the host's selected toolchain, and the run records
it.** Before each build the loop writes the output of `xcode-select -p`,
`swift --version` and `xcrun --show-sdk-version` to
`artifacts/<x>/toolchain.txt`. It does not pin the toolchain. A
`CAPSULE_NO_BUILD=1` run writes no such file, because it does not know
which toolchain built the bundle it reuses.

### Verified this run (each one changed the code)

- **An app started as a child of the SSH session inherits the
  ssh-context AX grant.**
  `capsule-base` carries grants for `sshd-keygen-wrapper` only — nothing
  ever granted `Wand.app` anything in this image — yet the event tap
  installed and the middle-click opened the tome. So the gate's per-app
  grant was not load-bearing, and **no per-app TCC bake is needed**:
  launch the bundle as a direct child of the SSH session. It must *not*
  go through `open`, which re-parents it to launchd and drops that
  responsibility.
- **AX answers ~25 s before the screen composites.** In a fresh clone
  SSH is up at t+10 s with Dock, Finder, menu-bar AX and window lists
  all live — while a capture still returns the 22 KB **boot
  splash**. An idle framebuffer keeps serving it; `caffeinate -u` is
  what moves it (t+19 s → t+25 s in the probe). The loop therefore
  asserts user activity for the whole run, the recipe disables display
  sleep, and `snap` retries until the frame is a composited one
  (~150 KB without wallpaper, ~670 KB with; splash ~22 KB at 1024×768).
  A run that never composites loses a bonus artifact, never a PASS.
- **The VNC framebuffer width is not stable early in boot.** A capture
  taken right after `tart run` reported 1280 px on a VM pinned to
  1024×768, settling seconds later. The consent script *probes until it
  settles* and only aborts if it never does — an abort on the first sample
  turned a boot race into a failed bake.
- **The consent flow's own alert blocks the consent flow.** Registering
  `sshd-keygen-wrapper` raises the "…would like to control this
  computer" alert, and it lands exactly on the row area (x 283–741,
  y 155–333), so the row probe reads alert chrome forever. Its "Open
  System Settings" button dismisses it *and* re-fronts the pane; the
  same point is empty pane when no alert is up, so clicking it
  unconditionally (once the pane is frontmost) is safe.
- **System Settings came back in every clone.** loginwindow's
  persistent-apps pass reopens it at login, so a pkill at run start ran
  too early and killed nothing. The bake tidies the image instead —
  §A fresh clone's login, and an app's first exec.

### An app the loop launches needs no signing identity (2026-12-13)

An app started as a child of the SSH session is covered by the
ssh-context grant even when it is signed ad-hoc, so every profile builds
its app ad-hoc. Measured in fresh clones of one `capsule-base` (guest macOS
26.5), each bundle signed ad-hoc (`Signature=adhoc`, no `Authority`
line):

| app | launch | result |
|---|---|---|
| wand | SSH child | PASS: `/tmp/wand.log` says `event-tap: installed` and `tome-tap: installed`; the tome opened |
| chord | SSH child | PASS: `query --status` says `ax_granted: true` and `input_monitoring_granted: true` |
| wand, the same bundle in the same clone | `open -n`, ppid 1 | `AX: not yet trusted`, then `tapCreate failed` for both taps |
| all ten profiles, one sequential run | SSH child | PASS for each; `verify.sh` printed `signed: ad-hoc` for every staged bundle |

The third row shows that an app launched through Launch Services is not
covered by the ssh-context grant. The base image holds no grant for the app
itself.

The reasoning behind the persistent certs never applied to an app the
loop launches. Until 2026-12-13 every profile but sill-prism ran the
app's `setup-signing-cert.sh` and signed with the app's persistent
self-signed cert, on the reasoning that TCC keys the grant to the
signing identity and an ad-hoc re-sign would drop it. That reasoning
concerns an app that is its own responsible process, such as one
started through Launch Services. Until 2026-12-13 this file also stated
that a fresh `swift build` inside the VM loses the AX grant
(`event-tap: tapCreate failed`); that statement did not say how the
binary was launched.

Profiles have no `signing` key, so a run calls no
`setup-signing-cert.sh`. Each build line forces an ad-hoc signature,
most with `CODESIGN_ID=-`. The builds of glance and sill-prism run
`codesign --sign -` themselves. No key from the host's login keychain
signs the app.

### `patched-deps` — proven, and it must point at a capsule-owned clone

Exercised against wand with sill overridden, three legs (2026-08-03):
the run passes and `.build/workspace-state.json` reports sill
`state=edited` at the given path; breaking that tree fails the build
with errors naming *that* path (so the override is genuinely what
compiles); and a profile that declares no override clears the edit.

That last leg was a bug this test found: **SwiftPM's `edit` state is
sticky**. It lives in the build worktree, so once a profile had
overridden a dependency, every later run kept using the local copy —
the loop would have gone on verifying something no profile declared.
The loop now clears every edited dependency before applying the
profile's list.

**Point `patched-deps`, or `CAPSULE_DEPS` for one run, at a clone capsule
owns, not at the app repo's live checkout.** The obvious
`sill=/Volumes/workspace/.../sill` was tried and rejected: that tree belonged to another session, sitting on a
probe branch at v6 with a dirty `Package.swift`, while wand pins v5 —
i.e. it reintroduces exactly the cross-session coupling capsule exists
to remove, and makes the build depend on someone's uncommitted state.
Clone the ref you want into `~/.tart/capsule-deps/<name>` (detached at
a commit) and point there; a `~` in the path is expanded.

### Reproducibility — the recipe was re-run from scratch (2026-08-03)

The central claim of this repo ("recipe is the source, the image is a
disposable cache") had never been exercised: every green run so far had
used the *first* baked image, and `packer build -force` — the path that
destroys the image it is replacing — had never run against an existing
image of the same name. Both were closed in one pass:

    tart clone capsule-base capsule-base-prev    # CoW fallback, ~0 disk
    make bake                                    # EXIT=0, packer 46 s
    make verify PROFILE=wand                     # EXIT=0

In that run `-force` replaced `capsule-base` cleanly,
`provision/30-consent-core.sh` granted Accessibility + Screen Recording
unattended over VNC, and the fresh clone of the *rebuilt* base passed the
whole wand loop — tome panel open, AX listing Alpha / Beta / Sort, a 1.2 MB
composited screenshot. So a lost image now costs ~4 minutes, not a
re-derivation.

With tart 2.42.0, `-force` replaces nothing: the tart plugin of packer (1.21.0)
has no use for the flag, and `tart clone` refuses a name that is taken. So
`bake.sh` deletes the image of that name before packer starts (capsule#77), and a
clone made beforehand is the only fallback.

Two method notes worth keeping:

- **A VM directory's `birthtime` does NOT survive as evidence of a
  re-bake.** `~/.tart/vms/capsule-base` still reports
  `birth=2026-08-03T11:04:46+0900` *after* a full `packer build -force`
  replaced it. Any "this image predates commit X" inference built on
  `stat -f %SB` is invalid; read the recipe's effect in the guest
  instead.
- This run also demonstrated the cross-session isolation capsule exists
  for, unplanned: the wand checkout was sitting on a `doc-consistency`
  branch belonging to another session, and the loop still built and
  verified `main` (bebd902) from its own detached worktree.

### Distribution — the `.tvm` round trip works, grants included (2026-08-03)

`make export` → `tart import` → `make verify` against the *imported*
image, measured the same day:

| step | result |
|---|---|
| `make export` | `capsule-base.tvm`, **20,182,250,094 B** (~18.8 GiB), ~29 s |
| `tart import` | ~13 s |
| `verify` on the import | **PASS** — Accessibility / Screen Recording / Event Synthesizing all Granted in the fresh clone, tome panel open, AX rows asserted |

So the baked TCC state rides inside the `.tvm` and survives the round
trip — the registry-free path is a real distribution mechanism, not a
theoretical fallback. It is also ~7 GB smaller than the 27 GB the OCI
base occupies. `make import` overwrites `$(IMAGE)`; import under another
name (`tart import x.tvm <other>`) when you want to keep the current one.

### Bootstrapping a machine that has no base image (2026-08-04)

Two routes, and the canonical one is the recipe, not a parked blob:

- **`make bake` is the canonical bootstrap** — self-contained and
  human-zero end-to-end (§Bake result): packer builds headless, the
  consent script drives the in-VM TCC UI over VNC, zero host windows,
  zero prompts. A Claude session completes it alone. Prerequisites the
  scripts themselves point to when missing: `packer` (brew, exempt from
  the source-over-brew rule), vncdotool in `~/.tart/capsule-venv`, and
  the one-time pull of the vanilla image (~27 GB for macOS 26, ~33 GB
  for 27); after the pull the bake is ~4 min for 26 and ~8 min for 27. There is deliberately NO standing shared `.tvm` drop
  — since the bake is human-zero, a parked 19 GiB file is just a stale
  snapshot waiting to diverge from the recipe (§Image vs recipe).
- **`.tvm` import is the fast path when a peer Mac already has the
  image** — `make export` → move `capsule-base.tvm` (~18.8 GiB; AirDrop
  / external disk / LAN scp, whatever is at hand) → `make import`.
  **The `.tvm` alone is not enough**: the image's `authorized_keys`
  holds only the pubkey of the machine that baked it
  (`packer/base.pkr.hcl:98`), and `verify.sh` authenticates with the
  local `~/.tart/capsule-ssh/id_ed25519` — so the baker's
  `~/.tart/capsule-ssh/` must travel WITH the `.tvm`, or every SSH
  stage dies against an image that does not trust this host. (Read
  from the recipe; the 2026-08-03 round trip above was same-machine
  and never exercised the cross-machine key mismatch.)

`verify.sh` fails fast with both routes spelled out when the base
image is absent — the old message said only "run 'make bake' first"
and t-cc79 mis-read the Makefile's "one-time TCC consent" note as an
interactive step, so the guard now names the doc section instead of
re-abbreviating it.

## Adding an app — the three-file contract (proven with facet, 2026-08-04)

An app joins the rack with exactly three files; nothing in `verify.sh`,
the recipe, or the Makefile changes. facet was the second app through
(`make verify PROFILE=facet`, t-3jxz), which turned the "3 files per
app" claim from design into measurement.

| file | role | copy from wand, then change |
|---|---|---|
| `profiles/<app>.toml` | the per-app variable surface | `worktree`/`branch` → the app repo + `origin/main`; `app` → its bundle name; `build` → its package script, forced to sign ad-hoc (§An app the loop launches needs no signing identity); `fixture-dest` → the config path the app reads; `launch-env` → its debug env var; `launch-stdin` → for an app that shows its input (glance), the guest file it gets on stdin; `vnc` → `true` for a driver that types with `press` |
| `drivers/<app>-<x>.sh` | `drive()` = `launch_and_wait` (with the app's ready log line), poke, `ax_wait` + `assert_labels`, `snap_bonus` | the poke (wand: middle-click; facet: `summon_until`, a client-mode `view --open tree` invocation of the same binary) and the AX assert (the fixture's labels); everything else is the shared helpers, never a per-driver copy. Flags for the app follow the ready line in `launch_and_wait` |
| `fixtures/<app>-<x>.toml` | a COMPLETE app config making the GUI deterministic | declare named, unmistakable content (facet: two labeled workspaces) so the assert proves *this* config rendered, not any default |

What generalized without change: the detached-worktree host build, the
`:ro` share, launch-as-SSH-child
(the AX grant applied to facet exactly as it did to wand — second data
point for "no per-app TCC bake"), the fixture install, and the
artifact/verdict plumbing.

What did NOT generalize — found by this run, fixed in capsule:

- **peekaboo's `inspect-ui` did not see SwiftUI content.** On 2026-08-04
  facet's SwiftUI tree surfaced as ONE opaque childless "system dialog"
  element while the panel was visibly rendering both fixture workspaces. A raw
  `AXUIElementCopyAttributeValue` walk saw the full hierarchy:
  `AXGroup/AXHostingView → AXScrollArea → AXOpaqueProviderGroup/
  AXOpaqueProviderList → AXHeading desc="WORKSPACE · ALPHA"`. So the AX tier
  runs on capsule's own walker, `helpers/ax-dump.swift` → `capsule-ax-dump`,
  baked into the image. (Setting `AXEnhancedUserInterface` on the app was tried
  first and rejected with AXError −25208 — not a viable workaround.)
  *(It no longer reproduces: with facet e1c9ed8 in a macOS 27.3 guest, 3.9.4's
  `inspect-ui` and 4.11.1's `see --tree --no-screenshot` both list the two
  workspace headings, 2026-12-29. What changed is not known. The walker stays:
  with wand's tome open, 4.11.1's tree of wand has 2 elements and none of the
  rows, in macOS 27.3 and 26.5, where `capsule-ax-dump` lists 40; and it prints
  no frames, which the drivers aim by.)*
- **An app whose GUI is custom-drawn has no AX tier at all.** facet
  `main`'s AppKit tree is a single `draw()`-everything NSView: zero
  row elements under ANY walker. The profile therefore pins
  `feat/swiftui-tree-render-swap` (PR #448) — the SwiftUI render swap
  is precisely what makes the tree machine-readable, and it is the
  surface t-eedb needs verified anyway. Rule of thumb for the family:
  **SwiftUI (or real AppKit controls) = AX-verifiable; custom-drawn =
  screenshot-only.** *(Refined 2026-08-04 by the chord/halo/perch
  batch — see §The gate taxonomy below: custom-drawn apps with a real
  NSWindow still get an AX gate via GEOMETRY, and headless apps gate
  on their own control channel.)*
- **Two-mode binaries need no extra plumbing.** facet's tree is
  summoned by running the same shared bundle again in client mode
  (`facet view --open tree` posts over the DNC and exits); the DNC delivery
  works fine between two SSH-spawned processes in the same user
  session. The client exits 0 whether or not a server heard it, so the
  driver's proof is always the AX assert, never the summon.

### The gate taxonomy — proven across six profiles (2026-08-04)

chord / halo / perch went through in one day (t-vvq2), each in three
files with zero harness changes — the contract held for its 4th, 5th
and 6th app. What the batch generalized is the ANSWER to "what gates
when there is nothing to read":

| app shape | gate | proven by |
|---|---|---|
| SwiftUI / AppKit controls | AX labels via `capsule-ax-dump` | wand, facet, prism |
| custom-drawn, real NSWindow | AX **geometry**: the overlay window's frame math | halo (hug = target +48/+48, glowPad constant) |
| pixels out, AX reader in | run the app's OWN reader as the gate | perch (`ax --dump` enumerates the frontmost app) |
| fully headless daemon | the app's own control channel + log | chord (query socket: ax_granted, binding counts) |
| light and motion on an overlay | the overlay's pixels and frames, sampled in the guest by `capsule-watch` | halo-ring (§Pixels and motion as a gate) |

Facts the batch measured, each a first data point:

- **`capsule-ax-dump` lists borderless floating overlay windows.**
  halo's `.borderless` + `level=.floating` NSWindow — the exact class
  peekaboo's `see` filters out (`layer != 0`) — shows up with an
  accurate frame in the raw AX walk. Geometry asserts are therefore
  available to every overlay app.
- **The wrapper responsibility covers Input Monitoring too.** chord's
  status reply came back `input_monitoring_granted: true` unasked —
  `sshd-keygen-wrapper` carries `kTCCServiceListenEvent` along with
  Accessibility and Screen Recording. The vkey/HID class of feature
  is verifiable without any new bake step.
- **Config-proof by flipping the live file beats config-proof by
  reading it back.** Three variants, all text-only: halo re-reads on
  a 0.4 s mtime poll (sed the exclude list → overlay drops; since
  halo#95 a FileWatch hot-reload, and the driver saves both ways); perch's
  `ax --dump` loads config per invocation (sed the roles → count
  drops to zero), which a fresh process would show even with no
  reload, so since perch#211 the driver also asks the RUNNING daemon
  (`overlay --activate` finds nothing, then labels again) after a save
  each way; chord's daemon answers counts over the socket while
  `config --show` names the bindings. A driver that only greps the
  fixture it just installed proves the INSTALL, not the app.
- **Calculator is the standard frontmost/hug target**: fixed-size,
  dialog-free, zero grants, on every macOS. `open -a` re-parenting is
  fine for the TARGET (it holds no grants) — only the app under test
  must stay an SSH child.
- **Third-party AX titles are not a contract.** Calculator's SwiftUI
  buttons expose NO title through perch's label extraction (25
  Buttons, all `<no title>`). When the assert reads someone else's
  app, gate on structure (roles, counts, bundle id), never on their
  label text.

Facts the facet grid / rail / isolate batch measured (2026-09-05,
`facet-grid` / `facet-rail` / `facet-isolate`, each PASS in a fresh
clone against facet `main` 4880c12):

- **One server, three views, three profiles.** The same
  `fixtures/facet-tree.toml` serves the tree, grid and rail gates; only
  the client-mode summon (`view --open grid` / `view --open rail`) and the label
  shape differ. The grid and rail name cells `index (label)`
  (`"1 (Alpha)"`) where the tree writes `WORKSPACE · ALPHA` headings,
  and the grid's cells sit under an `AXOpaqueProviderGrid` container —
  so a driver can tell WHICH view answered without reading window
  titles.
- **The rail's wrap ghost is real in AX.** With an even workspace count
  and every cell shown, the far-left cell is drawn again at the far
  right (RailMath "both-ends peek symmetry"), so the two-workspace
  fixture lists `"2 (Beta)"` twice. Rail asserts gate on presence,
  never on count.
- **A refusal is a log fact, not an exit code.** `facet view --open grid`
  on an isolate desktop exits 0 (client mode only posts it) and the
  server logs `error: grid view is not available on an isolate
  desktop (tree only)`; the tree keeps rendering the synthesized
  section as `MATCHED · <label>`. `facet-isolate` gates on the two log
  lines plus the absence of any `index (label)` cell afterwards.
- **A full-screen near-black overlay is a small capture**: 29 KB for the
  grid and the rail at 1024x768 px, and 84-85 KB at 2x. The boot splash is
  22 KB at 1024x768 px. Twice the floor of `snap` was above the overlay, first
  at 100 KB and then, once the display was pinned to 1x, at 50 KB. Each time
  the real frame was reported as an uncomposited splash after 12 tries. The
  floor is 25 KB (2026-12-23). An overlay smaller than that costs those tries
  and a wrong line in the log, never a verdict.

### Keys into an app that takes key (facet-edit, 2026-12-15)

The first profile that types into a key-taking window (facet's tag and
section editors) measured two things the AX-only profiles never hit:

- **A capture raises a focus-taking alert 10-16 s later.** `snap`
  (`/usr/sbin/screencapture`, with `sshd-keygen-wrapper` /
  `sshd-session` responsible) makes replayd show "com.apple.sshd-session is
  requesting to bypass the system private window picker and directly access
  your screen and audio" (Allow / Open System Settings) through
  UserNotificationCenter. The baked Screen Recording grant does not stop it, and
  the age of the image decides whether it comes (§The record of the capture alert).
  The alert becomes the active app, so an app that hides its windows on
  deactivate loses them, and a key sent then never reaches the app. Gate
  runs 3, 4 and 5 lost a key or the editor 11, 12 and 16 s after the step-1
  capture; run 5 traced it in the guest's unified log (tccd's
  kTCCServiceScreenCapture request at the capture, replayd's `SCAlert` at
  +14 s, the app inactive 2 s later). glance's
  first run (2026-12-22) failed its focus gate the same way: seconds after a
  capture, UserNotificationCenter was the frontmost app. Rule: **a driver
  takes its captures after its last gate on a key or on the frontmost app**
  (facet-edit's `shoot_editors`, the end of `glance-panel.sh`). A driver that
  only reads AX after a capture is unaffected, which is why the earlier
  profiles passed.
- **Delivery of a key is checkable from inside the app.** facet's
  FACET_DEBUG trace logs every keyDown that reaches an open editor, its key
  edges, and facet going inactive / active. A missing keyDown next to an
  "inactive" line is the lab's loss, not the app's: in the kept run-4 VM,
  minutes later and with facet active again, the same Return sent from a
  shell arrived every time and the rename went through.
- **macOS 26's one-time-code AutoFill takes key from a text field that names
  no content type.** If the app also does not set
  `NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac` in its Info.plist,
  it gets a SafariPlatformSupport window (`SPRoundedWindow`,
  level 101, an empty `NSRemoteView`, 312x237 under the field) 0.6-7 s after
  its field takes focus, in every facet-edit run of a facet with neither
  (runs 3-7, and one on 2026-12-23). It holds key for a few seconds; a click that lands then is
  lost (run 6: the right-click on a row never reached facet). Run 7 passed
  only because the window gave key back before the click. This is the app's
  bug, not the lab's — a user hits it too. sill's `ThemedTextField` names a
  content type (sill#282), and facet-edit's step 7 fails when any window from
  `/System/` took key from an editor, so the fix cannot regress behind
  a lucky timing.

facet-shell (facet t-yv9m, 2026-12-15, runs 2-4; projects t-88xc, 2026-12-22)
added five:

- **The app's own ScreenCaptureKit capture raises the same alert.** facet's
  hover preview (and its background grid thumbnails, every 4 s by default)
  call `SCScreenshotManager`; the alert then names the app ("Facet is
  requesting to bypass the system private window picker…",
  `AXSystemDialog` 260x332). The fixture turns the background capture off
  (`[grid] thumbnail-refresh-seconds = 0`), and the preview is the driver's
  last asserted step.
- **That alert takes key from facet 1.4-3.7 s after the click that started the
  capture**, sooner than the 10-16 s measured for `screencapture`, and facet
  then drops a preview that only its keyboard cursor holds (2026-12-22, facet
  5149221, sampled every 0.1 s inside 3 clones). Key went 0.3-1.0 s after
  replayd's `SCAlert showAlert…` log line and before the alert's window was on
  screen. The front app does not show it: facet stops being a regular app when
  it loses key, so TextEdit reads as the front app while
  UserNotificationCenter holds the focus. With facet's capture replaced by a
  drawn picture, the same click kept key and the preview for as long as it was
  watched, 11 s or more, in 3 clones out of 3.
- **Allow ends facet's alert for the clone too.** After it, each of 8
  further previews in 4 clones kept key and stayed up for as long as it was
  watched, 10 s or more. So the first click of the driver's preview step only
  raises the alert, `answer_capture_alert` answers it, and the assert is on a
  second click.
- **Opening the search field from the band's menu could end the tree's
  hover, so step 6 asserts it.** On facet `main` 7d721e2 (2026-12-23, two
  clones, three capsule-click moves onto rows per case) every move logged
  facet's `tree hover` after the menu was opened and closed, and after the
  search field was opened with `s` and closed. No move logged it once Search
  was picked in the menu, also after Escape. In the same cases with facet
  t-97k7 (facet#540), which draws the panel in one hosting view, every move logged
  it (one clone). The driver opens the menu's Search in step 3, so its pointer
  move in step 6 is the case that failed.
- **A window dropped with the pointer over the tree ended the tree's hover
  too, so step 4 always drops there.** While the window server moves a
  window by its title bar, the windows the pointer passes over get no
  `mouseEntered`. A drag that ends over the tree panel leaves AppKit without
  one, and every later move over the panel goes to the active app until the
  pointer leaves the panel and comes back. Measured 2026-12-24 (projects
  t-190p) with a bare `NSPanel` + `NSHostingView` and SwiftUI `.onHover`
  rows, no facet and no sill: the hover was gone after 23 of 23 such drops,
  and there after a drag that began in a window's content (5 of 5), after a
  drop off the panel (4 of 4) and when the panel was shown under a resting
  pointer (3 of 3). In facet, drops under the tree followed by two moves
  onto rows: `main` 7c8febf logged `tree hover` for 0 of 10 moves (5 drops),
  the published v9.0.1 for 0 of 6 (3 drops), and facet#548 for 16 of 16 (8
  drops, 2026-12-27). facet#548 covers the panel with a clear window for 50
  ms at the end of another app's drag, which makes the window server send the
  missing event. Step 4 used to drag red-1 onto blue-1 wherever they were:
  the drop ended under the tree only when red-1 was the right-hand tile, and
  step 6 failed in those runs. It now drags the right-hand tile onto the
  left-hand one, whose centre the tree covers. It lets go with the pointer at
  rest, so it would not see a cover that works only then: 8x8 at the pointer
  did, and lost the hover after 10 of 12 bare-app drops let go on the move.
  Only the macOS 26 guest guards facet#548: with facet e1c9ed8 minus that fix,
  step 6 failed on 26.5 (one run) and passed on 27.3 (4 of 4, 2026-12-29). Why
  it passes there is not known.
- **A single synthetic move inside a panel of an inactive app can go to the
  active app, so step 6 moves up to three times inside the row.** In the
  bare app above, with nothing wrong and the pointer already in the panel,
  single capsule-click moves from one row to another reached the app only
  through its global monitor, as another app's: 12 of 56 in one clone, 12
  of 29 in a second, 2 of 38 in a third. facet's tree took 40 of 40 such
  moves in two clones, and lost one in an earlier t-190p run: step 6's move
  from red-1's row to green-1's, after a drop off the tree, came as another
  app's while AppKit had the pointer inside the panel. The move that enters
  the panel always brings the hover, with its `mouseEntered`. Why a move
  goes astray is not known. Step 6's moves stay inside the row because a pointer
  that leaves the tree and comes back restores a lost hover, which would
  hide the case of the bullet above: there, all 8 of 8 moves inside the
  panel were lost in each of 8 drops.
- **A drag can end before the app has handled it.** facet logged the
  release and its `rwdrag commit` seconds after the process that posted the
  drag had exited (peekaboo 3.9.4, whose drags the loop used until 2026-12-28),
  and the prediction veil was up for only 2-3 s, less than one host-side
  ssh + AX-dump round. facet-shell samples the windows from a loop inside
  the guest until facet logs the commit.

### A synthetic event needs its sender alive (facet-edit, t-n52k, 2026-12-15)

facet-edit's step 3 (a right-click on a tag manager row, then Rename)
failed on facet `main` d1362e9, with the facet and sill code that had
passed capsule#29's run 8. Measured on the host Mac under load (load
average 30-108 on 12 cores, two VMs up):

- **The lab lost the click, not facet.** With facet's FACET_DEBUG
  mouse-down trace (facet#512), each failing run logged the row hover
  before and the Return after, and no right mouse-down: the event never
  reached any app. The old helper failed step 3 in 3 of 12 counted runs.
- **The window server drops an event whose sender has exited.** The
  guest's unified log of a failing run: tccd `No such process` /
  `Failed to create attribution chain` for the capsule-click pid (the
  PostEvent check walks the responsibility chain up to
  `sshd-keygen-wrapper`), then SkyLight `Sender is prohibited from
  synthesizing events` once per event the run posted: both moves, the
  down and the up. The sender is checked when the window server takes
  the event, not when it is posted. The old helper posted the down,
  slept 40 ms, posted the up and exited; the guest stalled for 1.3-1.75 s
  at a time ("Timer delayed by 1.51s"), so taking an event could outlast
  the sender.
- **The sender can see when an event was taken.**
  `CGEventSource.counterForEventType(.hidSystemState, eventType:)` and
  `buttonState` move at the same moment (to 0.1 ms), and the app's
  `NSEvent` timestamp is that moment. A probe helper that waited for the
  counter passed 5 runs of 5; its step-3 mouse-downs were taken after
  35.9, 325.7, 1.6, 12.0 and 162.4 ms, and the old helper would have lost
  the two slow ones.
- **On macOS 27.3 the counter moves only about every 0.5 s** (2026-12-28). In a
  probe that posted a move every 1.5 s it was 386-389 ms late each time, and an
  event tap saw the same moves after 0-15 ms. A stroke of 13 steps that waited for
  the counter took 6.5 s from down to hold, and wand-cast found each of its films
  standing still. With the tap, 13 steps took 0.2 s.
- Rule: **a helper that posts a synthetic event stays alive until the
  window server has taken it.** `capsule-click` waits until its own event tap, at
  the head of the HID events, has seen each event (exit 4 after 10 s), and
  facet-edit checks its exit status, so a lost click is reported as the lab's
  failure instead of a verdict on the app. When no menu follows a delivered
  click, facet-edit names which side lost it from facet's trace.
- **The helper rides the share, not the image.** Baked, a helper fix
  waits for the next bake. `verify.sh` compiles `helpers/click.swift` on
  the host (cached by source hash under `~/.tart/capsule-helpers/`) and
  copies it into the stage. The ssh-context grant covers a binary
  started over SSH wherever it lives: the probe ran from `/tmp`.
- Gate after the fix (facet main 42d276a): facet-edit passed 3 runs in a
  row, at host load 23-29, with another thread's VM up during the first
  two. Nothing in any run's log came from capsule-click.
- **A key needs its sender alive too, and the drivers' `keys` goes through
  `capsule-click` since 2026-12-28.** A control that posted one key and exited
  at once lost 14 of 20, and one that stayed alive for 20 ms lost none of 20.
  The window server took a key in 9-94 ms (100 samples; t-c5gp, 2026-12-22,
  guest macOS 26.5). `keys` was `peekaboo type` until then, and lost none in
  300 sends: peekaboo 3.9.4 never checks that a key was taken, but its process
  outlived the last one by 38-1104 ms.
- **A lost key leaves a trace in the guest's unified log**: one SkyLight
  `Sender is prohibited from synthesizing events` line per dropped event. The
  control's 14 lost keys left 28 lines (each a down and an up). When a step
  fails as if a key never arrived, look for that line first. The clone's log
  goes when `verify.sh` deletes the clone, so run with `CAPSULE_KEEP=1` and
  read this boot only (`sudo log show --last boot`).

### A typed key hides the cursor (t-0602, 2026-12-29)

**The first pointer event after a typed key must stay where the pointer is, or
SwiftUI on macOS 27 gives the app no hover.** An app hides the cursor at a typed
key until the mouse moves. While it is hidden, SwiftUI on macOS 27 starts no
hover, although AppKit still gets every move. A gate that types and then hovers
could therefore fail with nothing wrong in the app. So `capsule-click` starts every
move, click, drag and turn of the wheel with a move to where the pointer is.

Measured with a small app in clones of both images, a SwiftUI text field over three
rows with `onHover`. In each trial the pointer rested on a row, `capsule-click`
typed two letters, and the events of the table followed:

| guest | first event after the keys | cursor shown | hover on the next row |
|---|---|---|---|
| 27.3 | a move to where the pointer is, then one to the row | 10 of 10 | 10 of 10 |
| 27.3 | the same, with the keys typed over VNC | 3 of 3 | 3 of 3 |
| 27.3 | a move to another place, 1 to 160 pt away | 0 of 8 | 0 of 8 |
| 27.3 | the same, with the keys typed over VNC | 0 of 2 | 0 of 2 |
| 26.5 | a move to where the pointer is, then one to the row | 3 of 3 | 3 of 3 |
| 26.5 | a move to another place | 0 of 4 | 4 of 4 |

- **After a first move to another place, nothing that was tried showed the cursor**:
  a second move to the same place, a turn of the wheel, `IOHIDPostEvent`, a move
  over VNC (once each or more). After one more typed key, the first event counts
  again.
- **How the move is posted makes no difference.** Deltas, the session's event tap,
  four event sources, 20 to 40 small steps, `CGWarpMouseCursorPosition` and
  `CGDisplayMoveCursorToPoint` all left the cursor hidden, once each.
- **A move over VNC is no substitute.** It showed the cursor in 1 of 2 trials, and
  only a profile with `vnc = true` has it.
- **facet-edit fails without the first event.** Its step 3 types a filter and
  right-clicks a row. With facet e1c9ed8, whose sill 13.4.0 takes the row from the
  hover, the same build failed there on 27.3 with the `capsule-click` of 84d015b and
  passed with this one. facet logged `tagEdit pointer over build` only in the run
  that passed.
- **The first event does not hide a hover that a dropped window ended.** With it,
  `facet-shell` still fails at step 6 on 26.5 when facet lacks facet#548 (one run).
  On 27.3 that build passes with the `capsule-click` of 84d015b too (2 of 2).

### A fresh clone's login, and an app's first exec (t-sqky, 2026-12-15)

Measured by a probe on the host Mac: two clones of capsule-base, one
killing System Settings at first sight, one watching it for 150 s first
(host load average 20-36, guest macOS 26.5). The guest's unified log
named the launcher.

- **loginwindow's persistent-apps (TAL) pass reopened System Settings.**
  At login loginwindow reads
  `~/Library/Group Containers/group.com.apple.loginwindow.persistent-apps/persistantApps`
  (`previouslyRunningApps count:2`), launches each app stopped and then
  unstops it: `persistentAppPreLaunch | --- Index:0,
  bundleID:com.apple.systempreferences` → `Launching:/System/Applications/System
  Settings.app, hiddenFlag:0, stoppedFlag:1` → RunningBoard
  `LaunchRoleLaunchTAL` → launchd `Successfully spawned System
  Settings[414]` → `unstopApps:`. `TALLogoutSavesState = 0`,
  `NSQuitAlwaysKeepsWindows = 0` and the absence of Saved Application
  State do not stop it (`checkTALLoginOptions` logged
  `_persistentAppsEnabled: 1`).
- **The image kept System Settings in that list.** loginwindow rewrites
  the file only in a snapshot, 5 s after an app quits
  (`applicationQuit: | App: System Settings, quit, updating active
  tracking timer` → `writeCurrentPersistenceState: | Timer fired` →
  `Persistant app list saved`; 5.6 and 6.8 s after the first probe's
  kills). The shutdown path writes none: a second probe saw no save line
  between the snapshot and the next boot, and the file kept the
  snapshot's mtime and content. The consent script killed System
  Settings 3 s before `shutdown -h now`, before the timer fired, so the
  file kept its August 4 content [System Settings, Finder] and every
  clone logged in with it.
- **The run-start pkill ran before the pass.** The pass is timed by the
  guest's login, not by the first ssh: 1.5 s after it in one clone
  (guest boot +20 s), 10-24 s after it in the other (ssh at guest boot
  +68 s, host load 29). verify.sh killed ~2 s after the first ssh. In
  the second clone System Settings took the front 35 s after ssh, after
  a driver would have opened its app: the halo ring moved onto it
  (capsule#30) and facet-edit's tree lost key to it (t-2d89).
- **A kill holds for the boot.** Once the bundle was killed (agent
  included), nothing of System Settings came back in the next 120 s, in
  either clone. `systemsettingsagent` outlived one SIGTERM by 8 s.
- **Read this boot's pass only.** A clone carries its base's unified
  log. `log show --last 10m` within 10 min of an earlier boot returned
  that boot's pass, `Launching:` line included, as if it were this
  login's: 40-tidy.sh's second run read its first run's pass and failed
  an image that was already tidy, and the first sweep run after a tidy
  would have failed the same way. Both scripts read `--last boot`. A
  login that reopens nothing but Finder logs `previouslyRunningApps
  count:1`, `--- Index:0, bundleID:com.apple.finder` and `unstopApps: |
  skipping Finder`, and no `Launching:` line; two later boots of a tidied
  image logged exactly that, with no System Settings process.
- **Rule: tidy the image, assert at run time.** `provision/40-tidy.sh`
  (`make bake`'s stage 4) logs in once more, kills every app the login
  reopened besides Finder, waits for the snapshot that no longer names
  it, and shuts down. `verify.sh` kills nothing: it waits for the
  login's pass (its `previouslyRunningApps count:` line), fails a clone
  whose login reopened any app but Finder (naming 40-tidy.sh), and fails
  when the System Settings app (`Contents/MacOS/System Settings`) runs
  before or after the drive. Its `lab bare` line names the frontmost app
  the drive starts on.
- **`systemsettingsagent` alone does not fail a run** (t-rb0e,
  2026-12-22, guest macOS 26.5). The agent lives in the same bundle, and
  its LaunchAgent has `RunAtLoad`, so launchd starts it at every login
  with no app behind it (`Successfully spawned systemsettingsagent[399]
  because speculative`; it exited 12 s later). A check that matched the
  whole bundle failed a clean clone whenever it ran in that window. In
  t-6fqw it failed 4 of 10 clones, and where the process list was read,
  it held the agent alone. Started by hand (`launchctl kickstart`), the
  agent left Finder in front and opened no app. Opened by hand, the app
  took the front.
- Unexplained: in the first probe clone the frontmost app was
  `com.apple.AccessibilityUIServer` from 18 s after ssh to the end, the
  kill included; in the second it was none, then System Settings, then
  Finder. It was also frontmost at the lab check in 3 of the 12 sweep
  runs below, all of which passed.

The same fresh clones start an app slowly, and the drivers used to wait
for it with a count of retries:

- **An app's first exec takes seconds to tens of seconds.** perch took
  6, 20 and ~49 s from launch to `controller: started`, ~43 s of it
  before its first log line, and facet 26-39 s to its first refresh; a
  10-try summon loop missed facet's rail (t-67hz, t-hx78). Why the exec
  is slow is not measured. `launch_and_wait <pgrep-pattern> <label>
  <ready-ERE>` now waits up to `READY_SECS` (150 s) for the app-log line
  that says the app can be driven, and says how long it took:

  | profile | ready line |
  |---|---|
  | `facet`, `facet-*` | `refresh fetched` (FACET_DEBUG; `Controller.start` installs the DNC observer before the first refresh) |
  | `perch` | `controller: started` |
  | `wand` | `tome-tap: installed` or `tapCreate failed` (the driver then asserts which) |
  | `chord` | ` ready$` |
  | `halo` | `halo up` |
  | `glance` | `panel presented` (GLANCE_DEBUG; logged once per launch, after the dismiss monitors are installed) |
  | `sill-prism` | none: prism logs nothing, so the driver polls its gallery's AX for as long |

- **A command that may run twice is sent again when its connection drops.**
  Two of four perch runs died on the fixture copy with `scp: Connection
  closed` (exit 255) while another session's VM ran (t-hx78; cause not
  measured), and one run on the first command after its clone came up
  (t-spxj). `resend` runs such a command up to three times and says each
  drop: the copies, `caffeinate`, and the reading of the grants. A driver's
  command is not sent again once the login is through, because the guest may
  have run it already.

Six things stopped a run with nothing wrong in the app or the clone, most
often on a loaded host (projects t-z720, 2026-12-23):

- **One read of the login's log took over 8 minutes** (2026-12-22). It takes
  about 1 s on a clone at rest. The guest cuts each read off after
  `LOG_READ_SECS` (60 s), and the loop fails after `LOGIN_SECS` (600 s) with
  the exit status of every read.
- **`tart list` fails while another session deletes or clones a VM.** It reads
  the config of every VM. When one goes away in between, it lists nothing and
  exits 1 with `The file “config.json” couldn’t be opened because there is no
  such file`. Beside a loop that cloned and deleted a VM, 4 of 72 lists
  failed (tart 2.30.6). A gate that had reported a base as missing from the
  tart store, with the base there (t-4wks), fits this. `verify.sh` asks `tart get` for the
  one VM that it means: 35 of 35 answered beside the same loop.
- **A dropped ssh ended a run without a verdict.** `set -e` ends the loop at a
  failed command, and the exit status of a dropped ssh is 255. The loop's exit
  trap says `no verdict` and the exit status when neither PASS nor FAIL was
  said.
- **macOS on the host drops the packets of an ssh to the clone, unless the
  subnet of the VMs is exempt from its Local Network privacy.** The kernel's
  log names the connection, with `reason: NECP`. The guest repeats its answer
  for 18 s and gives up. The ssh hears of it at its first keepalive, 40 s
  after the last answer, and exits 255. An ssh that is still connecting ends
  with `Connection timed out during banner exchange`.

  Two keys of Apple's
  [TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
  exempt 192.168.64.0/24 on this Mac. dotfiles declares them in
  [`system/modules/defaults.nix`](https://github.com/akira-toriyama/dotfiles/blob/main/system/modules/defaults.nix),
  and they take effect after a restart of the Mac. Connections dropped before
  and after:

  | exempt | period | dropped |
  |---|---|---|
  | no | 2026-12-23 08:40 to 09:15 | 10 (3 of 12 gates met one) |
  | no | 2026-12-23 14:24 to 15:24 | 15 |
  | yes | 2026-12-23 21:58 to 2026-12-24 00:50 | 0 of 3557 |

  The count does not separate the exemption from the restart, which was the
  first in five weeks. Three ssh of the last period failed with no
  `reason: NECP` in the kernel's log. Two were still connecting and said
  `Connection reset by peer`; the third said nothing. The cause is not known.

  Without the exemption, the drops come in spells of minutes, in which the
  system logs `Got local network blocked notification` for each new
  connection. The spell of 09:48 on 2026-12-23 began when `nesessionmanager`
  logged `Updating policies`. In it, 210 short ssh commands all ended well, so
  few connections are lost. The app that the terminal runs in is not the
  cause: an ssh that was its own responsible process got the same
  notifications. This lists the drops (`log` alone is a builtin in zsh):

  ```sh
  /usr/bin/log show --last 1h --predicate 'process == "kernel" AND eventMessage CONTAINS "reason: NECP"'
  ```

  The loop tries an ssh again when it failed before the login, because it has
  sent no command by then. After the login only `resend` does. `ssh-drops.log`
  keeps what ssh said.
- **A command had 5 s to connect.** On a host at load 34 to 56, an ssh that
  only echoes took up to 7 s. It has 15 s (`ConnectTimeout`).
- **A clone of a good base was refused once for a missing Accessibility grant**
  (t-4wks). The cause is not known. The report of the grants comes over one
  ssh, and an empty report read as a missing grant. The loop tells the two
  apart, and on either it keeps the report (`permissions.txt`) and the rows
  of the system's TCC database (`tcc.txt`).

**Sweep on the tidied image** (2026-12-15, capsule 4e48303 and, for
facet-shell, 21d648d; one VM at a time; host load average 16-38 before
each run). Every run's `lab bare` line came 28-50 s after ssh with
nothing reopened but Finder, no System Settings process ran before or
after any drive, the ready lines came 4-8 s after launch (the 6-49 s
first execs above did not recur; why they were slow is still not
measured), and no scp was retried. The frontmost app at the lab check
was Finder in 9 runs and `com.apple.AccessibilityUIServer` in 3 (chord,
perch, facet-isolate), all of which passed.

| profile | app commit | verdict |
|---|---|---|
| chord | chord 1d82c09 | PASS |
| halo | halo adf6091 | PASS |
| perch | perch e0b575a | PASS |
| wand | wand b25267d | PASS |
| sill-prism | sill e55a974 | PASS |
| facet, facet-grid, facet-rail, facet-isolate, facet-degrade, facet-edit | facet 075793b | PASS each |
| facet-shell | facet 075793b | FAIL at 4b only: the DnD prediction veil stays after the drop, facet main's bug that facet t-yv9m fixes (its run 4 on main failed the same step alone) |

### The record of the capture alert (t-kvmn, 2026-12-29)

**The age of the image decides whether macOS asks about the captures of a clone.**
At the first capture, macOS asks when the image was baked 31 days before, and does not
when it was baked 29 days before. `answer_capture_alert` therefore reads what replayd
wrote down about the capture, and waits only for an alert that is due.

replayd keeps the record in `~/Library/Group
Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist`: for each client, among
others, `kScreenCaptureApprovalLastUsed` and `kScreenCaptureApprovalLastAlerted`. The last
step of `provision/30-consent-core.sh` takes a screenshot, so an image holds a record for
`/usr/libexec/sshd-keygen-wrapper` with both dates at its bake. Each cell was measured
once or more, in clones of macOS 26.5 (25F71) and 27.3 (26C62), and "none" means no alert
within 22 to 40 s:

| record before the capture | 26.5 | 27.3 |
|---|---|---|
| both dates 1 day old (an image baked the day before) | none | none |
| both dates 29 days old | none | not measured |
| both dates 31 days old | alert | alert |
| both dates 147 days old (`capsule-base-pk3`) | alert | no such image |
| last alert 31 days old or more, last use 1 day old or less | none | none |
| no record | alert | alert |

The dates of 29 and 31 days were written into the record of a clone, with replayd
restarted after it.

- **`screencapture` and a ScreenCaptureKit stream count alike.** With a fresh record,
  neither `screencapture` nor `capsule-watch film` raised the alert. In a clone of
  `capsule-base-pk3` each of them did.
- **An app that the loop launches has no record of its own.** facet's preview updated the
  one of `sshd-keygen-wrapper`, and raised no alert in a clone of a new image. In a clone of
  `capsule-base-pk3` it raised one, which names facet.
- **The record tells at once, and the alert can be late.** Where the alert came, one write
  set both dates to the time of the capture while the capture still ran, so no reader sees
  one without the other (7 of 7 captures by `screencapture` and `film`, on 26.5 and 27.3).
  The alert was up 0.4 to 9 s later. So a record that was used after the boot of the clone, and
  not alerted after it, means that no alert will come, however loaded the host is.
- **The capture that raises the alert succeeds.** `screencapture` exits 0 with a whole
  picture, also from the image of 147 days.
- **replayd reads the file once.** What is written into it after the first capture of a
  clone is lost, unless replayd is killed (`killall -9`, as root). A capture within the
  next seconds then fails, until launchd has started replayd again.

A driver that types or clicks after a capture calls `answer_capture_alert` even when no
run shows an alert: an image that raises none in its first weeks raises one in every clone
a month after its bake.

### Pixels and motion as a gate (halo-ring, t-shsj, 2026-12-22)

`halo-ring` checks what halo draws and when. A screenshot over ssh cannot:
the focus flash lasts 167 ms. `helpers/window-watch.swift`
(`capsule-watch`) runs in the guest. `pixels` records chosen points of the
display with ScreenCaptureKit, and `frames` polls the window list for a
window and its overlay.

- **Capture one app's windows, not the screen.** A display filter that
  includes only halo's process gives the ring on black. The wallpaper and
  the window under the ring never reach a sample, and a translucent pixel
  reads as its colour times its alpha. The filter names the app, so an
  overlay that is ordered out and in again stays in the recording.
- **One click on Allow ends the capture alert for the clone.** The alert of
  §Keys into an app that takes key came 5-20 s after the first capture.
  After the click it did not come back in 7 min and 18 further captures in
  the same VM. The driver takes one capture first, and then answers the alert if
  one is due (§The record of the capture alert). The alert does not move halo's ring: halo logged the app
  switch and stayed on its window.
- **A new frame is not a repaint.** ScreenCaptureKit delivered up to 60
  `.complete` frames a second while no sample changed. `capsule-watch`
  prints a line only when a sample changed, and the driver measures the cost
  of a ring at rest as CPU time.
- **Measure a line by its coverage, not by its full pixels.** The edges of
  the same 3 pt line fell differently on the pixel grid around Calculator
  and around TextEdit. The driver adds up how much of the line each pixel
  holds.
- **A helper rebuilt on the share can stay old in a running guest.** In a VM
  kept with `CAPSULE_KEEP=1`, the guest ran the first build of
  `capsule-watch` after the host had replaced the file, twice. A fresh clone
  has no such copy.

The AppKit ring on this gate, the baseline for its move onto sill's parts:
halo 4694c08 with sill 10.4.0, in four fresh clones at 1x (§The display),
2026-12-22 and 23, with a load average of 5 to 12 on the host.

| what | measured |
|---|---|
| drag: how long after the window the ring reached a position | median 12-16 ms, p95 45-204 ms, worst 66-266 ms |
| line at rest, default config | `7AA2F7`, 3.2 pt |
| light outside it, of 255, in 1 pt steps from the line outwards | 46 41 37 32 27 22 18 14 9 6 4 2 1 0 |
| flash | 4-5 blinks in 117-167 ms, line 4.8 pt |
| line with effect off, `FF2D95`, 8 pt | `FF2C95`, 8.0 pt |
| light outside it, the same way | 50 49 48 48 45 43 41 39 37 35 33 31 29 27 25 23 |
| pets, `pet-lap-seconds = 4` | one lap in 3.99-4.01 s, the ghost 32 pt behind chomp, 30-32 frames a second |
| CPU of halo at rest, default config | 0.6% of a core |
| CPU of halo with pets | 6.6-7.1% of a core |

The first value of each light row is the pixel next to the line.

A loaded host fails this gate with nothing broken in halo. The same halo
failed at load averages near 40 (two runs) and 78 (one run). Each of the
three runs failed one or more of the legs that watch a flash. In one of them
a flash stood still for 1.4 s, and in another the ring reached a position of
the drag 1.6 s late. The legs for the line at rest and its light passed in
each.

The gate fails a halo that is broken on purpose. One build had seven parts
broken, and the legs for the drag, the light, the reload in a flash, the
hidden overlay, the square corner and the pets each failed. Its seventh
part, a redraw clock that never stops, passed at 2.3% of a core, because a
ring without its glow is cheap to draw. A halo with only that clock broken
failed the CPU leg at 18.5% and passed every other one. Both broken builds
ran at 2x, where the pets took 8.2-12.5% of a core. At 1x, halo at rest took
4.8-6.2% with that clock and 0.5-0.7% without it, and the leg allows 3.0% (one
clone, two turns of each, 2026-12-23).

### Films of a gesture (wand-cast and wand, t-vpvg, 2026-12-22)

`wand-cast` draws a cast with the right button and checks which rule it
fired. `wand` opens the tome in each of its looks and checks what AX lists.
Both also film every look, so that two builds of wand can be compared by eye.
`wand-cast` judges two things in its films, and nothing judges the rest: the
fire burst and the fire decal come at the release and leave (t-ppa0), and in the
film of the stroke down the trail, the badge and the names on the cards are there
and leave (t-jjag). Both are below.

`film` in `verify.sh` runs a snippet in the guest while `capsule-watch film`
records one region of the display, everything but the pointer. `capsule-click
drag` prints a mark at the time the window server took the button-down, each
turn, the hold and the button-up. `film` keeps the PNG that was on screen a
chosen number of milliseconds after a mark. Given a box, it adds two marks of its
own, `drawn` when something came to the box and `bare` when that had left, and
says for how long the guest was paused before each.

- **The conditions are in the repo.** They are the fixture, the tables that a
  look adds to it, the strokes, the region, and an empty white TextEdit window
  under all of it, at the same frame in every run. The display is 1024x768
  points at 1x (§The display), and each `.film` file gives the scale: two
  runs compare only at the same scale. The times below were measured at 2x.
  The particles, the ink splatter and the ink of the `splatoon` theme are random,
  and an animated look is caught at another phase in each run.
- **A new look can make wand stand still.** The first stroke of a process
  still showed the start of the trail 0.6 s after the pointer had stopped, in
  each of three runs, so the driver draws one stroke that it does not film.
  The first `dracula` or `neon` stroke stood still in two runs out of five:
  the picture named `hold+300` had been drawn 232 ms before the hold. The
  `.film` file says how long before the pick each frame was drawn, and
  `wand-cast` takes a look again when a hold's picture is older than the hold.
- **A release that the window server took may not have reached the app.** On a
  busy Mac a config save overtook the release of the stroke before it: wand
  logged `config swapped mid-stroke` and fired nothing. The driver waits for
  the `recognised` line of each stroke before it saves the next config.
  With the host at a load average of 50, macOS disabled wand's event tap in
  the middle of a stroke, and wand dropped it (`stroke aborted by
  tap-disable`). The driver draws that stroke again.
- **The first drag session of a process is slow to appear.** The dragged row
  and the drop line were on screen 0.4 s (v12.1.0) and 0.7 s (main, 823a44a)
  after the pointer had stopped in the driver's DnD sort. It holds for 2 s.
- **The overlay is judged by how white six places are.** The window under it is
  white. With the button down, 5-80% of each place has to be white: the letters
  of a name, the sides of the trail, the icon in the badge. A bare place is 100%
  white, and a card without its name 0%. Where the badge is missing, the trail
  that starts under it leaves 96%. The names stand for the cards, because a
  card's blur alone fills as many pixels as the whole card. After the release
  each place has to be 100% white again, within 1.5 s. An overlay that left later
  passes only if it left within 0.8 s, not counting the time that the guest was
  paused.

  | wand | trail | badge | the four names |
  |---|---|---|---|
  | main (1d4b4a8) | 56% | 42% | 14, 17, 18, 19% |
  | 9e42476, trail and names hidden | 100% | 42% | 0% each |
  | 9e42476, cards and badge hidden | 56% | 96% | 100% each |

- **The fire effects are judged by when they came and left.** An effect has to be
  drawn within 300 ms of the release, not counting the time that the guest was
  paused. From then on, a burst has 1 s to leave and a decal 3.3 s. The pictures
  to compare are picked by `drawn` and `bare`. The first one of a burst differs
  from the bare window in at least 500 px. A decal, 1.5 s after it was drawn,
  differs in at least 200 px from the bare window, and from the decal 0.4 s before
  it is gone, because it fades.
- **A take that fails is repeated only if the guest was paused in it**, for the
  overlay and for the fire effects, three takes at most. A loaded host runs the
  guest's CPUs late, and wand waits with the rest of the guest: at load averages
  of 60 to 120 a burst came up to 1.4 s after the release (t-asq0, 2026-12-29).
- **TextEdit can be on screen before it answers AX.** In one run wand's question
  about the window under the first stroke failed (`copyElementAtPosition failed
  … err=-25204`), and the rule did not fire (t-zcdp, 2026-12-24). A TextEdit
  stopped with SIGSTOP during that stroke gives the same line and the same miss.
  The driver draws the first stroke again for this line in wand's log and for
  nothing else, three strokes at most.
- **A stream can lose its first frame.** A film waits for a frame before it says
  `ready`, and the screen can stand still until then. In a loaded guest that one
  frame is sometimes lost on its way to the film, and the log says `Video sample
  buffer missing SCStreamUpdateFrameStatus attachment`. In a macOS 26.5 guest with
  8 busy loops, 3 of 640 streams lost it. So the film replaces a stream that has
  sent no frame after 1 s, and each of the 3 then had one within 1.2 s of its
  start (t-xwxh, 2026-12-29).
- **A clone can stop sending anything to a stream.** A new process gets nothing
  either, and `screencapture` still works. It was seen in two clones about 30 min
  after their start: macOS 26 (2026-12-24), where replayd logged
  `screenframeCount=0`, and macOS 27 (2026-12-27). The cause is not known. Age
  alone is not it: a clone of each filmed at 30 and at 40 min. In the macOS 26
  one, 25 killed streams and 200 blurred panels did not bring it about either
  (2026-12-29). The error of `film` names `screencapture` for this case.
- **Two clones can run at once.** `wand` and `wand-cast` are two profiles, so
  each has its own build directory, clone and artifacts.

To take the baseline again, verify each profile with `CAPSULE_REF=v12.1.0` and
a `CAPSULE_NAME`. That tag is the last release that draws all of
these surfaces with AppKit.

### A second display (wand-displays, t-jjag, 2026-12-24)

`wand-displays` draws a cast on each of two displays and checks that the overlay
is on the display of the stroke and not on the other.
`helpers/virtual-display.m` runs in the guest and holds the second display,
1280x800 at 1x. The driver puts it at the right of the main one, then at its
left, then above it, while wand runs. In each of the six casts, wand 9e42476
changed 22620 px on the display of the stroke and none on the other. In the three
casts on the second display, wand 8d463aa changed none there.
The gate compares the region of the cast only, since the menu bar changes by
itself. With wand 1d4b4a8 nothing else changed on the other display.

- **macOS draws a window on one display only**, also a window that spans both.
  wand 8d463aa had one window. Started with the second display there, it had the
  window over both, and a cast on the main display showed nothing (t-zcdp).
- **`screencapture -x <a.png> <b.png>` takes one picture per display**, the main
  one first.
- **`capsule-place` puts the window on the second display.** A place at its left
  or above it has a negative coordinate, which peekaboo 3.9.4 read as another
  option. The driver dragged the window there by its title bar until 2026-12-29.

### The display: 1024x768 px at 1x (t-spxj, 2026-12-22)

`verify.sh` and the bake set `--display 1024x768px --no-display-refit`. The
guest then has a display of 1024x768 points at 1x, and a point is a pixel in
every capture. Measured with Tart 2.30.6 in fresh clones of `capsule-base`,
one for each row, on a host whose main screen is at 2x:

| `--display` | display in the guest | capture |
|---|---|---|
| `1024x768` | 1024x768 points at 2x | 2048x1536 px |
| `1024x768px` | 1024x768 points at 1x | 1024x768 px |
| `2048x1536px` | 2048x1536 points at 1x, also after a reboot | 2048x1536 px |

- **A size without a unit takes the scale of the host.** Its unit is points,
  and tart builds the guest's display from `NSScreen.main` of the host at
  each start (`graphicsDevice` in `Sources/tart/Platform/Darwin.swift`).
  Clones of one base came up at 1x and at 2x on the same day (2026-12-09).
  With `px`, tart reads no screen of the host and sets 72 pixels per inch.
  That comes from tart's source: no clone was started on a host at 1x.
- **No setting gives 2x on every host.** A display set in `px` offered the
  guest no 2x mode at 1024x768 or at 2048x1536, not even with
  `DisplayResolutionEnabled` in `com.apple.windowserver` and a reboot. What
  1x costs is detail: a line of half a point, which a Mac at 2x draws one
  pixel wide, has no pixel of its own in a capture.
- **Clicks and AX frames are in points, but a frame can move with the
  scale.** `wand` (v12.1.0) listed the same elements at 1x and at 2x in all
  28 of its AX dumps. 20 dumps were equal. In the two of the labeled toolbar
  the frames moved by up to 4 points, in the other six by 1.
- **All 15 profiles pass at 1x** (2026-12-22 and 23). `wand` and `wand-cast`
  ran wand v12.1.0, and the other 13 ran the last build of their app on this
  Mac.
- **2x does not break the row context menu.** wand v11.0.0 opened the tome,
  opened the row context menu and deleted the row in 8 rounds out of 8 in one
  clone at 2x, with a restart of wand before each round. In rounds 1 to 4 the
  capture alert of §Keys into an app that takes key was in front.

### Keys over VNC (perch-keys, t-4tv6, 2026-12-23)

A profile with `vnc = true` types on the VM's own keyboard, from the host,
through the VNC server of `tart run --no-graphics --vnc-experimental` and
`vncdotool` 1.3.0. Measured with perch f4d4663 in one clone, at a load average
of 30 to 142 on the host:

- **With both flags, tart opens no window on the host.** tart 2.30.6 opens the
  `vnc://` URL in Screen Sharing only without `--no-graphics`, and otherwise
  prints it (`Sources/tart/Commands/Run.swift`). `verify.sh` reads it from
  `tart-run.log`.
- **A picture from the VNC server can be minutes old.** It kept perch's pill
  from 02:27 while the guest's clock went to 02:29 and `screencapture` in the
  guest showed the screen without it. A picture taken about a minute later was
  a new one. So `screen` runs `screencapture` in the guest, after
  `answer_capture_alert`.
- **A second picture on one VNC connection may never come.** After `key 9
  capture`, the next `capture` got no answer within 8 s, in 6 runs of 6.
- **A held key repeats when the guest stalls.** `press` holds a key for the
  120 ms between two `vncdo` actions. In one run hint mode took a single `g` as
  `gg` and pressed that label. `hidutil property --set` with a long
  `HIDInitialKeyRepeat` stops it at once: a `g` held for 1.5 s was one letter
  with it, and `gg` without it. `verify.sh` sets it for a profile with
  `vnc = true`.
- **The desktop is not a constant background.** Its widgets redraw themselves:
  the weather and the date differed in two pictures 20 s apart. The driver puts
  an empty window under the test and leaves the menu bar and the Dock out of
  the comparison.
- **A key can go past perch after a stall.** The window server turns a key tap
  off when its app does not answer in time. With perch stopped for 3 s during a
  letter (`kill -STOP`), perch took the letter late, the Backspace after it
  went to Calculator, and the Esc after that ended the mode, in 3 runs of 3.
  The same Backspace was lost with no `kill` when the grid narrowed for the
  first time, while perch compiled code for the GPU for 2.5 s. The driver
  therefore narrows hint mode and the grid once before their keys count.
- **A click posted inside a key tap's callback loses its press.** perch
  (55fbb06) posts the click of `--grid` before the callback of the label's last
  key has returned, and swallows that key. Listen-only taps in the guest saw
  the press at `cghidEventTap` and never at `cgSessionEventTap`; the release
  arrived. Calculator got none of 10 clicks, and none of 3 from `--nudge`,
  which posts the same way. With the key handled after the callback, as drag
  mode does (`KeyTap(answersLater: true)`), it got 6 of 6. perch#237 handles
  every key that way, so the driver asks Calculator for the digit.
- **A miss is sampled, not pictured.** The pills are red for 0.2 s, and one
  picture over ssh takes longer. The fixture stretches the miss to 1 s, and
  `capsule-watch pixels` reads a point in each of the 16 pills of the keypad.
  With perch 7c0a5eb all 16 went from C000C0 to CB3A3A and stayed so for 1.1 s.
  With fc06c5e, which never drew the red, they went from C000C0 to black, and
  the gate failed (2026-12-24). The key waits for the first sample, not for
  `ready`: one recording was ready and had no sample when the miss was over, at a
  load average of 25 on the host. In 60 more starts at a load of 20, the first
  sample came up to 2.6 s after the start.

### A WindowServer that spins (t-tr0q, 2026-12-24)

**A clone's WindowServer can take a whole core for minutes, and a window that the
app drew can then be missing on the screen.** A gate that reads the screen fails
with nothing wrong in the app. It was seen in loops of the steps of `perch-keys`
(t-1zcv, 2026-12-24): perch's pills were in a picture of its window alone
(`screencapture -l`) and not on the screen. An older perch (fc06c5e) met it too.
One spell lasted about 10 minutes and ended by itself. Over 5 of its rounds
WindowServer took 224 s of CPU time in about 210 s. The cause is not known,
and about 210 more rounds of the steps in two clones did not bring it back.

So the loop reads WindowServer's CPU after each FAIL, three times over 2 s, and
says whether it spins: none of the three is under 80% of a core. The FAIL stays
a FAIL. `window-server.log` keeps the readings, and the verdict says how often it
was spinning.

One reading does not tell: a healthy clone reached 101% too. Healthy clones, one
reading every 2 s from the first ssh to the end of the gate, without the first
five, at a load average of 13 to 47 on the host:

| profile | readings | highest | highest that three in a row all reached |
|---|---|---|---|
| wand | 134 | 99% | 53% |
| halo-ring | 155 | 101% | 48% |
| facet-shell | 107 | 69% | 50% |
| perch-keys | 122 | 88% | 36% |
| wand-cast | 66 | 48% | 30% |
| sill-prism | 7 | 23% | 13% |

A `yes` in the guest, read in the place of WindowServer, gave 98.3, 94.5 and
98.8%, and the loop said that it spins. No WindowServer that spins has met this
check yet.

### The peekaboo daemon (t-978d, 2026-12-24)

**`verify.sh` runs peekaboo with `PEEKABOO_NO_REMOTE=1`. Without it, a command of
peekaboo 3.9.4 can start `peekaboo daemon`, which takes 1-2.6 of the clone's 4 cores
beside the app that the gate measures**, until 300 s have passed without a command.
On an idle desktop, a sample of its stacks showed it reading the running apps from
Launch Services over and over.

Measured in fresh clones with 3.9.4, with the processes read every 2 s, at a load
average of 26 to 78 on the host:

| | a daemon in the 30-40 s after `permissions status` | a daemon in the 20 s after `window set-bounds` | its CPU |
|---|---|---|---|
| without the variable | in 0 clones of 5 | in 4 of 4, at every reading | 112-167% |
| with it | in 0 of 1 | in 0 of 1 | - |

`permissions status` is the only peekaboo command of the loop today. The daemon that
it starts without the variable exits with "Bridge socket is already owned by another
host" (`~/.peekaboo/daemon.log` in the clone). Why is not known, so the variable
stays. 4.11.1 has a daemon too, but none ran 15 s after a `window list` without the
variable, in one clone each of macOS 27.3 and 26.5 (2026-12-29).

### A window drag on macOS 27 (glance, t-66tn, 2026-12-28)

**A drag of a window by its title bar ends 1 pt short to the right and down in a
macOS 27.3 guest.** glance's panel went from (580,128) to (619,187) for a drag by
40,60, and to (540,68) for one by -40,-60. TextEdit's window also moved 59 pt for
60, in three drags of three. In the macOS 26.5 guest the same drag of the panel
moves it by the full 60, with the same `capsule-click`. So `glance-panel.sh` takes
both places.

### Still unproven

- ~~The recipe does not pin peekaboo~~ — closed 2026-08-04 (t-qahk):
  `bake.sh` pins `PEEKABOO_PIN` and aborts the bake on a mismatch, so an
  unrelated `brew upgrade` on the host cannot change what the grants are read
  from. 3.9.4 until 2026-12-29, 4.11.1 since (t-6pq4). `bake.sh` says how to
  bump it.
- ~~`profiles/sill-prism.toml` remains a skeleton~~ — closed 2026-08-04
  (t-c4pv): the premise WAS wrong — prism is an executableTarget inside
  sill (an `akira-toriyama/prism` repo does not exist), so the profile
  builds the sill worktree with `patched-deps = []`. First green run
  the same day: 268 AX elements in a fresh clone (peekaboo 3.9.4 saw 0
  on this same app, the t-c4pv measurement), fixture theme + WidgetPage
  chrome asserted, bonus screenshot captured. The run found two
  constraints of a SwiftPM executable that ships a resource bundle.
  Both applied to the profile until 2026-12-09 (t-vazn): sill v9.0.0
  embeds its icon files in source and its build produces no resource
  bundle, so the profile copies the binary to `Contents/MacOS` and the
  driver matches `/Contents/MacOS/prism`, as every other driver does.
  `make verify PROFILE=sill-prism` passed with that layout the same
  day, again with 268 AX elements. The two constraints, as the
  2026-08-04 run measured them:
  - **A pure-SwiftPM executable with resources resists .app packaging.**
    The generated `Bundle.module` accessor probes exactly two paths:
    `Bundle.main.bundleURL/<name>.bundle` and the absolute host
    `.build` path. Launched from `Contents/MacOS` the bundleURL is the
    bundle ROOT, which codesign refuses to seal ("unsealed contents
    present in the bundle root") — both candidates are dead ends. The
    layout that worked reproduces the `swift run` shape INSIDE the
    bundle: real binary + resource bundles side by side under
    `Contents/Resources/bin/`, and `Contents/MacOS/<exe>` is a shim
    that execs it (Foundation then treats it as a flat launch, so the
    bundle is found beside the binary and everything stays sealed).
  - **The shim's un-normalized exec path is the process command line**
    (`…/Contents/MacOS/../Resources/bin/prism`), so a driver for that
    layout must pgrep/pkill on `Resources/bin/prism` — a
    `/Contents/Resources/…` pattern silently never matches and reads as
    "app did not start".
