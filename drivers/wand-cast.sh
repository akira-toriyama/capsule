#!/usr/bin/env bash
# capsule driver: wand — a cast, from the button down to the last fire effect.
#
# Sourced by verify.sh, which has already cloned a consented VM, shared the
# host-built Wand.app read-only, and installed fixtures/wand-cast.toml as the
# guest's ~/.config/wand/config.toml. Everything below runs on the HOST and
# reaches the guest through verify.sh's helpers.
#
# The gate: each right-button drag fires the rule of its shape, on the window
# under its start, and a shape without a rule fires none. While the button is
# down the trail, the badge and the cards are there, and after it they are not.
# The fire burst and the fire decal are drawn where the button came up, and
# leave.
#
# The films are the other half: one stroke per look, taken at the same places
# with the same configs on every run, so that two builds of wand can be
# compared picture by picture. Of the overlay's looks only the default one is
# judged, on the stroke down.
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

EXPECTED="" STROKES=0

# recognised <pattern|-> — wait until wand has read the stroke just drawn to
# its end, and note which rule it has to fire (- for none). A config save that
# reaches wand before the release does cancels the stroke. Exit 1 when wand
# read no end: a starved guest makes macOS disable wand's event tap, and wand
# then drops the stroke.
recognised() {
  local end
  STROKES=$((STROKES + 1))
  end="$(vmsh "for i in \$(seq 100); do
                 grep -E 'controller: recognised|stroke aborted by tap-disable' /tmp/capsule-app.log >/tmp/strokes
                 [ \$(grep -c . /tmp/strokes) -ge $STROKES ] && exec tail -1 /tmp/strokes; sleep 0.1
               done; exit 1")" || { fail "wand did not recognise stroke $STROKES within 10 s of its release"; STROKES=$((STROKES - 1)); return 1; }
  case "$end" in *aborted*) say "lab: macOS disabled wand's event tap during stroke $STROKES"; return 1 ;; esac
  [ "$1" = - ] || EXPECTED+="$1 com.apple.TextEdit"$'\n'
}

# first_stroke — the first stroke of a process takes over half a second to draw
# its cards, and until then the trail stands still. So nobody films it. TextEdit,
# just launched, may not answer wand's AX question about the window under it
# either (err=-25204), and wand then fired nothing (t-zcdp). Such a stroke is
# drawn again and does not count.
first_stroke() {
  local take unanswered=0 before
  for take in 1 2 3; do
    before=$unanswered
    vm "$CLICK" drag right $DOWN hold=1.5 >/dev/null || { fail "capsule-click drag failed"; return 1; }
    recognised D
    unanswered="$(count_log 'copyElementAtPosition failed')"
    [ "$unanswered" -gt "$before" ] || return 0
    say "lab: TextEdit did not answer AX during stroke $take"
    # The rule may still be running.
    vmsh 'sleep 1; : >/tmp/wand-fired'
    EXPECTED=""
  done
  fail "lab: TextEdit answered AX in none of the first three strokes (see $ART/app.log)"
}

# look <name> <tables> <stroke> <pattern|-> <hold-seconds> [box=<x,y,w,h>] <mark>+<ms>…
# — save the fixture plus <tables>, draw the stroke and film it.
#
# wand can stand still for half a second in the middle of a stroke, and a film
# of that shows another moment than its names say. So a hold whose picture is
# older than the hold itself is taken again, as is a stroke that wand dropped.
look() {
  local name="$1" tables="$2" stroke="$3" pattern="$4" hold="$5" take; shift 5
  { cat "$FIXTURE"; printf '\n%s\n' "$tables"; } | reconfig 'controller: reload \(' || return 1
  for take in 1 2 3; do
    film "$name" "$REGION" "\"\$CLICK\" drag right $stroke hold=$hold" "$@" || return 1
    recognised "$pattern" || continue
    sed -nE 's/.*-hold([0-9]+)\.png .* drawn ([0-9]+) ms .*/\1 \2/p' "$ART/$name.film" \
      | awk '$2 > $1 { late = 1 } END { exit late }' && return 0
    say "$name: take $take stood still"
  done
  fail "$name: no usable take out of three (see $ART/$name.film, $ART/app.log)"
}

# The parts of the overlay in the film of cast-down, `<x,y,w,h> <what>`. A card
# is judged by the names on it: its blur alone looks like a card without them.
OVERLAY_PARTS='296,165,9,60 the trail
270,100,60,60 the badge
380,166,68,16 "Minimize" on the firing card
387,212,74,14 "Close tab" on the right card
364,235,98,14 "Close window" on the right card
182,224,82,14 "Reopen tab" on the left card'
OVERLAY=182,100,280,149   # around all of them

# overlay_parts — film the overlay on its defaults in a stroke down until it has
# left, and judge it. With the button down, each part covers the white window but
# for the letters of a name, the sides of the trail and the icon in the badge.
# 1500 ms after the release the window is bare again (docs/design.md §Films of a
# gesture).
#
# As in fire_effect, a loaded Mac may have paused the guest, and only then is a
# take repeated. An overlay that left later passes if the pauses explain it: it
# left within 800 ms without them. wand takes 440 ms, and in 25 takes at load
# averages of 25 to 129 at most 545 ms were left without the pauses. Taking them off
# the 1500 ms is not enough: a pause while wand waits for a timer delays nothing, so
# a wand that was 1500 ms late passed with 747 ms of them (t-wrzg, 2026-12-29).
overlay_parts() {
  local take box what held left after gone paused shares wrong film="$ART/cast-down.film"
  for take in 1 2 3; do
    look cast-down "" "$DOWN" D 0.8 "box=$OVERLAY" hold+600 up+1500 bare+0 || return 1
    shares="" wrong="" after=up1500
    # The last line of the box spans the whole time from the release.
    read -r gone paused < <(sed -nE 's/^box .* (-?[0-9]+) ms after up, the guest paused for ([0-9]+) ms .*/\1 \2/p' "$film" | tail -1) || true
    if grep -q '^box not bare' "$film"; then
      wrong="the window under it is not bare again, "
    elif grep -q '^box bare' "$film" && [ "$gone" -gt 1500 ]; then
      if [ $((gone - paused)) -le 800 ]; then
        after=bare0
      else
        wrong="it left $gone ms after the release, and the guest was paused for $paused of them, "
      fi
    fi
    while read -r box what; do
      held="$(pixels share "$ART/cast-down-hold600.png" FFFFFF "$box")" \
        && left="$(pixels share "$ART/cast-down-$after.png" FFFFFF "$box")" \
        || { wrong="its pictures cannot be read, "; break; }
      shares+="$held "
      [ "$held" -ge 5 ] && [ "$held" -le 80 ] || wrong+="$what is not there with the button down ($held% white), "
      [ "$left" = 100 ] || wrong+="$what has not left ($left% white), "
    done <<<"$OVERLAY_PARTS"
    [ -n "$wrong" ] || {
      say "the trail, the badge and the names on the cards were there with the button down (${shares% }% white), and left $gone ms after the release"
      return 0
    }
    [ "${paused:-0}" -gt 0 ] || break
    say "cast-down: take $take, with the guest paused for $paused ms: ${wrong%, }"
  done
  fail "the overlay of a stroke down: ${wrong%, } (5-80% with the button down, 100% at 1500 ms after it; see $film, $ART/cast-down-*.png)"
}

# changed_at_end <picture> <picture> — how many pixels of AT_END differ between
# two pictures of the fire effects.
AT_END=370,180,100,100   # around END, which is at 420,230 in a film
changed_at_end() {
  local found
  found="$(pixels changed "$ART/fire-$1.png" "$ART/fire-$2.png" "$AT_END")" && echo "${found% *}"
}

# fire_effect <name> <tables> <ms> "<pick> <pick> <px>[;…]" <mark>±<ms>… — save
# the fixture plus <tables>, film the effect of one stroke until it has left, and
# judge it. It is drawn within 300 ms of the release, and leaves within <ms> of
# that. At END, the two pictures of each triple differ by at least <px> pixels.
#
# The pictures are picked by when the effect came and left (`drawn`, `bare`), not
# by the release. A loaded Mac runs the guest's CPUs late, and wand waits with the
# rest of the guest: at load averages of 60 to 120 a burst came 33 to 1373 ms
# after the release, and wand's main thread was blocked for up to 1.2 s of that. The
# marks of the drag were right to 10 ms (t-asq0, 2026-12-29).
#
# So the time that the guest was paused does not count in the 300 ms: without it,
# 48 of 49 effects at such loads came within 300 ms, and the other one after 330.
# A take is repeated only if the guest was paused in it. A long pause can hide a
# whole burst: its clock starts before its first frame.
fire_effect() {
  local name="$1" tables="$2" life="$3" pairs="$4" take wrong="wand dropped each stroke" late before gone paused a b least px seen; shift 4
  { cat "$FIXTURE"; printf '\n%s\n' "$tables"; } | reconfig 'controller: reload \(' || return 1
  for take in 1 2 3; do
    film "$name" "$REGION" "\"\$CLICK\" drag right $DOWN_RIGHT hold=0.2" "box=$AT_END" "$@" || return 1
    recognised DR || continue
    wrong="" seen=""
    read -r late before < <(sed -nE 's/^box drawn (-?[0-9]+) ms after up, the guest paused for ([0-9]+) ms .*/\1 \2/p' "$ART/$name.film") || true
    # The last line of the box spans the whole time from the release.
    read -r gone paused < <(sed -nE 's/^box .* (-?[0-9]+) ms after up, the guest paused for ([0-9]+) ms .*/\1 \2/p' "$ART/$name.film" | tail -1) || true
    if grep -q '^box not drawn' "$ART/$name.film"; then
      wrong="nothing was drawn at the release"
    elif grep -q '^box not bare' "$ART/$name.film"; then
      wrong="it has not left"
    elif [ $((late - before)) -gt 300 ]; then
      wrong="it was drawn $late ms after the release (at most 300, and $before in which the guest was paused)"
    elif [ $((gone - late)) -gt "$life" ]; then
      wrong="it left $((gone - late)) ms after it was drawn (at most $life)"
    else
      while read -r a b least; do
        px="$(changed_at_end "${name#fire-}-$a" "${name#fire-}-$b")" || { wrong="its pictures cannot be read"; break; }
        seen+="$px px, "
        [ "$px" -ge "$least" ] || wrong+="${wrong:+, }$px px between $a and $b (at least $least)"
      done < <(tr ';' '\n' <<<"$pairs")
    fi
    [ -n "$wrong" ] || { say "$name (${seen%, }) was drawn $late ms after the release, and left"; return 0; }
    [ "${paused:-0}" -gt 0 ] || break
    say "$name: take $take, with the guest paused for $paused ms: $wrong"
  done
  fail "$name: $wrong (see $ART/$name.film, $ART/$name-*.png)"
}

drive() {
  launch_and_wait "/Contents/MacOS/wand" "wand" "event-tap: installed|tapCreate failed" || return 1
  if ! vm grep -q "event-tap: installed" /tmp/capsule-app.log; then
    app_log >"$ART/app.log"
    fail "event tap refused — the ssh-context AX grant did not reach wand (see $ART/app.log)"
    return 1
  fi
  backdrop 40 60 940 620 && film_setup || return 1

  first_stroke || return 1

  # --- the overlay on its defaults ------------------------------------------
  # Down shows the firing card and the two direction cards. Down-right is held
  # until it has settled, then released: the trail straightens, holds, fades.
  overlay_parts
  look cast-down-right "" "$DOWN_RIGHT" DR 0.8 hold+600 up+100 up+330 up+900
  look cast-no-match $'[cast.overlay.no-match]\nkind = "game-over"' "$CORNER $FROM" - 0.7 hold+600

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
  fire_effect fire-burst "$off"$'[cast.fire.burst]\nkind = "burst"' 1000 "drawn0 bare0 500" \
    up+60 up+150 up+300 up+600 up+1000 drawn+0 bare+0
  fire_effect fire-burst-wild "$off"$'[cast]\nintensity = "wild"\n[cast.fire.burst]\nkind = "burst"' 1000 "drawn0 bare0 500" \
    up+150 up+300 drawn+0 bare+0
  # A decal stays for 2 s and fades for 1 s.
  fire_effect fire-decal "$off"$'[cast.fire.decal]\nkind = "ink-splatter"' 3300 "drawn1500 bare0 200;drawn1500 bare-400 200" \
    up+200 up+1500 up+2600 up+3300 drawn+1500 bare-400 bare+0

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

  return 0
}
