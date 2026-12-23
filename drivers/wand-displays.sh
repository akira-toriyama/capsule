# shellcheck shell=bash
# wand-displays — a cast on each of two displays, the second at the right and
# then at the left of the main one. It takes pictures and judges nothing yet.
# The left half fails: `peekaboo window set-bounds` reads `--x -1220` as an
# option without a value.
# shellcheck source=drivers/wand-cast.sh
source drivers/wand-cast.sh

drive() {
  clang -fobjc-arc -Wall -target arm64-apple-macos26.0 -framework Foundation \
    -framework CoreGraphics helpers/virtual-display.m -o "$STAGE/capsule-display" || return 1
  film_setup || return 1
  local side x place
  for side in right left; do
    [ $side = right ] && x=1024 || x=-1280
    vmsh "pkill -f 'MacOS/wand'; pkill capsule-display; sleep 2; nohup '$SHARE/capsule-display' 1280 800 $x 0 >/tmp/display.log 2>&1 </dev/null & sleep 1
          for i in \$(seq 60); do grep -q ready /tmp/display.log && break; sleep 0.5; done; cat /tmp/display.log" | tee "$ART/display-$side.txt"
    grep -q ready "$ART/display-$side.txt" || { fail "no second display"; return 1; }
    vmsh 'sleep 3; : >/tmp/capsule-app.log'
    launch_and_wait "/Contents/MacOS/wand" "wand" "event-tap: installed|tapCreate failed" || return 1
    for place in second main; do
      local wx=$((x + 60)); [ $place = main ] && wx=40
      backdrop $wx 60 900 600 || return 1
      local sx=$((wx + 360))
      # the first stroke warms the process up
      vm "$CLICK" drag right $sx,300 $sx,400 hold=1.5 >/dev/null
      vmsh "'$CLICK' drag right $sx,300 $sx,400 hold=5 >/tmp/drag.log 2>&1 & sleep 3; /usr/sbin/screencapture -x /tmp/a.png /tmp/b.png; wait; cat /tmp/drag.log"
      vmget /tmp/a.png "$ART/$side-cast-on-$place-shot-main.png"; vmget /tmp/b.png "$ART/$side-cast-on-$place-shot-second.png"
    done
    vm cat /tmp/wand-fired >"$ART/fired-$side.txt"
    app_log >"$ART/app-$side.log"
  done
}
