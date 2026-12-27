# glossary

Shared vocabulary so the user and Claude Code don't drift. Adding or
renaming a term lands in the same PR as the code change (house rule).

- **capsule** — this project; a reproducible, disposable Tart VM for
  headless GUI verification. Also the metaphor: throw it → a lab
  appears; fold it → gone.
- **base image** — the baked, cached macOS VM the recipe produces, stored in
  `~/.tart`, one for each macOS version of the guest: `capsule-base-27` from
  `ghcr.io/cirruslabs/macos-golden-gate-vanilla` (the default) and `capsule-base`
  from `ghcr.io/cirruslabs/macos-tahoe-vanilla` (macOS 26, the OS floor of the
  apps; `MACOS=26`). The `Makefile` pins both tags. The heavier `-base` variant is
  not needed.
- **recipe** — the diffable source of truth: `provision/*.sh` +
  `packer/base.pkr.hcl` + `Makefile`. Bakes the base image. Lives in
  git; the image does not.
- **the loop** — the daily op: `tart clone` (copy-on-write) → `tart run
  --dir:ro` → drive → `tart delete`. Cheap; runs per verification.
- **bake** — the rare, local act of producing the base image from the
  recipe. Not doable on GitHub-hosted CI (no nested virt for macOS
  guests); runs on the host Mac or a self-hosted Apple-silicon runner.
- **bake-by-consent** — the mechanism for baked TCC grants: boot the
  base once and answer the AX + Screen-Recording prompts, then snapshot.
  Not a human touch — `provision/30-consent-core.sh` drives the panes
  over VNC with zero host windows. Alternatives (sqlite3 pre-seed,
  MDM/PPPC) are impractical here — see design.md.
- **shared core** — what every verify VM needs, identical across apps:
  4 CPUs and 8 GB, one display of 1024×768 px at 1x,
  AX + Screen-Recording grants for the ssh context, a click helper +
  peekaboo, SSH admin/admin. Baked into the base image. Deliberately
  **no toolchain**: apps are built and signed on the host and arrive
  over a read-only share.
- **variable surface** — the per-app bits a **profile** parameterizes:
  which repo/worktree/branch to run, local dependency overrides, the
  build command, the fixture config, and the driver script.
- **profile** — a `profiles/<app>.toml` capturing one app's variable
  surface. `profiles/wand.toml` is the worked example.
- **fixture** — a complete, self-contained app config used for an
  acceptance run (e.g. `fixtures/wand-tome.toml`). glance has no config:
  its fixture, `fixtures/glance-panel.md`, is the text it reads on stdin.
- **film** — a recording of one region of the guest's screen during one
  gesture, kept as the pictures that were on screen at chosen times after a mark
  (`film` in `verify.sh`). A **mark** is a moment with a name: the time the
  window server took a button-down, a turn, a hold or a button-up, or any
  other that the driver names.
- **look** — one config of an app, with the gesture that shows it: a film
  each in `drivers/wand-cast.sh` and `drivers/wand-tome.sh`.
- **the gate** — the risk-gated bring-up experiment that preceded the
  Packer bake: prove one headless vertical slice by hand first. Passed
  2026-08-03 and superseded by `make bake`; kept as a term because
  design.md records its result.
- **two-tier verify** — **AX-only** (capsule's own AX walker
  `capsule-ax-dump`, plus the app's own log) is human-zero *forever*;
  **screenshot** (peekaboo `image --mode screen`) is human-zero only
  within the Screen-Recording ~monthly re-confirm window. Default
  acceptance to the AX tier.
- **ssh-context grant** — the TCC grants that `sshd-keygen-wrapper`
  holds in the base image: Accessibility and Screen Recording, from the
  bake. A process started as a child of an SSH session is covered by
  them, the app under test included, even when it is signed ad-hoc. An app
  started through Launch Services (`open`) does not. design.md records
  the measurements.
