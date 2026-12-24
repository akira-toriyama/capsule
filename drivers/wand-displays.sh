# shellcheck shell=bash
# wand-displays — a cast on each of two displays, with the second one at the
# right of the main one, at its left and above it. macOS draws a window on one
# display only, so wand has a window per display, and follows the displays as
# they come and go: wand starts before the first second display.
#
# The gate: the overlay of a cast is on the display that the stroke is on, and
# nothing of it is on the other. Its parts are `wand-cast`'s to judge.
# shellcheck source=drivers/wand-cast.sh
source drivers/wand-cast.sh

# attach_display <side> <x> <y> — replace the second display.
attach_display() {
  vmsh "pkill capsule-display; sleep 2
        nohup '$SHARE/capsule-display' 1280 800 $2 $3 >/tmp/display.log 2>&1 </dev/null &
        for i in \$(seq 120); do grep -q ready /tmp/display.log && break; sleep 0.5; done
        sleep 3; cat /tmp/display.log" >"$ART/display-$1.txt" 2>&1
  grep -qx "ready $2 $3 1280 800" "$ART/display-$1.txt" \
    || fail "lab: no second display at $2,$3 (see $ART/display-$1.txt)"
}

# shots <name> — both displays, in $ART/<name>-main.png and <name>-second.png.
shots() {
  vmget "/tmp/$1-main.png" "$ART/" && vmget "/tmp/$1-second.png" "$ART/"
}

# carry <dx> <dy> — move the backdrop by its title bar. peekaboo cannot: it
# reads a negative coordinate as an option. The window can stop some points
# short of the cursor, so it only has to be under the strokes.
carry() {
  [ "$1,$2" != 0,0 ] || return 0
  local x=$((800 + $1)) y=$((72 + $2)) left=none top=none
  vm "$CLICK" drag left 800,72 800,100 "$x,$((y + 28))" "$x,$y" hold=0.5 >/dev/null
  sleep 1
  ax_dump TextEdit "carried-$1,$2" && read -r left top _ < <(ax_frame "$ART/carried-$1,$2.txt" '^AXWindow')
  [ "$left" != none ] && [ $((left - $1)) -ge -200 ] && [ $((left - $1)) -le 200 ] \
    && [ $((top - $2)) -ge 0 ] && [ $((top - $2)) -le 200 ] \
    || fail "lab: TextEdit's window is at $left,$top after a drag by $1,$2 from 40,60 (see $ART/carried-$1,$2.txt)"
}

# cast_on <side> <main|second> <x> <y> — a cast on the display with that origin,
# at the place that it has in `wand-cast`.
cast_on() {
  local name="$1-$2" x="$3" y="$4" shown other
  backdrop 40 60 900 600 && carry "$x" "$y" || return 1
  local from="$((x + 400)),$((y + 300))" to="$((x + 400)),$((y + 400))"
  # The first stroke after a change of the displays is not judged.
  vm "$CLICK" drag right "$from" "$to" hold=1.5 >/dev/null || { fail "capsule-click drag failed"; return 1; }
  recognised D
  vmsh "'$CLICK' drag right $from $to hold=5 >/dev/null & sleep 3
        /usr/sbin/screencapture -x /tmp/$name-held-main.png /tmp/$name-held-second.png
        wait; sleep 1.5
        /usr/sbin/screencapture -x /tmp/$name-left-main.png /tmp/$name-left-second.png"
  recognised D
  shots "$name-held" && shots "$name-left" || { fail "lab: the pictures of $name did not reach the host"; return 1; }
  [ "$2" = main ] && other=second || other=main
  shown="$(pixels changed "$ART/$name-held-$2.png" "$ART/$name-left-$2.png" "$REGION")" \
    && other="$(pixels changed "$ART/$name-held-$other.png" "$ART/$name-left-$other.png" "$REGION")" \
    || { fail "the pictures of $name cannot be read"; return 1; }
  if [ "${shown% *}" -ge 5000 ] && [ "${other% *}" = 0 ]; then
    say "$name: the overlay is on the display of the cast (${shown% *} px), and not on the other"
  else
    fail "$name: the overlay changed $shown on the display of the cast (at least 5000 px) and $other on the other (0; see $ART/$name-held-*.png)"
  fi
}

drive() {
  clang -fobjc-arc -Wall -target arm64-apple-macos26.0 -framework Foundation \
    -framework CoreGraphics helpers/virtual-display.m -o "$STAGE/capsule-display" || return 1
  launch_and_wait "/Contents/MacOS/wand" "wand" "event-tap: installed|tapCreate failed" || return 1
  film_setup || return 1

  local place side x y
  for place in "right 1024 0" "left -1280 0" "above 0 -800"; do
    read -r side x y <<<"$place"
    attach_display "$side" "$x" "$y" || return 1
    cast_on "$side" second "$x" "$y"
    cast_on "$side" main 0 0
  done
  app_log >"$ART/app.log"
  vm cat /tmp/wand-fired >"$ART/fired.txt" 2>/dev/null || true
}
