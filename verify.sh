#!/usr/bin/env bash
# capsule/verify.sh — the DAILY loop: build the product on the HOST,
# clone a fresh ephemeral VM from the baked base, share the bundle
# read-only, drive the GUI headlessly, capture the result, and destroy
# the clone.
#
#   usage: ./verify.sh <base-image> <profile.toml>
#   env:   CAPSULE_KEEP=1   keep the clone (and leave it running) for
#                           post-mortem SSH instead of deleting it
#          CAPSULE_NO_BUILD=1  reuse the last host build (fast iteration
#                           on a driver; skips the build)
#          CAPSULE_SLOT_WAIT=<seconds>  how long to wait for a VM slot
#                           (default 1200; 0 gives up at the first refusal).
#                           macOS runs two macOS VMs at a time, whoever
#                           started them; the loop waits while both are taken
#          CAPSULE_REF=<ref>  build this ref of the app repo, not the
#                           profile's `branch`. `origin/<branch>` is fetched
#                           first; any other ref is taken as the repo has it
#          CAPSULE_NAME=<tag>  name the run <profile>-<tag>: its own clone,
#                           build tree, stage and artifacts, so two runs of
#                           one profile can go side by side
#          CAPSULE_DEPS="<package>=<path> …"  build against these local
#                           packages, not the profile's `patched-deps`
#          CAPSULE_PATCH=<file>  `git apply` this to the build tree. The
#                           verdict then says that the build was patched
#
# Shape (each stage's WHY is in docs/design.md):
#   1. profile   — per-app variable surface, parsed on the host
#   2. host build — a DETACHED git worktree of the app repo under
#      ~/.tart/capsule-work/<name>, so the loop never checks out a
#      branch in the tree a human/other session is using (the
#      cross-session collision capsule exists to remove). Every
#      profile builds its app ad-hoc: the app needs no signing
#      identity in the guest
#   3. stage      — the ONLY thing the guest sees: a small directory
#      holding the bundle + fixture, shared :ro over virtiofs
#   4. clone/run  — APFS copy-on-write clone, --no-graphics, its display
#      pinned to 1024x768 px at 1x (docs/design.md §The display). A profile
#      with `vnc = true` also gets the clone's keyboard over VNC
#   5. drive      — profiles/<x>.toml names a drivers/<x>.sh that gets
#      sourced and must define `drive`; it runs on the HOST and talks
#      to the guest through the helpers below (guest stays
#      toolchain-free — JSON is parsed here, not there). A driver keeps
#      only the app-specific proof; the steps that drivers share are the
#      composed helpers (launch_and_wait, summon_until, ax_wait, ax_frame,
#      assert_labels, snap_bonus, …), never re-implemented per app
#   6. verdict    — artifacts/<name>/ holds every capture; the clone is
#      destroyed either way, and the apps in it with it: a driver ends none
#
# Exit: 0 pass · 1 assertion failed · 2 usage · 3 missing prerequisite (also
# a ref that cannot be fetched and a patch that does not apply), or no VM
# slot within CAPSULE_SLOT_WAIT. Any other code is that of a
# command that ended the loop. A run that ends with no PASS and no FAIL
# says so.
set -euo pipefail
PATCH="${CAPSULE_PATCH:-}"
case "$PATCH" in ''|/*) ;; *) PATCH="$PWD/$PATCH" ;; esac
cd "$(dirname "$0")"

BASE="${1:-}"
PROFILE="${2:-}"
[ -n "$BASE" ] && [ -n "$PROFILE" ] || {
  echo "usage: verify.sh <base-image> <profile.toml>" >&2; exit 2; }
[ -f "$PROFILE" ] || { echo "verify: no such profile: $PROFILE" >&2; exit 2; }
SLOT_WAIT="${CAPSULE_SLOT_WAIT:-1200}"
[[ "$SLOT_WAIT" =~ ^(0|[1-9][0-9]*)$ ]] || {
  echo "verify: CAPSULE_SLOT_WAIT is a number of seconds, not '$SLOT_WAIT'" >&2; exit 2; }
[[ "${CAPSULE_NAME:-x}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || {
  echo "verify: CAPSULE_NAME is letters, digits, '.', '_' and '-', not '$CAPSULE_NAME'" >&2; exit 2; }
if [ "${CAPSULE_NO_BUILD:-}" = 1 ]; then
  for v in CAPSULE_REF CAPSULE_DEPS CAPSULE_PATCH; do
    [ -z "${!v:-}" ] || {
      echo "verify: CAPSULE_NO_BUILD=1 reuses the last build, so $v would do nothing — drop one of them" >&2; exit 2; }
  done
fi
[ -z "$PATCH" ] || [ -f "$PATCH" ] || { echo "verify: no such patch: $PATCH" >&2; exit 3; }

# A clone/pull must never auto-prune the OCI cache and evict other VMs.
export TART_NO_AUTO_PRUNE=1

need() { command -v "$1" >/dev/null 2>&1 || {
  echo "verify: $1 not installed — ${2:-install it and retry}" >&2; exit 3; }; }
need tart
need yq "profiles are TOML and are parsed on the host"
need jq "peekaboo's JSON is parsed on the host — the guest is toolchain-free"
need swiftc "the helpers on the share are compiled on the host each run (Xcode or the Command Line Tools)"

# Fail fast, and say HOW to get a base, not just that one is missing:
# bake is human-zero (docs/design.md §Bake result), and the .tvm route
# needs the baker's key dir too — both were mis-read as "interactive"
# or "just the file" before this guard spelled them out (t-cc79).
#
# `tart get` reads one VM. `tart list` reads them all, and it exits 1 and
# lists nothing when another session deletes or clones a VM meanwhile ("The
# file “config.json” couldn’t be opened"): 4 of 72 lists, and 0 of 35 gets,
# beside a loop that did both (tart 2.30.6, 2026-12-23).
tart get "$BASE" >/dev/null || {
  echo "verify: base image '$BASE' not in the local tart store — two routes" >&2
  echo "        (docs/design.md §Bootstrapping):" >&2
  echo "        make bake    # human-zero, self-contained: packer + vncdotool, after" >&2
  echo "                     # the one-time pull of ~30 GB. MACOS=26 for that guest" >&2
  echo "        make import  # peer Mac ran 'make export': move the ~19 GiB .tvm" >&2
  echo "                     # AND its ~/.tart/capsule-ssh/ (image trusts only its baker)" >&2
  exit 3; }

say()  { echo "capsule: $*"; }
DECIDED=""   # set once the run has said PASS or FAIL
fail() { echo "capsule: FAIL — $*" >&2; VERDICT=1 DECIDED=1; window_server; return 1; }

# --- 1. profile -----------------------------------------------------
pf()  { yq -p toml -o=json -r "(${1}) // \"\"" "$PROFILE"; }
pfa() { yq -p toml -o=json -r "((${1}) // []) | .[]" "$PROFILE"; }

NAME="$(pf .name)"
WORKTREE="$(pf .worktree)"
REF="${CAPSULE_REF:-$(pf .branch)}"
APP="$(pf .app)"
BUILD="$(pf .build)"
FIXTURE="$(pf .fixture)"
FIXTURE_DEST="$(pf '.["fixture-dest"]')"
TIER="$(pf '.["verify-tier"]')"
LAUNCH_STDIN="$(pf '.["launch-stdin"]')"
VNC="$(pf .vnc)"
DRIVER="$(pf .driver)"

[ -n "$NAME" ]   || { echo "verify: profile has no name" >&2; exit 2; }
if [ -n "${CAPSULE_NAME:-}" ]; then
  NAME="$NAME-$CAPSULE_NAME"
  # facet + grid is the name of another profile, with its own runs.
  ! grep -qxF "name = \"$NAME\"" profiles/*.toml || {
    echo "verify: CAPSULE_NAME=$CAPSULE_NAME makes '$NAME', the name of another profile" >&2; exit 2; }
fi
[ -n "$DRIVER" ] || { echo "verify: profile $NAME declares no driver" >&2; exit 2; }
[ -f "$DRIVER" ] || { echo "verify: driver not found: $DRIVER" >&2; exit 2; }
[ -d "$WORKTREE" ] || { echo "verify: worktree not found: $WORKTREE" >&2; exit 3; }
if [ "$VNC" = true ] || [ "$(pf '.["reads-pictures"]')" = true ]; then
  # The venv of the bake (provision/30-consent-core.sh); its python reads the
  # pictures (helpers/pixels.py).
  VNCDO="${CAPSULE_VNCDO:-$HOME/.tart/capsule-venv/bin/vncdo}"
  VNC_PYTHON="$(dirname "$VNCDO")/python3"
  [ -x "$VNCDO" ] && "$VNC_PYTHON" -c 'import PIL' 2>/dev/null || {
    echo "verify: profile $NAME types over VNC or reads pictures, and needs vncdotool and pillow:" >&2
    echo "        python3 -m venv ~/.tart/capsule-venv &&" >&2
    echo "        ~/.tart/capsule-venv/bin/pip install vncdotool pillow" >&2
    echo "        (or CAPSULE_VNCDO=/path/to/vncdo, in a venv that has both)" >&2
    exit 3; }
fi

ART="artifacts/$NAME"
rm -rf "$ART"; mkdir -p "$ART"
VERDICT=0

# --- 2. host build --------------------------------------------------
# Detached worktree: resolves any ref of the app repo (including an
# unpushed branch — worktrees share the object store) without touching the
# checkout a human or another session has open. Kept across runs so
# SwiftPM rebuilds are incremental.
WORK="$HOME/.tart/capsule-work/$NAME"
# What the last build that ended well was made of: a line for the messages,
# then the patch, if any. A CAPSULE_NO_BUILD=1 run reads it back.
BUILT="$WORK/.build/capsule-built"
if [ "${CAPSULE_NO_BUILD:-}" != "1" ]; then
  # A stale origin/main would pass or fail for a version that nobody asked
  # about, so a failed fetch ends the run. Only the one branch: a plain
  # `git fetch` leaves the ref of a branch that is gone from the remote.
  if [[ "$REF" == origin/* ]]; then
    remote_branch="${REF#origin/}"; remote_branch="${remote_branch%%[~^]*}"
    fetch=(git -C "$WORKTREE" fetch --quiet origin
           "+refs/heads/$remote_branch:refs/remotes/origin/$remote_branch")
    # Twice: of two runs that fetch a moved branch at once, one fails with
    # "cannot lock ref" (60 of 60 pairs, 2026-12-23) and then finds it fetched.
    "${fetch[@]}" 2>/dev/null || "${fetch[@]}" || {
      echo "verify: could not fetch '$remote_branch' from origin of $WORKTREE, so $REF may be old" >&2
      echo "        (CAPSULE_REF=<ref> builds a ref that the repo has, such as main)" >&2
      exit 3; }
  fi
  COMMIT="$(git -C "$WORKTREE" rev-parse --verify --quiet "$REF^{commit}")" || {
    echo "verify: $WORKTREE has no ref '$REF'" >&2; exit 3; }
  git -C "$WORKTREE" worktree prune
  if [ -e "$WORK/.git" ]; then
    # The tree is the loop's own. What the last run left in it goes: its patch,
    # and a Package.resolved that SwiftPM rewrote, which stopped the next
    # checkout (t-yv9m). `.build` is ignored, so it stays.
    git -C "$WORK" reset --hard --quiet
    git -C "$WORK" clean -fdq
    git -C "$WORK" checkout --detach --quiet "$COMMIT"
  else
    rm -rf "$WORK"
    git -C "$WORKTREE" worktree add --detach --quiet "$WORK" "$COMMIT"
  fi
  rm -f "$BUILT"
  WHAT="$REF ($(git -C "$WORK" rev-parse --short HEAD))"
  # Uncommitted work in $WORKTREE is deliberately NOT verified: the run
  # must be reproducible from a commit, or from a commit and a patch.
  # --index also stages the files that a patch adds, so that the reset above
  # finds them again, ignored ones too.
  if [ -n "$PATCH" ]; then
    git -C "$WORK" apply --index --whitespace=nowarn "$PATCH" || {
      echo "verify: $PATCH does not apply to $WHAT" >&2; exit 3; }
  fi

  # The build takes the caller's toolchain (xcode-select, DEVELOPER_DIR).
  # The loop records it and does not pin it. A failing command here goes
  # into the record and leaves the verdict to the build.
  (cd "$WORK" && bash -xc 'xcode-select -p; swift --version; xcrun --show-sdk-version') \
    >"$ART/toolchain.txt" 2>&1 || true

  # SwiftPM local-path overrides for unreleased dependencies. `edit`
  # state is STICKY — it lives in the build worktree, so a dependency
  # would keep being overridden after the profile stopped asking for it,
  # and the run would silently verify something that nobody asked
  # for. Clear every edited dependency first, then apply the list.
  WS="$WORK/.build/workspace-state.json"
  if [ -f "$WS" ]; then
    while IFS= read -r stale; do
      [ -n "$stale" ] || continue
      say "clearing stale patched dep: $stale"
      (cd "$WORK" && swift package unedit --force "$stale" >/dev/null 2>&1 || true)
    done < <(jq -r '.object.dependencies[]? | select(.state.name == "edited")
                    | .packageRef.name' "$WS" 2>/dev/null)
  fi
  DEPS="$(tr -s ' ' '\n' <<<"${CAPSULE_DEPS:-}")"
  [ -n "$DEPS" ] || DEPS="$(pfa '.["patched-deps"]')"
  while IFS= read -r dep; do
    [ -n "$dep" ] || continue
    [[ "$dep" == ?*=?* ]] || {
      echo "verify: a patched dep is <package>=<path>, not '$dep'" >&2; exit 2; }
    dep_path="${dep#*=}"
    dep_path="${dep_path/#\~/$HOME}"   # profiles may write ~ for the home dir
    [ -d "$dep_path" ] || {
      echo "verify: patched-dep path does not exist: $dep_path" >&2; exit 3; }
    dep_path="$(cd "$dep_path" && pwd)"
    (cd "$WORK" && swift package edit "${dep%%=*}" --path "$dep_path")
    WHAT+=", ${dep%%=*}=$dep_path ($(git -C "$dep_path" describe --always --dirty --exclude '*' 2>/dev/null || echo "not a git repo"))"
  done <<<"$DEPS"
  [ -z "$PATCH" ] || WHAT+=", patch ${PATCH##*/}"

  say "building $NAME @ $WHAT in $WORK"
  (cd "$WORK" && bash -c "$BUILD") >"$ART/build.log" 2>&1 \
    || { echo "verify: build failed (see $ART/build.log, toolchain in $ART/toolchain.txt)" >&2; exit 1; }
  mkdir -p "${BUILT%/*}"; printf '%s\n' "$WHAT" "$PATCH" >"$BUILT"
else
  { IFS= read -r WHAT && IFS= read -r PATCH; } 2>/dev/null <"$BUILT" || {
    echo "verify: CAPSULE_NO_BUILD=1, but $WORK holds no build that ended well — run once without it" >&2; exit 3; }
  say "CAPSULE_NO_BUILD=1 — reusing the last build in $WORK: $NAME @ $WHAT"
fi

[ -d "$WORK/$APP" ] || { echo "verify: build produced no $APP in $WORK" >&2; exit 1; }

# --- 3. stage (the only thing the guest sees) -----------------------
STAGE="$HOME/.tart/capsule-stage/$NAME"
rm -rf "$STAGE"; mkdir -p "$STAGE"
ditto "$WORK/$APP" "$STAGE/$APP"          # ditto preserves the signature
codesign --verify --strict "$STAGE/$APP" 2>>"$ART/build.log" || {
  echo "verify: staged $APP failed codesign --verify — the build left it" >&2
  echo "        unsigned or changed it after signing; see $ART/build.log" >&2; exit 1; }
# No early `exit` in the awk: closing the pipe early would SIGPIPE
# codesign, and `set -o pipefail` turns that into a failed run.
SIGN_ID="$(codesign -dv --verbose=2 "$STAGE/$APP" 2>&1 |
             awk -F= '/^Authority=/ && !a {a=$2}
                      /^Signature=adhoc/ {h=1}
                      END {print (a ? a : (h ? "ad-hoc" : "?"))}')"
say "staged $APP (signed: $SIGN_ID)"
[ -n "$FIXTURE" ] && cp "$FIXTURE" "$STAGE/fixture.toml"

# stage_helper <source in helpers/> <name> — compile a guest helper here and
# put it on the share. The helpers that ride the share are not baked into the
# base: a fix then takes effect on the next run, not the next bake (t-n52k).
# Cached by the source's hash, so runs from clones that differ never swap
# binaries; built under a temp name and moved, so concurrent runs never see
# half a file. Any binary started over SSH is covered by the ssh-context
# grant (provision/30-consent-core.sh), wherever it lives.
stage_helper() {
  local src="helpers/$1" bin
  bin="$HOME/.tart/capsule-helpers/$2-$(shasum -a 256 "$src" | cut -c1-12)"
  if [ ! -x "$bin" ]; then
    mkdir -p "$(dirname "$bin")"
    swiftc -O -target "$(uname -m)-apple-macos26.0" -o "$bin.$$" "$src" >>"$ART/build.log" 2>&1 \
      || { echo "verify: $src did not compile (see $ART/build.log)" >&2; return 1; }
    mv -f "$bin.$$" "$bin"
  fi
  cp "$bin" "$STAGE/$2"
}
stage_helper click.swift capsule-click && stage_helper window-place.swift capsule-place || exit 1

EXE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' \
        "$STAGE/$APP/Contents/Info.plist" 2>/dev/null || echo "")"
[ -n "$EXE" ] || { echo "verify: $APP has no CFBundleExecutable" >&2; exit 1; }

SHARE="/Volumes/My Shared Files/capsule"
GUEST_APP="$SHARE/$APP"

# --- 4. clone + run -------------------------------------------------
VM="capsule-run-$NAME"
RUNLOG="$ART/tart-run.log"

cleanup() {
  local rc=$?
  # `set -e` ends the loop at a command that failed outside a condition, and
  # says nothing.
  [ -n "$DECIDED" ] || say "no verdict — the run ended before one (exit $rc)" >&2
  if [ "${CAPSULE_KEEP:-}" = "1" ]; then
    say "CAPSULE_KEEP=1 — leaving $VM running (ssh -i ${KEY:-?} admin@${IP:-?})"
  else
    # Guard, don't default: the trap is armed before TART_PID is
    # assigned, and `kill 0` would SIGTERM the caller's whole process
    # group — make and the interactive shell included (t-gsen).
    [ -n "${TART_PID:-}" ] && kill "$TART_PID" 2>/dev/null || true
    for _ in $(seq 1 20); do
      [ "$(vm_state)" = "running" ] || break
      sleep 1
    done
    tart delete "$VM" 2>/dev/null || true
  fi
  exit "$rc"
}
vm_state() { tart get "$VM" --format json 2>/dev/null | jq -r .State; }

tart delete "$VM" 2>/dev/null || true     # a stale clone from a crashed run
say "cloning $BASE -> $VM (APFS copy-on-write)"
tart clone "$BASE" "$VM"
trap cleanup EXIT
GUEST="$BASE"   # for the verdict; the macOS in it joins once the clone answers
echo "image: $BASE" >"$ART/guest.txt"
# Both parts are load-bearing. Without `px` the unit is points, and tart
# gives the guest the scale of the host's main screen. Without
# --no-display-refit the guest can resize itself, and every click
# coordinate silently shifts (2026-08-03).
tart set "$VM" --display 1024x768px --no-display-refit

# --no-graphics also beside --vnc-experimental: without it, tart opens the
# server's URL on the host, in Screen Sharing (tart 2.30.6, Run.swift).
RUN_FLAGS=(--no-graphics)
[ "$VNC" != true ] || RUN_FLAGS+=(--vnc-experimental)
start_vm() {
  tart run "$VM" "${RUN_FLAGS[@]}" --dir="capsule:$STAGE:ro" >"$RUNLOG" 2>&1 &
  TART_PID=$!
  RUN_T0=$SECONDS
}

# tart_run_ended — `tart run` exited before the clone answered. With both
# VM slots taken, wait and start it again; any other reason ends the run.
# The refused start is the only check that cannot race: a `tart list`
# before the start missed a slot that another session took during the
# build (t-e794). The message is tart's (2.30.6), and it names only the
# VMs that tart runs.
SLOT_T0=""
tart_run_ended() {
  local holders left
  TART_PID=""   # it has exited; cleanup must not signal its old pid
  grep -q 'The number of VMs exceeds the system limit' "$RUNLOG" || {
    echo "verify: tart run died — the end of $RUNLOG:" >&2
    tail -n 5 "$RUNLOG" | sed 's/^/        /' >&2
    exit 1; }
  holders="$(sed -n 's/.*(other running VMs: \(.*\)).*/\1/p' "$RUNLOG")"
  [ -n "$holders" ] || holders="VMs that tart does not list"
  [ -n "$SLOT_T0" ] || {
    SLOT_T0=$SECONDS
    say "no free VM slot, taken by: $holders — waiting up to $SLOT_WAIT s (CAPSULE_SLOT_WAIT)"; }
  left=$((SLOT_WAIT - (SECONDS - SLOT_T0)))
  [ "$left" -gt 0 ] || {
    echo "verify: no free VM slot within $SLOT_WAIT s (CAPSULE_SLOT_WAIT), taken by: $holders" >&2
    CAPSULE_KEEP=""   # a clone that never booted holds nothing to look at
    exit 3; }
  # Short, to win the slot from a session that polls `tart list` every 10 s:
  # with 15 s here, one start every 19 s, two waits of 1200 s got none of the
  # slots that came free (2026-12-22).
  sleep $((left < 2 ? left : 2))
  start_vm
}

start_vm

KEY="$HOME/.tart/capsule-ssh/id_ed25519"
[ -f "$KEY" ] || {
  echo "verify: no capsule SSH key at $KEY — 'make bake' generates it; an" >&2
  echo "        IMPORTED image trusts only its baker's key, so copy that" >&2
  echo "        machine's ~/.tart/capsule-ssh/ here (docs/design.md §Bootstrapping)" >&2
  exit 3; }
SSH_OPTS=(-i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
          -o LogLevel=ERROR -o ConnectTimeout=15
          -o ServerAliveInterval=40 -o ServerAliveCountMax=1)
# ConnectTimeout covers only the start of a connection. On a host at load 34
# to 56, an ssh that only echoes took up to 7 s, most of it before its session
# began (2026-12-23). Without the
# ServerAlive pair, an ssh whose connection had died in the guest hung for
# 9 minutes (t-shsj); with it, ssh gives up after about a minute of silence.
# The minute is for a loaded host, where the whole guest stalls. It comes
# from the interval, not from interval x count: the host's TCP drops the
# connection 18 s after the first keepalive that nothing acknowledges. With
# pf dropping every packet in the guest, interval 10 and count 6 ended after
# 28 s, and interval 40 outlived 45 s of silence (2026-12-22).

# The loop exits once an ssh command has run in the guest, and the
# post-loop guard checks that same fact (t-gsen). An open port 22 was
# not enough: three times the first ssh after `nc -z` saw the port open
# failed with "Connection timed out during banner exchange" (t-vazn,
# t-0kj4). Each failed probe's error goes to ssh-wait.log; a refused
# key ends the wait at once, since no retry changes it.
IP="" SSH_UP="" SSH_ERR=""
TRIES=0
while [ "$TRIES" -lt 60 ]; do
  kill -0 "$TART_PID" 2>/dev/null || { tart_run_ended; TRIES=0; }
  TRIES=$((TRIES + 1))
  IP="$(tart ip "$VM" 2>/dev/null || true)"
  if [ -n "$IP" ]; then
    [ -z "$SLOT_T0" ] || { say "got a VM slot after $((RUN_T0 - SLOT_T0)) s"; SLOT_T0=""; }
    SSH_ERR="$(ssh -n -o BatchMode=yes -o ConnectTimeout=5 "${SSH_OPTS[@]}" "admin@$IP" true 2>&1)" \
      && { SSH_UP=1; break; }
    printf '%s %s\n' "$(date +%T)" "${SSH_ERR:-ssh failed with no message}" >>"$ART/ssh-wait.log"
    case "$SSH_ERR" in *"Permission denied"*) break ;; esac
  fi
  sleep 3
done
[ -n "$SSH_UP" ] || {
  echo "verify: $VM never ran an ssh command${SSH_ERR:+ (last error: $SSH_ERR)} — $RUNLOG" >&2
  exit 1; }
say "clone up at $IP"
if [ "$VNC" = true ]; then
  # vnc://:<password>@127.0.0.1:<port>, new at each start of the VM.
  VNC_URL="$(sed -nE 's#.*(vnc://:[^@]+@127\.0\.0\.1:[0-9]+).*#\1#p' "$RUNLOG" | tail -n 1)"
  [ -n "$VNC_URL" ] || { echo "verify: tart run printed no VNC URL ($RUNLOG)" >&2; exit 1; }
fi

# --- guest helpers (the driver's whole vocabulary) ------------------
PB="/Users/admin/peekaboo/bin/peekaboo"
CLICK="$SHARE/capsule-click"
PLACE="$SHARE/capsule-place"
WATCH="$SHARE/capsule-watch"
AXDUMP="/Users/admin/capsule-helpers/capsule-ax-dump"

q() { local a out=""; for a in "$@"; do out+="$(printf '%q' "$a") "; done; printf '%s' "$out"; }
# vm  — run an argv in the guest with host-side quoting preserved.
# vmsh — run a raw shell snippet in the guest (pipelines, redirection).
vm()   { guest_ssh "$(q "$@")"; }
vmsh() { guest_ssh "$1"; }
# Exit 255 means that ssh itself failed, so it is said and counted: a driver
# only sees a step that failed, and would report it as the app's. An ssh that
# failed before the login (UNSENT) has sent no command, so it is tried again,
# up to 3 times. After the login the guest may have run the command already;
# `resend` is for the ones that may run twice. fd 3 is the loop's stderr, since
# most callers silence or capture their own; the count is a file, since many
# callers are subshells. ssh's own words (-E) go to the same file.
# The `exit $?` keeps the guest's shell as the command's parent. Without it
# the shell execs the command, and ssh answers 255 for one that a signal
# killed too: a crashed app would read as a dropped connection.
exec 3>&2
SSH_DROPS="$ART/ssh-drops.log"
UNSENT='^ssh: connect to host |^Connection timed out during banner exchange|^kex_exchange_identification: '
guest_ssh() {
  local rc i cmd="${1//$'\n'/ }" words
  words="$(mktemp "$ART/ssh.XXXXXX")"
  for i in 1 2 3; do
    rc=0; : >"$words"
    ssh -E "$words" "${SSH_OPTS[@]}" "admin@$IP" "$1"$'\nexit $?' || rc=$?
    [ "$rc" = 255 ] || break
    { cat "$words"; printf '%s %s\n' "$(date +%T)" "$cmd"; } >>"$SSH_DROPS"
    say "lab: ssh to the clone dropped (exit 255): ${cmd:0:100}" >&3
    [ "$i" -lt 3 ] && grep -qE "$UNSENT" "$words" || break
    say "lab: it dropped before the login, so the command was not sent — trying again" >&3
  done
  rm -f "$words"
  return "$rc"
}
# resend <what> <command…> — run the command, and again while its connection
# drops (exit 255), up to 3 times, saying each. Any other exit status is the
# command's answer. Only for a command that may run twice, such as a copy: two
# of four perch runs died on the fixture copy with "scp: Connection closed"
# while another session's VM was up (t-hx78; cause unmeasured), and one run
# on the first command after the clone came up (t-spxj).
resend() {
  local what="$1" i rc; shift
  for i in 1 2 3; do
    rc=0; "$@" || rc=$?
    [ "$rc" = 255 ] || return "$rc"
    say "lab: the connection dropped on attempt $i/3 ($what)" >&3
    sleep 2
  done
  return "$rc"
}
vmput() { resend "copy $1 to the clone" scp -q "${SSH_OPTS[@]}" "$1" "admin@$IP:$2"; }
vmget() { resend "copy $1 from the clone" scp -q "${SSH_OPTS[@]}" "admin@$IP:$1" "$2"; }

# peekaboo only reads the grants, with a command that 3.9.4 and 4.11.1 both take:
# which one runs is up to the image. Without PEEKABOO_NO_REMOTE, 3.9.4 starts
# `peekaboo daemon`, which keeps running for 300 s after the last command and can
# take 1-2.6 of the clone's 4 cores meanwhile (docs/design.md §The peekaboo daemon).
pb()    { vm env PEEKABOO_NO_REMOTE=1 "$PB" "$@"; }
click() { vm "$CLICK" "$1" "$2" "${3:-middle}"; }

# keys <word>|--return|--escape — type into the app in front, with capsule-click.
# An error is the lab's, not the app's: it is said, with its output in
# $ART/keys.err, so that the step that fails next is not read as the app's failure.
keys() {
  local how=(type "$1")
  case "$1" in --return) how=(key 36) ;; --escape) how=(key 53) ;; esac
  vm "$CLICK" "${how[@]}" 2>>"$ART/keys.err" \
    || say "lab: capsule-click ${how[*]} failed (see $ART/keys.err)"
}

# press <key>… — one after the other on the VM's own keyboard, for a profile
# with `vnc = true`: nothing in the guest has to post them. The names are
# vncdo's: g, bsp, esc, enter, shift-space; `alt` is Command and `meta` is
# Option. A failure is the lab's: it is said, and the caller gives the verdict.
press() {
  local k actions=() pass="${VNC_URL#vnc://:}" rc=0
  # Not vncdo's `key`, which releases a key in the instant that it presses it.
  for k in "$@"; do actions+=(keydown "$k" keyup "$k"); done
  "$VNCDO" --delay 120 --timeout 60 -s "127.0.0.1::${VNC_URL##*:}" -p "${pass%%@*}" "${actions[@]}" \
    2>>"$ART/vnc.err" || rc=$?
  [ "$rc" = 0 ] || say "lab: vncdo ${actions[*]} failed (exit $rc; see $ART/vnc.err)" >&2
  return "$rc"
}
# screen <artifact-name> — the whole screen, in $ART/<name>.png. Taken in the
# guest: a picture from the VNC server can be minutes old (docs/design.md §Keys
# over VNC). The first one can raise the alert of answer_capture_alert.
screen() { vm /usr/sbin/screencapture -x "/tmp/$1.png" && vmget "/tmp/$1.png" "$ART/$1.png"; }
pixels() { "$VNC_PYTHON" helpers/pixels.py "$@"; }

# Launch the bundle as a direct child of the SSH session — never via
# `open`. Launch Services would re-parent it to launchd and it would
# lose the sshd-keygen-wrapper TCC responsibility that carries the baked
# Accessibility grant (measured 2026-12-13: the same ad-hoc Wand.app
# that taps as an SSH child got `tapCreate failed` through `open`).
#
# launch_app [<arg>…] — the arguments go to the app. Its stdin is the
# profile's `launch-stdin`, a file in the guest HOME (what an app that
# shows its input needs; the fixture is the usual one), else /dev/null.
launch_app() {
  local env_kv=() e envq="" argq="" stdinq="/dev/null"
  [ $# -gt 0 ] && argq="$(q "$@")"
  [ -n "$LAUNCH_STDIN" ] && stdinq="\"\$HOME\"/$(q "$LAUNCH_STDIN")"
  while IFS= read -r e; do [ -n "$e" ] && env_kv+=("$e"); done < <(pfa '.["launch-env"]')
  # No `env` prefix at all when the profile declares no launch-env: an
  # empty array would otherwise quote to `env ''` and die rc=127 trying
  # to exec an empty command name (t-gsen).
  [ "${#env_kv[@]}" -gt 0 ] && envq="env $(q "${env_kv[@]}")"
  vmsh "cd '$SHARE' && nohup $envq '$GUEST_APP/Contents/MacOS/$EXE' $argq \
        >/tmp/capsule-app.log 2>&1 <$stdinq & echo started"
}

# Poll instead of sleeping: boot/render timing is the one thing that is
# NOT deterministic in a fresh clone.
# poll <tries> <command…> — run it once a second until it succeeds.
poll() {
  local tries="$1"; shift
  for _ in $(seq 1 "$tries"); do
    "$@" && return 0
    sleep 1
  done
  return 1
}
wait_proc() { poll "${2:-20}" vm pgrep -f "$1" >/dev/null 2>&1; } # <pattern> [tries]

app_log() { vm cat /tmp/capsule-app.log 2>/dev/null || true; }
# count_log <pattern> — how many lines of the app log match, 0 for none. The
# log it counted in stays in $ART/app.log.
count_log() {
  app_log >"$ART/app.log"
  grep -c -- "$1" "$ART/app.log" || true
}
logged() { [ "$(count_log "$1")" = "$2" ]; } # <pattern> <n>

# cpu_of <pid> <seconds> [<n>] — the CPU time that a process in the guest takes,
# in % of one core: over <seconds>, <n> times in a row (1), a line each. The
# guest expands <pid>, so '$(pgrep -x Name)' is one too. Divided by the time
# that passed, since a loaded host stretches a sleep. Exit 1 when the process
# does not run.
cpu_of() {
  vmsh "perl -MTime::HiRes=time,sleep -e $(q '
    sub cpu { my ($m, $s) = split /:/, `ps -o time= -p "$ARGV[0]" 2>/dev/null`; defined $s or exit 1; 60 * $m + $s }
    my ($t, $c) = (time, cpu());
    for (1 .. $ARGV[2]) {
      sleep $ARGV[1]; my ($u, $d) = (time, cpu());
      printf "%.1f\n", 100 * ($d - $c) / ($u - $t); ($t, $c) = ($u, $d);
    }') \"$1\" $2 ${3:-1}"
}

# window_server — after each FAIL, say whether the clone's WindowServer spins.
# While it does, a window that the app drew can be missing on the screen, and
# the FAIL reads like the app's (docs/design.md §A WindowServer that spins). The
# verdict stays FAIL: the app can be at fault too.
#
# It spins when none of three readings in a row is under WS_SPINS. One reading
# does not tell: a healthy clone reached 101% over 2 s, and 53% three times in a
# row.
#
# On stderr and with a file for the count, since `fail` also runs in subshells;
# with its own stdin, since ssh would read the caller's.
WS_SPINS=80   # % of a core
WS_LOG="$ART/window-server.log"
ws_spins() { # <percent>…
  local c
  for c in "$@"; do [ "${c%.*}" -ge "$WS_SPINS" ] || return 1; done
}
window_server() {
  local cpu
  cpu="$(cpu_of '$(pgrep -x WindowServer)' 2 3 </dev/null)" || {
    say "lab: could not read the CPU of the clone's WindowServer (exit $?)" >&2; return 0; }
  cpu="${cpu//$'\n'/ }"
  # shellcheck disable=SC2086  # three words
  if ws_spins $cpu; then
    echo "$(date +%T) $cpu spins" >>"$WS_LOG"
    say "lab: the clone's WindowServer spins (${cpu// /, }% of a core, 2 s each), so windows may be missing on its screen — suspect the clone before $NAME" >&2
  else
    echo "$(date +%T) $cpu" >>"$WS_LOG"
    say "lab: the clone's WindowServer does not spin (${cpu// /, }% of a core, 2 s each)" >&2
  fi
}

# front_app — the frontmost app's name, or empty. macOS 26 answers
# `"LSDisplayName"="Finder"`, and macOS 27 `"Finder" ASN:0x0-0x11011: (in front)`
# with more lines after it.
front_app() {
  vmsh 'lsappinfo info -only name "$(lsappinfo front)"' 2>/dev/null \
    | sed -nE 's/^"LSDisplayName"="(.*)"$/\1/p; s/^"(.*)" ASN:.*/\1/p'
}
in_front() { [ "$(front_app)" = "$1" ]; } # <name>

# AX tier — capsule-ax-dump (helpers/ax-dump.swift, baked into the image) walks
# the raw AXUIElement tree and sees AppKit and SwiftUI content, non-activating
# NSPanels included. Drivers assert on the .txt; text attributes are printed
# quoted, so `grep '"Alpha"'` matches exactly the fixture's label.
ax_dump() { # ax_dump <app> <artifact-name> -> $ART/<name>.txt
  vm "$AXDUMP" "$1" >"$ART/$2.txt" 2>"$ART/$2.err" || return 1
  [ -s "$ART/$2.txt" ]
}

# ax_frames <ax-listing> <grep-arg…> — "x y w h" of each element whose line
# matches. The walker prints whole points, negative left of the screen or
# above it, and NaN for an element that has had no layout pass yet: that one
# is skipped.
ax_frames() {
  grep "${@:2}" "$1" | sed -nE 's/.* at \((-?[0-9]+),(-?[0-9]+)\) ([0-9]+)x([0-9]+)$/\1 \2 \3 \4/p'
}
# ax_frame, ax_centre — the first of them, and its centre "x y"; exit 1 when
# no element that matches has a frame.
ax_frame() { ax_frames "$@" | sed -n 1p | grep .; }
ax_centre() {
  local x y w h
  read -r x y w h < <(ax_frame "$@") || return 1
  echo "$((x + w / 2)) $((y + h / 2))"
}

# Screenshot tier — a BONUS, never the gate: Screen Recording
# re-confirms ~monthly on Tahoe, Accessibility is forever.
#
# A fresh clone answers AX ~25 s before it composites a desktop, and an
# idle framebuffer keeps serving the BOOT SPLASH to a capture that
# otherwise looks successful. In captures of 1024x768 px (2026-12-23) the
# splash is 22 KB and a desktop over 150 KB. A full-screen near-black overlay,
# facet's grid or rail, is 29 KB, so the floor sits between the splash and
# that. Retry until the frame is a composited one; a still-uncomposited frame
# costs a bonus artifact, never a false PASS.
SNAP_MIN_BYTES=25000
snap() { # snap <artifact-name>
  [ "$TIER" = "screenshot" ] || { say "snap $1 skipped (verify-tier=$TIER)"; return 0; }
  local size=0
  for _ in $(seq 1 12); do
    screen "$1" 2>/dev/null || return 1
    size="$(stat -f%z "$ART/$1.png" 2>/dev/null || echo 0)"
    [ "$size" -ge "$SNAP_MIN_BYTES" ] && return 0
    sleep 3
  done
  say "snap $1: framebuffer still uncomposited (${size}B) — keeping it anyway"
  [ "$size" -gt 0 ]
}

# --- composed helpers (the steps every driver shares) ----------------
# launch_and_wait <pgrep-pattern> <label> [<ready-ERE> [<arg>…]] — launch
# the profile's bundle with <arg>… and wait for its process; with
# <ready-ERE>, also wait up to READY_SECS for the app-log line that says
# the app can be driven, and say how long it took. On a miss the app log
# is kept and the run fails as "<label> did not start" / "… never logged …".
#
# Wait on the app's own line, never on a count of retries: in fresh
# clones the first exec of the same ad-hoc bundle took 6, 20 and ~49 s
# to perch's "controller: started" (most of it before perch's first log
# line), and 26-39 s to facet's first refresh; a 10-try summon loop sized
# for the fast case missed facet's rail (t-67hz, t-hx78).
READY_SECS=150
launch_and_wait() {
  local t0=$SECONDS
  launch_app "${@:4}" >/dev/null
  wait_proc "$1" || {
    app_log >"$ART/app.log"
    fail "$2 did not start (see $ART/app.log)"
    return 1
  }
  [ -n "${3:-}" ] || return 0
  while [ $((SECONDS - t0)) -lt "$READY_SECS" ]; do
    vm grep -q -E -- "$3" /tmp/capsule-app.log 2>/dev/null && {
      say "$2 ready $((SECONDS - t0)) s after launch ('$3')"
      return 0
    }
    sleep 1
  done
  app_log >"$ART/app.log"
  fail "$2 never logged '$3' within $READY_SECS s of its launch (see $ART/app.log)"
  return 1
}

# ax_wait <app> <artifact-name> <tries> [!] <grep-arg…> — poll ax_dump
# every 2 s until $ART/<name>.txt satisfies `grep -q <grep-arg…>`
# (a leading `!` waits for the pattern to be ABSENT instead). The last
# dump stays in $ART either way, so a failing driver can point at it.
ax_wait() {
  local app="$1" name="$2" tries="$3" want=0 hit; shift 3
  [ "${1:-}" = "!" ] && { want=1; shift; }
  for _ in $(seq 1 "$tries"); do
    sleep 2
    ax_dump "$app" "$name" || continue
    hit=1
    grep -q "$@" "$ART/$name.txt" && hit=0
    [ "$hit" = "$want" ] && return 0
  done
  return 1
}

# summon_until "<arg>…" <artifact-name> <tries> <grep-arg…> — run the app's
# binary once more as its command-line client, look at the app's AX tree once
# (ax_wait), and repeat until the tree matches. For a command that may be sent
# twice, like facet's `view --open`: the client posts over the DNC and exits 0
# whether or not a server heard it. A post from before the server's observer
# is lost without a word, and a loaded host makes that window wide (2026-08-11).
summon_until() {
  local args="$1" name="$2" tries="$3"; shift 3
  for _ in $(seq 1 "$tries"); do
    vmsh "'$GUEST_APP/Contents/MacOS/$EXE' $args"
    ax_wait "$EXE" "$name" 1 "$@" && return 0
  done
  return 1
}

# assert_labels [-i] <file> <what> <pattern…> — every pattern must match
# a line of <file> (grep BRE; `-i` for case-insensitive); the ones that
# do not are named together in one fail. Asserting ALL fixture labels,
# not just the poll sentinel, is what separates "the app loaded OUR
# config" from "the app loaded some config".
assert_labels() {
  local ci=""
  [ "$1" = "-i" ] && { ci=-i; shift; }
  local file="$1" what="$2" p missing=(); shift 2
  for p in "$@"; do
    grep -q ${ci:+"$ci"} -- "$p" "$file" || missing+=("$p")
  done
  [ "${#missing[@]}" -eq 0 ] || fail "$what: ${missing[*]} (see $file)"
}

# snap_bonus <artifact-name> — the screenshot as a BONUS: report either
# outcome, never fail the run over it (see snap).
snap_bonus() {
  snap "$1" && say "captured $ART/$1.png" \
            || say "screenshot unavailable (bonus tier — not a failure)"
}

# reconfig <reload-ERE> — the app's config becomes stdin, by a rename as in an
# editor's atomic save, and the app logs one more line that matches.
reconfig() {
  local ere; ere="$(q "$1")"
  vmsh "log=/tmp/capsule-app.log; n=\$(grep -c -E -- $ere \$log)
        cat >/tmp/next-config && mv /tmp/next-config \"\$HOME\"/$(q "$FIXTURE_DEST") || exit 2
        for i in \$(seq 100); do [ \$(grep -c -E -- $ere \$log) -gt \$n ] && exit 0; sleep 0.1; done
        exit 1" || fail "$NAME did not log '$1' within 10 s of a config save"
}

# open_calculator — Calculator in front with its window up, and its AX tree in
# $ART/calc-ax.txt. It is on every macOS, has one window of a fixed size and
# asks nothing, so it is what the drivers hug, label and click.
open_calculator() {
  vmsh 'open -a Calculator' || { fail "lab: could not open Calculator"; return 1; }
  ax_wait Calculator calc-ax 10 '^AXWindow' \
    || { fail "lab: Calculator never showed a window (see $ART/calc-ax.txt, $ART/calc-ax.err)"; return 1; }
  poll 20 in_front Calculator || { fail "lab: Calculator never came to the front"; return 1; }
}

# backdrop <x> <y> <w> <h> — an empty TextEdit window with that frame: a flat
# white surface under what the app draws, and a window with an AX target.
backdrop() {
  vmsh ': >/tmp/backdrop.txt; open -a TextEdit /tmp/backdrop.txt'
  ax_wait TextEdit backdrop-ax 20 '^AXWindow' || { fail "lab: TextEdit never showed a window"; return 1; }
  vm "$PLACE" TextEdit "$1" "$2" "$3" "$4" >"$ART/backdrop.out" 2>&1
  ax_wait TextEdit backdrop-ax 5 "^AXWindow.* at ($1,$2) $3x$4\$" \
    || fail "lab: TextEdit's window is not at $* (see $ART/backdrop-ax.txt, $ART/backdrop.out)"
}

# answer_capture_alert — after the first capture of a clone, answer the alert in
# which macOS asks about it, if there is one. The alert takes the front and covers
# the middle of the screen, 1-20 s after the capture; at a load average of 135 on
# the host it came after more than 73 s, once the driver had gone on without it,
# and it took the front from Calculator (2026-12-23). One click on Allow answers
# it for the rest of the clone's life (docs/design.md §Pixels and motion as a
# gate).
#
# Whether macOS asks is decided at the capture, before the alert is up, and
# replayd writes that down. It asks for a client that it has no record of, and for
# the ssh context once the image is 30 days old (docs/design.md §The record of the
# capture alert). So the loop reads the record, and waits only for an alert that
# is due.
CAPTURE_RECORD='Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist'
# capture_not_asked — a client has captured since the clone booted, and macOS has
# asked about none. Exit 1 also when there is no capture yet, or no record that
# can be read: the caller then goes on looking for the alert.
capture_not_asked() {
  vmsh "date -u -r \$(sysctl -n kern.boottime | sed -E 's/.* sec = ([0-9]+),.*/\1/') '+%F %T'
        plutil -p \"\$HOME/$CAPTURE_RECORD\"" >"$ART/capture-record.txt" 2>&1 || return 1
  awk 'NR == 1 {boot = $0}
       /ApprovalLastUsed"/    && $3 " " $4 >= boot {used = 1}
       /ApprovalLastAlerted"/ && $3 " " $4 >= boot {asked = 1}
       END {exit !(used && !asked)}' "$ART/capture-record.txt"
}
answer_capture_alert() {
  local x y up=""
  for _ in $(seq 1 45); do
    ax_wait UserNotificationCenter capture-alert 1 'title="Allow"' && { up=1; break; }
    ! capture_not_asked || return 0
  done
  [ -n "$up" ] || {
    say "lab: no capture alert within 90 s of the first capture (see $ART/capture-record.txt)"
    return 0
  }
  read -r x y < <(ax_centre "$ART/capture-alert.txt" 'title="Allow"')
  click "$x" "$y" left
  ax_wait UserNotificationCenter capture-alert-gone 5 ! 'title="Allow"' \
    || { fail "lab: the capture alert is still up after a click on Allow (see $ART/capture-alert-gone.txt)"; return 1; }
}

# film <name> <x,y,w,h> <guest-snippet> [box=<x,y,w,h>] <mark>+<ms>… — record
# that region of the screen while the snippet runs in the guest, and keep in $ART
# the frame that was on screen <ms> after each mark (`capsule-watch film`). Marks are
# lines `<epoch seconds> <mark>` on the snippet's stdout: "$CLICK" drag prints
# down, turn, hold and up, and `mark <name>` prints any other. A later
# animation of the same film therefore needs a mark of its own name.
# A film ends after its last pick, and with a box not before the box is bare
# (helpers/window-watch.swift). The limit of 60 s is for a starved guest: 15 s
# were once too short for a single stroke.
film() {
  local name="$1" region="$2" snippet="$3"; shift 3
  vmsh "mkdir -p /tmp/film; cd /tmp/film; : >$name.marks; CLICK=$(q "$CLICK")
        mark() { perl -MTime::HiRes=time -e 'printf \"%.3f %s\\n\", time, shift' \"\$1\"; }
        $(q "$WATCH") film 60 $region $name $name.marks $* >$name.log 2>&1 & w=\$!
        while kill -0 \$w 2>/dev/null && ! grep -q ready $name.log; do sleep 0.05; done
        { $snippet
        } >>$name.marks 2>$name.err
        wait \$w; rc=\$?; cat $name.log $name.err; exit \$rc" >"$ART/$name.film" 2>&1 \
    && vmget "/tmp/film/$name-*.png" "$ART/" \
    || fail "$name: no film (see $ART/$name.film)"
}

# film_setup — before the first `film`: the recorder on the share, and the
# capture alert answered.
film_setup() {
  stage_helper window-watch.swift capsule-watch || { fail "no capsule-watch"; return 1; }
  film first-capture 0,0,8,8 'mark start' start+0 && answer_capture_alert
}

# --- 5. the lab is bare, and the clone is human-zero ------------------
# Assert user activity for the whole run: a just-booted guest keeps the
# BOOT SPLASH on its framebuffer until something wakes the display, even
# though the session behind it already answers AX. `caffeinate -u` is
# what moved it (measured 2026-08-03); the recipe's pmset keeps it there.
resend "keep the display awake" \
  vmsh 'nohup caffeinate -u -t 1800 >/dev/null 2>&1 </dev/null & echo awake' >/dev/null \
  || { fail "lab: could not start caffeinate in the clone (exit $?)"; exit 1; }

# An app can pass on one macOS and fail on another, and a name of an image does
# not prove what is in it, so the clone says it.
resend "read the clone's macOS" vm sw_vers >>"$ART/guest.txt" \
  || { fail "lab: could not read the clone's macOS (exit $?)"; exit 1; }
GUEST="macOS $(awk '/^ProductVersion:/ {print $2}' "$ART/guest.txt") ($BASE)"
say "the clone runs $GUEST"

# A bare desktop: the login reopened nothing but Finder, and the System
# Settings app does not run (its windows go with its process). loginwindow
# reopens every app of its persistent-apps (TAL) list once per login,
# 1-25 s after the clone's first ssh answered (later on a loaded host).
# An image baked before provision/40-tidy.sh listed System Settings, so
# every clone reopened it and it took the front from whatever the driver
# had opened; the pkill that stood here ran before that pass and killed
# nothing (t-sqky, docs/design.md "A fresh clone's login"). So the loop
# waits for the pass, refuses an image whose login reopens any other app,
# and checks System Settings again after the drive.
# `--last boot`, never a time window: a clone carries its base's unified
# log, and `--last 10m` within 10 min of 40-tidy.sh's boot returned that
# boot's pass with its "Launching:" line as if it were this login's.
#
# A read takes about 1 s, but on a loaded host one took over 8 minutes
# (2026-12-22). So the guest cuts a read off after LOG_READ_SECS, and the
# loop gives up on the pass after LOGIN_SECS.
LOG_READ_SECS=60
LOGIN_SECS=600
tal_log() {
  vmsh "sudo -n /usr/bin/perl -e 'alarm shift; exec @ARGV' $LOG_READ_SECS \
        /usr/bin/log show --last boot --style compact --predicate 'subsystem == \"com.apple.loginwindow.logging\" AND category == \"TAL\"'" 2>/dev/null
}
# login_pass — read the log into TAL until the login's pass is in it. READS
# notes the exit status of each read: 142 is one that was cut off. Such a read
# does not count, since it can lack the "Launching:" lines after the pass.
TAL="" READS=""
login_pass() {
  local rc
  while :; do
    rc=0; TAL="$(tal_log)" || rc=$?
    READS+=" $rc"
    [ "$rc" = 0 ] && grep -q 'previouslyRunningApps count:' <<<"$TAL" && return 0
    [ $((SECONDS - LAB_T0)) -lt "$LOGIN_SECS" ] || return 1
    sleep 2
  done
}
# settings_procs <when> — fail, keeping the process list, if the System
# Settings app runs. Only the app: launchd also starts the bundle's
# systemsettingsagent at every login (RunAtLoad). The agent neither takes
# the front nor opens the app, and a match on the whole bundle failed any
# clone checked while it was still up (t-rb0e).
settings_procs() {
  local ps
  ps="$(vmsh 'ps -axo pid=,lstart=,command= | grep "System Settings.app/Contents/MacOS/" | grep -v grep' 2>/dev/null || true)"
  [ -z "$ps" ] && return 0
  printf '%s\n' "$ps" >"$ART/settings-$1.txt"
  fail "lab: System Settings runs $1 the drive (see $ART/settings-$1.txt)"
}
LAB_T0=$SECONDS
# Read again after 5 s: the pass logs its "Launching:" lines 50 ms after its
# first line.
{ login_pass && sleep 5 && login_pass; } || {
  fail "lab: no persistent-apps pass of the login within $LOGIN_SECS s — loginwindow's TAL log lines changed, or the login never finished (exit status of each read of the log; 142 = cut off after $LOG_READ_SECS s, 255 = ssh dropped:$READS)"
  exit 1; }
printf '%s\n' "$TAL" >"$ART/login-reopen.log"
REOPENED="$(sed -n 's/.*persistentAppPreLaunch\] | *Launching:\(.*\.app\), hiddenFlag:.*/\1/p' <<<"$TAL" \
              | grep -v '/Finder\.app$' | tr '\n' ' ' || true)"
[ -z "$REOPENED" ] || fail "lab: the clone's login reopened $REOPENED— $BASE was not tidied; run provision/40-tidy.sh on it (see $ART/login-reopen.log)"
settings_procs before
FRONT="$(vmsh 'lsappinfo info -only bundleid "$(lsappinfo front)"' 2>/dev/null | sed -n 's/.*="\(.*\)"/\1/p' || true)"
say "lab bare $((SECONDS - LAB_T0)) s after ssh — login reopened nothing but Finder; frontmost: ${FRONT:-none}"

# granted <permission> — the clone's own report says so. A miss keeps the rows
# of the TCC database beside the report, because on a loaded host a clone of a
# good base missed the Accessibility grant once (t-4wks; cause unmeasured).
# Without a "local runtime" part, peekaboo or the ssh failed, and nothing is
# known about the grant.
granted() {
  local report; report="$(sed -n '/local runtime/,$p' "$ART/permissions.txt")"
  grep -q "$1 (Required): Granted" <<<"$report" && return 0
  vmsh 'sudo -n sqlite3 -readonly "/Library/Application Support/com.apple.TCC/TCC.db" \
        "select service, client, auth_value, auth_reason, datetime(last_modified, \"unixepoch\") from access"' \
    >"$ART/tcc.txt" 2>&1 || true
  if [ -n "$report" ]; then
    fail "fresh clone lacks the baked $1 grant${2:+ ($2)} (see $ART/permissions.txt, $ART/tcc.txt)"
  else
    fail "lab: peekaboo did not report the clone's grants (exit $PERMS_RC; see $ART/permissions.txt, $ART/tcc.txt)"
  fi
}
PERMS_RC=0
resend "read the grants" pb permissions status --all-sources >"$ART/permissions.txt" 2>&1 || PERMS_RC=$?
granted Accessibility
[ "$TIER" != "screenshot" ] || granted "Screen Recording" "re-bake: it expires ~monthly"
say "clone is consented (no prompts) — driving profile '$NAME'"
if [ "$VNC" = true ]; then
  # A guest that stalls between a key's down and its up repeats the key.
  vmsh 'hidutil property --set "{\"HIDInitialKeyRepeat\":100000000000,\"HIDKeyRepeat\":100000000000}"' >/dev/null \
    || { fail "lab: the clone's key repeat could not be turned off"; exit 1; }
fi

# Per-app fixture: config lives in the guest HOME, not on the :ro share.
if [ -n "$FIXTURE" ] && [ -n "$FIXTURE_DEST" ]; then
  { resend "make the fixture's folder" vm mkdir -p "$(dirname "$FIXTURE_DEST")" \
      && vmput "$FIXTURE" "$FIXTURE_DEST"; } \
    || { fail "lab: the fixture did not reach the clone (exit $?)"; exit 1; }
  say "fixture -> ~/$FIXTURE_DEST"
fi

# --- 6. drive + verdict ---------------------------------------------
# shellcheck source=/dev/null
source "$DRIVER"
command -v drive >/dev/null || { echo "verify: $DRIVER defines no drive()" >&2; exit 2; }

drive || VERDICT=1
settings_procs after || true

DECIDED=1
if [ "$VERDICT" != "0" ]; then
  say "FAIL — $NAME @ $WHAT on $GUEST (artifacts: $ART/)" >&2
  DROPS="$(grep -c '^[0-9:]* ' "$SSH_DROPS" 2>/dev/null || true)"
  [ "${DROPS:-0}" = 0 ] \
    || say "lab: ssh to the clone dropped $DROPS time(s) in this run ($SSH_DROPS) — suspect the clone before $NAME" >&2
  SPINS="$(grep -c ' spins$' "$WS_LOG" 2>/dev/null || true)"
  [ "${SPINS:-0}" = 0 ] \
    || say "lab: the clone's WindowServer was spinning at $SPINS FAIL(s) in this run ($WS_LOG) — suspect the clone before $NAME" >&2
elif [ -n "$PATCH" ]; then
  # Without the word PASS: this says nothing about the product.
  say "PATCHED BUILD, not the product: the gate is green — $NAME @ $WHAT on $GUEST (artifacts: $ART/)"
else
  say "PASS — $NAME @ $WHAT verified in a fresh clone, $GUEST (artifacts: $ART/)"
fi
exit "$VERDICT"
