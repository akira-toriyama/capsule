#!/usr/bin/env bash
# capsule driver: glance — panel-proof, one launch per panel style.
#
# Sourced by verify.sh, which has already cloned a consented VM, shared
# the host-built Glance.app read-only, and installed
# fixtures/glance-panel.md at the guest path the profile's `launch-stdin`
# names. Everything below runs on the HOST through verify.sh's helpers.
#
# glance is one-shot: every launch reads stdin to its end, shows one panel
# and exits when the panel is dismissed. So each launch below is a whole
# life of the app, and the two differ only in their flags:
#   1. titled, --markdown — the window carries --title, and the text is
#      the fixture RENDERED: its words are there and its `**` and `|`
#      markers are not.
#   2. --hud, plain — a window with no title, and the text is the fixture
#      AS IT IS, `**` included. The same file passing both ways is what
#      shows that the flags, not the fixture, made the difference.
# Both launches also gate on:
#   - focus-proof — Calculator is in front before the launch and still in
#     front with the panel up. Never taking focus is glance's design core.
#   - dismiss-proof — a click in another app ends the PROCESS, not only
#     the panel: a pipeline waits for glance to exit.
# The close button is left alone: it closes the panel and the process
# stays (glance 6676a20, measured 2026-12-22), so it cannot end a launch.

GLANCE_PROC="/Contents/MacOS/glance"

# glance_state — "running" or "gone". The guest says which, so an ssh that
# failed (empty) is not read as an exit.
glance_state() {
  vmsh "pgrep -f '[/]Contents/MacOS/glance' >/dev/null && echo running || echo gone" 2>/dev/null || true
}

# show <artifact-name> <label-to-poll-for> <flag…> — launch glance with the
# flags, wait until its AX tree carries the label, and check that
# Calculator kept the front.
show() {
  local name="$1" label="$2" front; shift 2
  launch_and_wait "$GLANCE_PROC" "glance ($name)" "panel presented" "$@" || return 1
  ax_wait glance "$name" 10 -F -- "$label" || {
    app_log >"$ART/$name.log"
    fail "$name: the panel never showed '$label' (see $ART/$name.txt, $ART/$name.log)"
    return 1
  }
  front="$(front_app)"
  [ "$front" = "Calculator" ] || {
    fail "$name: '$front' is in front with the panel up, want Calculator"
    return 1
  }
}

# dismiss <artifact-name> — click Calculator, on the padding at the middle
# of its left edge, and wait up to 10 s for glance's process, which must
# have lived until then, to end. Calculator and not the desktop: it keeps
# the front for the next launch.
dismiss() {
  local x y h
  ax_dump Calculator calc-ax || { fail "$1: no AX dump of Calculator (see $ART/calc-ax.err)"; return 1; }
  read -r x y h < <(sed -nE 's/^AXWindow.* at \(([0-9]+),([0-9]+)\) [0-9]+x([0-9]+)$/\1 \2 \3/p' "$ART/calc-ax.txt") \
    || { fail "$1: no Calculator window to click (see $ART/calc-ax.txt)"; return 1; }
  [ "$(glance_state)" = running ] || { fail "$1: glance ended before the click"; return 1; }
  click $((x + 4)) $((y + h / 2)) left || { fail "$1: capsule-click failed"; return 1; }
  for _ in $(seq 1 10); do
    [ "$(glance_state)" = gone ] && break
    sleep 1
  done
  [ "$(glance_state)" = gone ] || {
    app_log >"$ART/$1.log"
    fail "$1: glance still runs 10 s after a click on Calculator at $((x + 4)),$((y + h / 2)) (see $ART/$1.log)"
    return 1
  }
  app_log >"$ART/$1.log"
}

drive() {
  local ax

  # The app that must keep the front. Wait until it HAS the front: a
  # launch before that would make the focus gate measure the race.
  vmsh 'open -a Calculator' || { fail "could not open Calculator"; return 1; }
  for _ in $(seq 1 20); do
    [ "$(front_app)" = "Calculator" ] && break
    sleep 1
  done
  [ "$(front_app)" = "Calculator" ] || { fail "Calculator never came to the front"; return 1; }

  # 1. Titled panel, Markdown rendered.
  show titled-ax "Capsule Alpha" --title "capsule glance" --markdown --at 580 640 || return 1
  ax="$ART/titled-ax.txt"
  assert_labels "$ax" "titled panel" '^AXWindow.* title="capsule glance"' \
    'Plain bravo words with charlie-code' 'delta' 'echo' 'foxtrot' || return 1
  if grep -qF -e '**' -e '| delta' "$ax"; then
    fail "titled panel: --markdown left Markdown markers in the text (see $ax)"
    return 1
  fi
  say "titled panel — window title, rendered fixture, Calculator still in front"
  dismiss titled-ax || return 1
  say "titled panel — a click on Calculator ended the process"

  # 2. HUD, plain text.
  show hud-ax "Capsule Alpha" --hud --at 580 640 || return 1
  ax="$ART/hud-ax.txt"
  assert_labels "$ax" "HUD panel" '^AXWindow' '\*\*bravo\*\*' '| delta | echo' || return 1
  if grep -q '^AXWindow.* title=' "$ax"; then
    fail "HUD panel: the borderless window has a title (see $ax)"
    return 1
  fi
  say "HUD panel — no title, the fixture as it is, Calculator still in front"
  dismiss hud-ax || return 1
  say "HUD panel — a click on Calculator ended the process"

  # The picture comes after the last gate: a capture raises an alert that
  # takes the front from Calculator seconds later (docs/design.md §Keys
  # into an app that takes key). Two processes, so one picture has both.
  launch_and_wait "$GLANCE_PROC" "glance (picture, titled)" "panel presented" \
    --title "capsule glance" --markdown --at 580 640 || return 1
  launch_and_wait "$GLANCE_PROC" "glance (picture, HUD)" "panel presented" \
    --hud --at 580 340 || return 1
  snap_bonus glance-panels
  vm pkill -f "$GLANCE_PROC" >/dev/null 2>&1 || true
  vm pkill -x Calculator >/dev/null 2>&1 || true
  return 0
}
