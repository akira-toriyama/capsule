#!/usr/bin/env bash
# capsule driver: wand — a cast, from the button down to the last fire effect.
#
# Sourced by verify.sh, which has already cloned a consented VM, shared the
# host-built Wand.app read-only, and installed fixtures/wand-cast.toml as the
# guest's ~/.config/wand/config.toml. Everything below runs on the HOST and
# reaches the guest through verify.sh's helpers.
#
# The gate: each right-button drag fires the rule of its shape, on the window
# under its start, and a shape without a rule fires none.
#
# The films are the other half: one stroke per look, taken at the same places
# with the same configs on every run, so that two builds of wand can be
# compared picture by picture. Nothing judges them. The overlay is custom-drawn
# in one window over the whole screen, so AX has nothing to say about it.
#
# What stays the same between two runs, besides the fixture: the display
# (1024x768 points; its scale is in every .film file), the white TextEdit window
# under the stroke, REGION, and the strokes below. What differs on purpose:
# the ink splatter and the particles are random, and an animated look is
# caught at another phase.

# The strokes, in CG points: down 100 pt from FROM, then right 120 pt. REGION
# holds the cards on every side of the cursor and the way that they leave by.
REGION=100,170,800,450
FROM=400,300 CORNER=400,400 END=520,400
DOWN="$FROM $CORNER" DOWN_RIGHT="$FROM $CORNER $END"
# The same shape by a shaky hand, for the trail that a turn straightens.
SHAKY="400,300 414,350 394,400 460,410 520,392"

EXPECTED=""

# look <name> <tables> <stroke> <pattern|-> <hold-seconds> <mark>+<ms>… — save
# the fixture plus <tables>, draw the stroke, film it, and note which rule it
# has to fire (- for none).
#
# wand can stand still for half a second in the middle of a stroke, and a film
# of that shows another moment than its names say. So a hold whose picture is
# older than the hold itself is taken again.
look() {
  local name="$1" tables="$2" stroke="$3" pattern="$4" hold="$5" take; shift 5
  { cat "$FIXTURE"; printf '\n%s\n' "$tables"; } | reconfig 'controller: reload \(' || return 1
  for take in 1 2 3; do
    [ "$pattern" = - ] || EXPECTED+="$pattern com.apple.TextEdit"$'\n'
    film "$name" "$REGION" "\"\$CLICK\" drag right $stroke hold=$hold" "$@" || return 1
    sed -nE 's/.*-hold([0-9]+)\.png .* drawn ([0-9]+) ms .*/\1 \2/p' "$ART/$name.film" \
      | awk '$2 > $1 { late = 1 } END { exit late }' && return 0
    say "$name: take $take stood still"
  done
  fail "$name: the overlay stood still in every take (see $ART/$name.film)"
}

drive() {
  launch_and_wait "/Contents/MacOS/wand" "wand" "event-tap: installed|tapCreate failed" || return 1
  if ! vm grep -q "event-tap: installed" /tmp/capsule-app.log; then
    app_log >"$ART/app.log"
    fail "event tap refused — the ssh-context AX grant did not reach wand (see $ART/app.log)"
    return 1
  fi
  backdrop 40 60 940 620 && film_setup || return 1

  # The first stroke of a process takes over half a second to draw its cards,
  # and until then the trail stands still. So nobody films it.
  vm "$CLICK" drag right $DOWN hold=1.5 >/dev/null || fail "capsule-click drag failed"
  EXPECTED+="D com.apple.TextEdit"$'\n'

  # --- the overlay on its defaults ------------------------------------------
  # Down shows the firing card and the two direction cards. Down-right is held
  # until it has settled, then released: the trail straightens, holds, fades.
  look cast-down "" "$DOWN" D 0.8 hold+600
  look cast-down-right "" "$DOWN_RIGHT" DR 0.8 hold+600 up+100 up+330 up+900
  look cast-no-match $'[cast.overlay.no-match]\nkind = "game-over"' "$CORNER $FROM" - 1 hold+50 hold+400 hold+650

  # --- trail styles, colors and themes --------------------------------------
  local v
  for v in dashed dotted pixel ascii rainbow-road arrow paws; do
    look "cast-style-$v" "[cast.overlay.trail]"$'\n'"style = \"$v\"" "$DOWN_RIGHT" DR 0.7 hold+600
  done
  look cast-shaky "" "$SHAKY" DR 0.7 hold+600
  look cast-shaky-straightened $'[cast.overlay.trail]\nstraighten-on-turn = true' "$SHAKY" DR 0.7 hold+600
  look cast-outline $'[cast.overlay.trail]\ncolor-outline = "#000000"\nwidth = 6' "$DOWN_RIGHT" DR 0.7 hold+600
  for v in dracula rainbow neon splatoon; do
    look "cast-theme-$v" "[cast]"$'\n'"theme = \"$v\"" "$DOWN_RIGHT" DR 0.7 hold+600
  done
  look cast-no-blur $'[cast.overlay]\nblur-enabled = false' "$DOWN_RIGHT" DR 0.7 hold+600

  # --- the cards: armed, with line-pets, and leaving ------------------------
  for v in pulse glow shake sparkle marching; do
    look "cast-armed-$v" "[cast.overlay.cards]"$'\n'"armed = \"$v\"" "$DOWN_RIGHT" DR 0.7 hold+300 hold+600
  done
  look cast-pets $'[cast.overlay.cards]\nline-pets = ["chomp", "ghost"]' "$DOWN_RIGHT" DR 1 hold+300 hold+900
  # `cancel` plays on the cards of "down" at the turn, `fire` at the release.
  for v in drop rise slide-left slide-right explode vibrate fade fireworks confetti; do
    look "cast-exit-$v" "[cast.overlay.cards]"$'\n'"cancel = \"$v\""$'\n'"fire = \"$v\"" \
      "$DOWN_RIGHT" DR 0.4 turn+150 up+100 up+250
  done

  # --- the fire effects, with the overlay off -------------------------------
  local off=$'[cast.overlay]\nenabled = false\n'
  look fire-burst "$off"$'[cast.fire.burst]\nkind = "burst"' "$DOWN_RIGHT" DR 0.2 up+60 up+150 up+300 up+600 up+1000
  look fire-burst-wild "$off"$'[cast]\nintensity = "wild"\n[cast.fire.burst]\nkind = "burst"' "$DOWN_RIGHT" DR 0.2 up+150 up+300
  look fire-decal "$off"$'[cast.fire.decal]\nkind = "ink-splatter"' "$DOWN_RIGHT" DR 0.2 up+200 up+1500 up+2600 up+3300

  # --- the gate -------------------------------------------------------------
  app_log >"$ART/app.log"
  vm cat /tmp/wand-fired >"$ART/fired.txt" 2>/dev/null || true
  if [ "$(cat "$ART/fired.txt")" = "${EXPECTED%$'\n'}" ]; then
    say "$(grep -c . "$ART/fired.txt") right-button drags fired their rules on TextEdit, and the shape without a rule fired none"
  else
    printf '%s' "$EXPECTED" >"$ART/fired-expected.txt"
    fail "the drags did not fire the rules they draw (see $ART/fired.txt against $ART/fired-expected.txt, $ART/app.log)"
  fi
  say "$(find "$ART" -name 'cast-*.png' -o -name 'fire-*.png' | grep -c .) pictures: $(sed -nE 's/.*\.png ([0-9]+x[0-9]+ px, scale [0-9.]+),.*/\1/p' "$ART/cast-down.film" | head -1)"

  vm pkill -f "/Contents/MacOS/wand" >/dev/null 2>&1 || true
  return 0
}
