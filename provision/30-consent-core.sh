#!/usr/bin/env bash
# provision/30-consent-core.sh — bake the ssh-context TCC grants into a
# freshly packer-built image, human-zero, zero host windows.
#
#   usage: 30-consent-core.sh <image-name> <ssh-private-key>
#
# What it grants (and why this is the core, gate-proven 2026-08-03):
#   /usr/libexec/sshd-keygen-wrapper is macOS's TCC responsible process
#   for everything run over SSH. Granting it Accessibility + Screen
#   Recording arms EVERY tool started as a child of the SSH session
#   (peekaboo, capsule-click) in one move. The app under test is covered
#   by the same Accessibility grant, even when it is signed ad-hoc. No step
#   grants an app on its own (docs/design.md §An app the loop launches
#   needs no signing identity).
#
# Mechanism: the VM runs with Virtualization.framework's VNC server
# (`tart run --vnc-experimental`, no host window) and vncdotool drives
# the consent UI. Each step waits for a pixel of the surface that it needs,
# and the grant itself is read over SSH via `peekaboo permissions status`.
# A failed attempt leaves a screenshot in artifacts/ and starts over.
#
# Coordinates are pixels of the screen, in the FRESH-IMAGE state (consent
# lists empty except what this script registers). The display is pinned to
# 1024x768 px at 1x, so a pixel is a point. macOS moves these panes: a new
# major version needs its own `ask_<version>` below.
set -euo pipefail
cd "$(dirname "$0")/.."
. provision/boot.sh

IMG="${1:?usage: 30-consent-core.sh <image-name> <ssh-private-key>}"
KEY="${2:?usage: 30-consent-core.sh <image-name> <ssh-private-key>}"

export TART_NO_AUTO_PRUNE=1

# vncdotool lives in its own venv by default (it is a pip-only tool and
# has no business on the host PATH); CAPSULE_VNCDO overrides.
VNCDO="${CAPSULE_VNCDO:-$(command -v vncdo || true)}"
[ -n "$VNCDO" ] || VNCDO="$HOME/.tart/capsule-venv/bin/vncdo"
[ -x "$VNCDO" ] || {
  echo "consent: vncdotool not found — python3 -m venv ~/.tart/capsule-venv &&" >&2
  echo "         ~/.tart/capsule-venv/bin/pip install vncdotool pillow" >&2
  echo "         (or export CAPSULE_VNCDO=/path/to/vncdo)" >&2
  exit 3
}

mkdir -p artifacts

# Every capsule coordinate assumes this display. `--display` ALONE IS NOT
# ENOUGH: display-refit lets the guest resize itself to the viewer (observed
# 2026-08-03 — `tart get` reported 1024x768 while the VNC framebuffer served
# 1280px wide). Nor is a size without `px`: its scale is the one of the
# host's main screen (docs/design.md §The display). The image keeps the
# setting, and so does every clone of it.
tart set "$IMG" --display 1024x768px --no-display-refit

# --no-clipboard: fill_path reads a field through the guest's clipboard, which tart
# joins with the one of the host in a guest that runs its agent.
start_vm "$IMG" "$KEY" --vnc-experimental --no-clipboard
PROBE="$(mktemp -d -t capsule-consent)/probe.png"
# vnc://:<password>@127.0.0.1:<port>, new at each start of the VM.
VNC_URL="$(grep -oE 'vnc://:[^@]+@127\.0\.0\.1:[0-9]+' "$RUNLOG" | head -1 || true)"
[ -n "$VNC_URL" ] || { echo "consent: no VNC URL from tart run: $(tail -n 3 "$RUNLOG")" >&2; exit 1; }
VNC_PASS="${VNC_URL#vnc://:}"; VNC_PASS="${VNC_PASS%%@*}"
VNC_PORT="${VNC_URL##*:}"

GUEST_OS="$(sshvm sw_vers -productVersion)"
echo "consent: $IMG runs macOS $GUEST_OS"

# Input goes through the VNC server of tart, and so do the pictures of a macOS 26
# guest. That server misreads the framebuffer of a macOS 27 guest (docs/design.md
# §The consent panes of macOS 27), so those come from the guest's Screen Sharing,
# which the vanilla images turn on. On macOS 26 it cost keys: with pictures from
# it, `admin` reached the password sheet with four characters.
# `--delay` precedes -s/-p, as some versions of vncdotool want it. The timeout is
# for a call that would never return.
vncc() { "$VNCDO" --delay 120 --timeout 60 -s "127.0.0.1::${VNC_PORT}" -p "$VNC_PASS" "$@" 2>/dev/null; }
# shot <png> — a picture of the screen. A connection to Screen Sharing soon after
# the last one is sometimes refused, or closed with no picture.
shot() {
  rm -f "$1"
  for _ in 1 2 3 4 5; do
    case "$GUEST_OS" in
      26.*) vncc capture "$1" || true ;;
      *) "$VNCDO" --timeout 30 -s "$IP::5900" -u admin -p admin capture "$1" >/dev/null 2>&1 || true ;;
    esac
    [ -s "$1" ] && return 0
    sleep 2
  done
  return 1
}
snap() { shot "artifacts/consent-$1.png" || true; }

# Wait for the pinned display. A click on any other size lands on the
# wallpaper and hides every window (the click-wallpaper-to-show-desktop
# trap). The width is not stable from the first frame: an early-boot capture
# can report 1280px and only settle to the pinned geometry seconds later
# (observed 2026-08-03), so probe until it settles rather than aborting
# on the first sample. A width that NEVER settles means that the pin does
# not hold, and must still abort.
FB_W=""
for _ in $(seq 1 20); do
  shot "$PROBE" || true
  FB_W="$(sips -g pixelWidth "$PROBE" 2>/dev/null | awk '/pixelWidth/{print $2}')"
  [ "$FB_W" = 1024 ] && break
  echo "consent: display ${FB_W:-?}px — waiting for the pinned 1024x768 geometry"
  sleep 3
done
[ "$FB_W" = 1024 ] || {
  echo "consent: display ${FB_W:-of unknown width}px, not the pinned 1024px — aborting" >&2; exit 1; }

# Fixed sleeps cannot drive these panes: they draw their rows and sheets
# SECONDS after the click that opens them, and the base image restores a
# Terminal window at login, which can sit ON TOP of System Settings (a click
# then lands in the shell, and "admin" is typed at the prompt). So each click
# waits for a pixel that only the surface under it has.
PYBIN="$(dirname "$VNCDO")/python3"
[ -x "$PYBIN" ] || PYBIN="python3"
# is_px <x> <y> <white|dark|blue|red> — asks the last picture.
is_px() {
  "$PYBIN" - "$PROBE" "$@" 2>/dev/null <<'PY'
import sys
from PIL import Image
path, x, y, want = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
r, g, b = Image.open(path).convert("RGB").getpixel((x, y))
sys.exit(not {
    "white": min(r, g, b) > 225,
    "dark": max(r, g, b) < 120,
    "blue": b > 200 and r < 120,
    "red": r > 170 and max(g, b) < 110,
}[want])
PY
}
# wait_px <x> <y> <colour> — a picture takes about 8 s.
wait_px() {
  for _ in 1 2 3 4 5; do
    shot "$PROBE" && is_px "$@" && return 0
    sleep 1
  done
  echo "consent: no $3 pixel at $1,$2" >&2
  return 1
}

pb="/Users/admin/peekaboo/bin/peekaboo"
granted() { # granted <Accessibility|Screen Recording>
  sshvm "$pb permissions status --all-sources" 2>/dev/null \
    | awk '/local runtime/{f=1} f' | grep -q "$1 (Required): Granted"
}

# aim <x> <y> — put the pointer there, and read in the guest that it is there. With
# a macOS 27 guest, tart's server can drop a move or scale it for 1280x720, until
# a picture is taken from it (docs/design.md §The consent panes of macOS 27).
aim() {
  local at
  for _ in 1 2 3 4 5; do
    vncc move "$1" "$2"
    at="$(sshvm "osascript -l JavaScript -e 'ObjC.import(\"AppKit\");
      const p = \$.NSEvent.mouseLocation;
      Math.round(p.x) + \" \" + Math.round(768 - p.y)'")"
    [ "$at" = "$1 $2" ] && return 0
    echo "consent: the pointer is at $at, not at $1 $2"
    vncc capture "$PROBE"
    sleep 1
  done
  return 1
}
click_at() { aim "$1" "$2" && vncc move "$1" "$2" pause 0.3 click 1; }

# open_pane <anchor> — a new System Settings on that pane of Privacy &
# Security, in front and drawn: its title bar is white at 600,100. What an
# earlier attempt left open goes with the old one. A login can bring back a
# Terminal, or a Finder window that is as white; a Finder that was killed comes
# back without it. Soon after a login, `open` can fail with -600.
open_pane() {
  sshvm "pkill -x Terminal; pkill -x Finder; pkill -f 'System Settings.app/Contents'; sleep 2
         for _ in 1 2 3 4 5 6 7 8 9 10; do
           open 'x-apple.systempreferences:com.apple.preference.security?$1' 2>/dev/null && break
           sleep 2
         done"
  wait_px 600 100 white
}
WRAPPER=/usr/libexec/sshd-keygen-wrapper
# fill_path — type the path in the "Go to" field, and read back what the field holds,
# until that is the path. The way back is the guest's clipboard, as nothing in the
# ssh context can read the field before the first grant. It starts empty, as it still
# holds the path of the grant before: a copy that did not happen must not read as it.
fill_path() {
  local held
  sshvm "pbcopy </dev/null" || return 1
  for _ in 1 2 3; do
    vncc key alt-a pause 0.3 type "$WRAPPER" pause 1.5 key alt-a pause 0.3 key alt-c pause 0.5
    held="$(sshvm pbpaste)"
    [ "$held" = "$WRAPPER" ] && return 0
    echo "consent: the path field holds '$held', not $WRAPPER"
  done
  return 1
}
# choose_wrapper — after the click on a "+": Go to the path in the file panel, take
# the suggestion, add it. The panel is wider than System Settings. A System
# Settings that has not had the password yet can ask for it before the panel.
choose_wrapper() {
  for _ in 1 2 3 4 5 6; do
    shot "$PROBE" || continue
    if is_px 920 300 white; then
      # `alt` is ⌘ for this server. With `super` the panel got a bare "g", and the
      # field opened only at the "/" of the path, under the letters that followed.
      vncc key alt-shift-g pause 3
      fill_path || return 1
      vncc key enter pause 2 key enter
      return
    fi
    # The point is on the blue button of both macOS. The sheet stays up for a
    # moment after the password, and a second one would go to the file panel.
    if is_px 420 482 blue; then vncc type admin pause 0.5 key enter; sleep 4; else sleep 1; fi
  done
  echo "consent: no file panel after the +" >&2
  return 1
}

# --- A. Accessibility ----------------------------------------------
# What stands between the pane and the password sheet, whose field has the
# focus. One row in the TCC database is the result on both: kTCCServiceAccessibility
# for sshd-keygen-wrapper.
#
# macOS 27 calls the pane "System & App Protection Override". Its "+" opens a
# menu, and a sheet then wants an OK on each of five warnings, in a list that
# no wheel event scrolled; the thumb of its scroller does.
ask_27() {
  click_at 406 257 && sleep 2 && click_at 454 286        # + ▸ Choose App…
  choose_wrapper || return 1
  wait_px 665 512 blue && click_at 360 506 || return 1   # Override System Protections
  wait_px 495 178 red || return 1
  click_at 708 377
  aim 773 395; vncc move 773 395 pause 0.3 mousedown 1 pause 0.3 move 773 430 pause 0.3 move 773 470 pause 0.3 mouseup 1
  sleep 1; click_at 708 416; click_at 708 500
  aim 773 470; vncc move 773 470 pause 0.3 mousedown 1 pause 0.3 move 773 520 pause 0.3 move 773 575 pause 0.3 mouseup 1
  sleep 1; click_at 708 459; click_at 708 532
  sleep 1; click_at 396 615                              # Allow System & App Protection Override
  wait_px 420 504 blue                                   # Unlock
}
# macOS 26 lists the client of the failed AX request below, with a switch. The
# request also raises an alert, exactly ON the row (x 283..741, y 155..333). Its
# "Open System Settings" button dismisses it; with no alert up, the same point
# is empty pane. The switch is near-white in BOTH states, so the wait is for
# the row's dark icon.
ask_26() {
  click_at 576 304; sleep 2
  wait_px 414 167 dark || return 1
  click_at 823 168; sleep 2
}
ASK="ask_${GUEST_OS%%.*}"
command -v "$ASK" >/dev/null || {
  echo "consent: no steps for the privacy panes of macOS $GUEST_OS" >&2; exit 1; }
for attempt in 1 2 3; do
  granted "Accessibility" && break
  sshvm "$pb see --app Finder --json >/dev/null 2>&1 || true"
  if open_pane Privacy_Accessibility && "$ASK"; then
    vncc type admin pause 0.5 key enter
    sleep 4
  fi
  granted "Accessibility" || snap "ax-attempt$attempt"
done
granted "Accessibility" || { echo "consent: no Accessibility grant (artifacts/consent-ax-attempt*.png)" >&2; exit 1; }
echo "consent: Accessibility granted (ssh context)"

# --- B. Screen Recording -------------------------------------------
# The switch of an app that the "+" adds is on. The Accessibility grant lets the AX
# walker say where the "+" is.
for attempt in 1 2 3; do
  granted "Screen Recording" && break
  open_pane Privacy_ScreenCapture || true
  read -r x y w h < <(sshvm '/Users/admin/capsule-helpers/capsule-ax-dump "System Settings"' \
    | sed -nE 's/.*AXButton desc="Add" at \(([0-9]+),([0-9]+)\) ([0-9]+)x([0-9]+)$/\1 \2 \3 \4/p' | head -1) \
    && click_at $((x + w / 2)) $((y + h / 2)) && choose_wrapper && sleep 3
  granted "Screen Recording" || snap "sr-attempt$attempt"
done
granted "Screen Recording" || { echo "consent: no Screen Recording grant (artifacts/consent-sr-attempt*.png)" >&2; exit 1; }
echo "consent: Screen Recording granted (ssh context)"

# --- C. verify, tidy, snapshot -------------------------------------
# Quit the consent UI. `osascript -e 'quit app …'` from an SSH session
# needs its own Automation grant, so the quit silently no-opped
# (2026-08-03); the match covers the whole bundle, its agent included.
# Killing it here does NOT keep it out of the clones: loginwindow, not the
# agent, reopens the app at the next login, from a persistent-apps list
# that still names it at this shutdown, and provision/40-tidy.sh (the
# bake's next stage) is what takes it out (t-sqky).
sshvm 'pkill -f "System Settings.app/Contents" 2>/dev/null || true'
sleep 3
sshvm "/usr/sbin/screencapture -x /tmp/consent-proof.png" \
  || { echo "consent: post-grant screenshot failed" >&2; exit 1; }
sshvm 'rm -f /tmp/consent-proof.png; sudo shutdown -h now' 2>/dev/null || true

for _ in $(seq 1 30); do
  # `tart list` fails while another session deletes a VM (see verify.sh): ask again.
  state="$(tart list 2>/dev/null | awk -v img="$IMG" '$2 == img {print $NF}' || true)"
  [ "$state" = "stopped" ] && break
  sleep 3
done
[ "$state" = "stopped" ] || { echo "consent: VM did not stop cleanly" >&2; exit 1; }

echo "consent: DONE — $IMG carries AX + Screen Recording for the ssh context"
