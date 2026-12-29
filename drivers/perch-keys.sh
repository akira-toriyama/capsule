#!/usr/bin/env bash
# capsule driver: perch — what each key does to the overlay and to the app.
#
# Sourced by verify.sh, which has already cloned a consented VM, shared
# the host-built Perch.app read-only, and installed
# fixtures/perch-keys.toml at ~/.config/perch/config.toml. Everything
# below runs on the HOST through verify.sh's helpers; the keys go over VNC
# (`press`).
#
# After every key the driver asks two things that hold for any drawing of the
# overlay: which labels have a pill where theirs belongs, in the theme's
# colour, and what the app under it did.
#   1. hint   — the hotkey labels every button of Calculator. A first letter
#               leaves the labels that start with it, Backspace brings the
#               others back (the same picture, pixel for pixel), and the whole
#               label presses its button: Calculator shows the digit.
#   2. again  — Cmd+Shift with the label presses it and labels the app again.
#   3. miss   — a key that no label has turns every pill red and ends the
#               overlay. Calculator would type that key, and does not.
#   4. cancel — the next activation works; Esc after Backspace ends it. Either
#               key would clear Calculator's display, and does not.
#   5. grid   — `overlay --grid`: a letter narrows the cells, Backspace widens
#               them, and the label clicks the centre of its cell, which is on a
#               digit of Calculator: Calculator shows that digit.
#   6. search — `overlay --search` over a dialog of three named buttons: the
#               query numbers the ones that match, Backspace widens it, and a
#               digit presses the button with that number. With Shift it asks
#               for the button's menu. When nothing matches, only the query is
#               there and a digit is a letter of it. `overlay --windows` cuts
#               the title of the dialog after 64 characters.
# No pill is left when a mode ends, and a mode that pressed nothing leaves the
# picture from before it.

# The fixture's colours for a pill and for a numbered match.
PILL=C000C0 MATCH=00FF00
ALPHABET=asdfjklgh
# How long a step may take to show on the screen. At a load average of 130 on
# the host, the pills were not there 15 s after perch had logged that the mode
# was up (2026-12-23). A longer wait passes nothing that is wrong: each check
# ends at the first picture that is right.
SETTLE=60
DIALOG=/tmp/Pick.app PICKED=/tmp/picked.txt
# An empty window lies under everything: the desktop's widgets (the weather,
# the date) change by themselves.
PLAIN=0,40,1024,660

# labels <n> — the labels that perch gives <n> elements, in order
# (PerchCore/Labeler.swift, without prioritise-center): the last letters of
# the alphabet are kept for as many two-letter labels as are needed.
labels() {
  awk -v n="$1" -v abc="$ALPHABET" 'BEGIN {
    c = length(abc); while (c - p + p * c < n && p < c) p++
    for (i = 0; i < n; i++) {
      r = i - (c - p)
      print (r < 0 ? substr(abc, i + 1, 1) : substr(abc, c - p + int(r / c) + 1, 1) substr(abc, r % c + 1, 1))
    } }'
}

# shown <artifact-name> <colour> <spots> <label-ERE> — take the screen, for up
# to SETTLE s, until the labels that match have a pill of that colour and no other
# label has one. <spots> is a file of lines "<label> <x,y,w,h>", each a
# rectangle that lies inside the pill of that label and of no other.
shown() {
  local name="$1" t0=$SECONDS
  while :; do
    screen "$name" && off_spots "$@" >"$ART/$name.off" && return 0
    [ $((SECONDS - t0)) -lt "$SETTLE" ] || break
  done
  fail "$name: want a pill on the labels that match '$4' and on no other; wrong: $(tr '\n' ' ' <"$ART/$name.off")(see $ART/$name.png, $3)"
}

# off_spots — for `shown`: the labels of the picture that are not as wanted.
# The text covers part of a spot, so a quarter of it in the colour is a pill.
off_spots() {
  # shellcheck disable=SC2046
  pixels share "$ART/$1.png" "$2" $(cut -d' ' -f2 "$3") | paste -d' ' "$3" - \
    | awk -v want="$4" '$1 ~ want ? $3 < 25 : $3 > 2 { print $1 " (" $3 "%)"; bad = 1 } END { exit bad || !NR }'
}

# red_miss <n> — press a key that no label has, while `capsule-watch pixels`
# samples every pill of the keypad. A picture of the screen would come too late:
# the pills are red for a second. They have to be red in one and the same
# sample. The mode then ends, for the <n>th time in all. A sample is taken above
# the text of a pill, and the red is CB3A3A there (docs/design.md §Keys over
# VNC).
red_miss() {
  local pid pills
  pills="$(grep -c . "$ART/keypad.spots")"
  # shellcheck disable=SC2046
  vm "$WATCH" pixels "$(vm pgrep -x perch)" 60 \
    $(sed -E 's/.* ([0-9]+),([0-9]+),.*/\1 \2/' "$ART/keypad.spots" | awk '{ print $1 + 12 "," $2 + 1 }') \
    >"$ART/miss.px" 2>"$ART/miss.err" &
  pid=$!
  # Longer than `firstWithin` of capsule-watch, so its error is here by then.
  poll 30 grep -qE "( $PILL){$pills}\$" "$ART/miss.px" || { fail "lab: 3. miss: no sample shows the $pills pills: $(tail -n 1 "$ART/miss.err") (see $ART/miss.px, $ART/miss.err)"; return 1; }
  press 9
  ended overlay "$1" "3. miss" || return 1
  vm pkill -x capsule-watch || { fail "lab: 3. miss: the recording ended before the mode (see $ART/miss.px, $ART/miss.err)"; return 1; }
  wait "$pid" || true
  grep -qE "^[0-9.]+( [B-F].[0-5].[0-5].){$pills}\$" "$ART/miss.px" \
    || fail "3. miss: the $pills pills were never all red (see $ART/miss.px, a line for each change)"
}

# same <artifact-name> <reference> — take the screen, for up to SETTLE s, until it
# is the reference again, between the menu bar with its clock and the Dock.
same() {
  local t0=$SECONDS diff=""
  while :; do
    screen "$1" && diff="$(pixels changed "$ART/$1.png" "$ART/$2.png" "$PLAIN")" && [ "$diff" = "0 -" ] && return 0
    [ $((SECONDS - t0)) -lt "$SETTLE" ] || break
  done
  fail "$1: the screen differs from $2.png (pixels and box: $diff; see $ART/$1.png)"
}

# calculator_shows <number> — its display, which is the only text that starts
# with an invisible mark.
calculator_shows() {
  ax_dump Calculator calc-display && grep -qE "AXStaticText value=\"[^\"0-9]*$1\"" "$ART/calc-display.txt"
}
display_is() {
  poll 30 calculator_shows "$1" \
    || fail "$2: Calculator does not show $1 (see $ART/calc-display.txt)"
}

# ended <mode> <n> <what> — the log has <n> ends of that mode in all.
ended() {
  poll 30 logged "$1: mode exited" "$2" \
    || fail "$3: want $2 '$1: mode exited' in all, got $(count_log "$1: mode exited") (see $ART/app.log)"
}

overlay() { vm "$GUEST_APP/Contents/MacOS/perch" overlay "$@" || fail "perch overlay $* failed"; }

# search_open <n> [--windows] — start search mode for the <n>th time.
# `--search` numbers nothing until the query has a letter.
search_open() {
  overlay "${2:---search}" || return 1
  poll 30 logged "search: mode entered" "$1" || { fail "6. search: search mode did not start (see $ART/app.log)"; return 1; }
}

keypad_labelled() {
  vm "$GUEST_APP/Contents/MacOS/perch" ax --dump >"$ART/ax-dump.txt" 2>"$ART/ax-dump.err" \
    && [ "$(grep -c ' Button .*48× *48)' "$ART/ax-dump.txt")" -ge 16 ]
}

# perch_windows — each window of perch: a line "<id> <on|off the screen> <layer>
# <x,y,w,h>" in $ART/perch-windows.txt, and a picture of each one that is on, by
# itself, in $ART/after-failure-window-<id>.png. A clone can leave out of the
# screen what perch drew (docs/design.md §A WindowServer that spins): the pills
# are then in this picture only. The guest has no command that lists window ids.
perch_windows() {
  vmsh 'osascript -l JavaScript - $(pgrep -x perch)' >"$ART/perch-windows.txt" 2>"$ART/perch-windows.err" <<'JS'
function run(pids) {
  ObjC.import("CoreGraphics")
  return ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(0, 0)))
    .filter(w => pids.includes(String(w.kCGWindowOwnerPID)))
    .map(w => { const b = w.kCGWindowBounds
      return `${w.kCGWindowNumber} ${w.kCGWindowIsOnscreen ? "on" : "off"} ${w.kCGWindowLayer} ${b.X},${b.Y},${b.Width},${b.Height}` })
    .join("\n")
}
JS
  vmsh "for id in $(awk '$2 == "on" { printf "%d ", $1 }' "$ART/perch-windows.txt"); do
          /usr/sbin/screencapture -x -o -l \$id /tmp/after-failure-window-\$id.png; done" 2>>"$ART/perch-windows.err"
  vmget "/tmp/after-failure-window-*.png" "$ART/" 2>>"$ART/perch-windows.err"
}

# What a failed step needs to be read: perch's windows by themselves, perch's
# log, the keys that the window server gave to an app (a key that perch took is
# not among those), the clicks that it refused, and one more picture of the
# screen, which tells a late screen from a wrong one. The screen comes after the
# windows, so pills that a window has and this picture lacks are not late.
drive() {
  steps && return 0
  perch_windows
  screen after-failure
  app_log >"$ART/app.log"
  vmsh "sudo log show --last 3m --style compact --info --debug --predicate \
    'eventMessage CONTAINS \"kCGSEventKeyDown\" OR eventMessage CONTAINS \"prohibited from synthesizing\"'" >"$ART/events.log" 2>&1
  say "the keys that went past perch and the clicks refused: $ART/events.log; perch's log: $ART/app.log; the screen now: $ART/after-failure.png; perch's windows by themselves: $ART/after-failure-window-*.png, listed in $ART/perch-windows.txt"
  return 1
}

steps() {
  local n label_of_5 cell
  stage_helper window-watch.swift capsule-watch || { fail "lab: no capsule-watch"; return 1; }
  screen first-capture || { fail "lab: no picture of the screen"; return 1; }
  answer_capture_alert || return 1
  # shellcheck disable=SC2086
  backdrop ${PLAIN//,/ } || return 1
  open_calculator || return 1
  launch_and_wait "/Contents/MacOS/perch" "perch daemon" "controller: started" || return 1

  # The label of each button of the keypad, from perch's own list of what it
  # labels. A pill starts at the top left of its button; its first 28 x 32 pt
  # are clear of the pill next to it, 54 pt on.
  poll 20 keypad_labelled || { fail "perch does not list Calculator's keypad (see $ART/ax-dump.txt, $ART/ax-dump.err)"; return 1; }
  n="$(sed -n 's/^found \([0-9]*\) labelable.*/\1/p' "$ART/ax-dump.txt")"
  paste -d' ' <(labels "$n") <(sed -nE 's/^ +[0-9]+ .*\( *([0-9]+), *([0-9]+) +([0-9]+)× *([0-9]+)\).*/\1 \2 \3 \4/p' "$ART/ax-dump.txt") \
    | awk '$4 == 48 && $5 == 48 { print $1, $2 + 4 "," $3 + 4 ",28,32" }' >"$ART/keypad.spots"
  read -r label_of_5 < <(awk -v at="$(ax_frame "$ART/calc-ax.txt" 'AXButton desc="5"' | awk '{ print $1 + 4 "," $2 + 4 ",28,32" }')" \
    '$2 == at { print $1 }' "$ART/keypad.spots")
  [ "${#label_of_5}" = 2 ] || { fail "lab: Calculator's 5 has the label '$label_of_5', want one of two letters (see $ART/keypad.spots, $ART/calc-ax.txt)"; return 1; }
  local first="${label_of_5:0:1}" second="${label_of_5:1}"

  # --- warm-up ---------------------------------------------------------------
  # The first time that pills leave a mode's overlay, the guest compiles
  # shaders, for up to 3 s on a loaded host. A perch older than 964fe8b
  # (perch#237) loses the next key to the app meanwhile (docs/design.md §Keys
  # over VNC).
  # So hint mode and the grid narrow once before their keys count. The second
  # Esc is for a tap that was off; Calculator is empty and ignores one.
  press shift-space
  shown warm-hint "$PILL" "$ART/keypad.spots" '' || return 1
  press "$first" && sleep 4 && press esc esc
  ended overlay 1 "lab: warm-up" || return 1
  overlay --grid || return 1
  poll 30 logged "grid: mode entered" 1 || { fail "lab: warm-up: the grid never came up (see $ART/app.log)"; return 1; }
  press l && sleep 4 && press esc esc
  ended grid 1 "lab: warm-up" || return 1

  # --- 1. hint --------------------------------------------------------------
  press shift-space
  shown hint "$PILL" "$ART/keypad.spots" '' || return 1
  press "$first"
  shown hint-narrowed "$PILL" "$ART/keypad.spots" "^$first" || return 1
  press bsp
  shown hint-widened "$PILL" "$ART/keypad.spots" '' || return 1
  same hint-widened hint || return 1
  press "$first" "$second"
  ended overlay 2 "1. hint" || return 1
  logged "overlay: $label_of_5 → press" 1 || { fail "1. hint: perch did not press $label_of_5 (see $ART/app.log)"; return 1; }
  display_is 5 "1. hint" || return 1
  shown hint-pressed "$PILL" "$ART/keypad.spots" '^$' || return 1
  say "1. hint — $n labels, $first narrows them, Backspace widens them, $label_of_5 presses 5"

  # --- 2. again -------------------------------------------------------------
  press shift-space
  shown again-first "$PILL" "$ART/keypad.spots" '' || return 1
  press "$first" "alt-shift-$second"
  ended overlay 3 "2. again" || return 1
  display_is 55 "2. again" || return 1
  shown again "$PILL" "$ART/keypad.spots" '' || return 1
  press "$first"
  shown again-narrowed "$PILL" "$ART/keypad.spots" "^$first" || return 1
  press esc
  ended overlay 4 "2. again" || return 1
  shown again-ended "$PILL" "$ART/keypad.spots" '^$' || return 1
  say "2. again — Cmd+Shift with $label_of_5 presses 5 and labels Calculator again"

  # --- 3. miss --------------------------------------------------------------
  press shift-space
  shown miss-before "$PILL" "$ART/keypad.spots" '' || return 1
  red_miss 5 || return 1
  same miss-ended again-ended || return 1
  display_is 55 "3. miss" || return 1
  say "3. miss — a 9 turns the pills red, ends the overlay and does not reach Calculator"

  # --- 4. cancel ------------------------------------------------------------
  press shift-space
  shown cancel-before "$PILL" "$ART/keypad.spots" '' || return 1
  press "$first" bsp esc
  ended overlay 6 "4. cancel" || return 1
  same cancel-ended again-ended || return 1
  display_is 55 "4. cancel" || return 1
  say "4. cancel — Esc ends the next activation, and neither it nor Backspace reaches Calculator"

  # --- 5. grid --------------------------------------------------------------
  # A pill is centred on its cell. The cell to pick has its centre on a digit of
  # Calculator, whichever that is where Calculator opened.
  local x y w h digit
  paste -d' ' <(labels 72) <(awk 'BEGIN { for (r = 0; r < 9; r++) for (c = 0; c < 8; c++) print 128 * c + 64, int(768 / 9 * (r + 0.5)) }') \
    >"$ART/grid.centres"
  awk '{ print $1, $2 - 14 "," $3 - 10 ",28,20" }' "$ART/grid.centres" >"$ART/grid.spots"
  for digit in 1 2 3 4 5 6 7 8 9; do
    read -r x y w h < <(ax_frame "$ART/calc-ax.txt" "AXButton desc=\"$digit\"")
    # On the round button, not only in its frame.
    cell="$(awk -v x=$((x + w / 2)) -v y=$((y + h / 2)) '($2 - x) ^ 2 + ($3 - y) ^ 2 < 18 ^ 2' "$ART/grid.centres")"
    [ -z "$cell" ] || break
  done
  [ -n "$cell" ] || { fail "lab: no cell of the grid has its centre on a digit of Calculator (see $ART/grid.centres, $ART/calc-ax.txt)"; return 1; }
  local label at_x at_y
  read -r label at_x at_y <<<"$cell"
  overlay --grid || return 1
  shown grid "$PILL" "$ART/grid.spots" '' || return 1
  press "${label:0:1}"
  shown grid-narrowed "$PILL" "$ART/grid.spots" "^${label:0:1}" || return 1
  press bsp
  # Not compared with the first picture: perch draws the edges of the letters
  # a little differently here, in 429 pixels each time.
  shown grid-widened "$PILL" "$ART/grid.spots" '' || return 1
  press "${label:0:1}" "${label:1}"
  ended grid 2 "5. grid" || return 1
  logged "grid: leftClick → $label @ ($at_x,$at_y)" 1 \
    || { fail "5. grid: perch did not click $label at $at_x,$at_y (see $ART/app.log)"; return 1; }
  display_is "55$digit" "5. grid" || return 1
  shown grid-ended "$PILL" "$ART/grid.spots" '^$' || return 1
  say "5. grid — ${label:0:1} narrows the 72 cells, Backspace widens them, $label clicks Calculator's $digit at $at_x,$at_y"

  # --- 6. search ------------------------------------------------------------
  # A dialog, because Calculator's buttons have no name that perch reads. `al`
  # is in Alpha and in Charlie, and Alpha starts with it, so Charlie is 2.
  # osacompile gives the dialog no bundle id, and perch labels no app without
  # one.
  local title="A title of more than sixty-four characters, so that the list of windows has to cut it"
  vmsh "osacompile -o $DIALOG -e 'set r to button returned of (display dialog \"capsule\" with title \"$title\" buttons {\"Alpha\", \"Bravo\", \"Charlie\"})' \
          -e 'do shell script \"printf %s \" & quoted form of r & \" >$PICKED\"' \
        && plutil -insert CFBundleIdentifier -string capsule.pick $DIALOG/Contents/Info.plist \
        && codesign -f -s - $DIALOG && open $DIALOG" >"$ART/dialog.out" 2>&1 \
    && ax_wait Pick dialog-ax 15 'title="Charlie"' && poll 20 in_front Pick \
    || { fail "lab: the dialog never came up (see $ART/dialog.out, $ART/dialog-ax.txt)"; return 1; }
  local name
  for name in Alpha Bravo Charlie; do
    read -r x y w h < <(ax_frame "$ART/dialog-ax.txt" "AXButton.*title=\"$name\"")
    echo "$name $((x + 3)),$((y + 4)),24,16"
  done >"$ART/dialog.spots"
  # Under the top border of the query, which is at the top centre of the screen.
  echo "query 490,28,44,5" >"$ART/query.spots"
  # The two ends of a pill with a digit and 64 characters of the fixture's font,
  # in the first row of the list, and the screen beside them.
  printf '%s\n' "in-left 220,82,20,12" "in-right 784,82,20,12" "out-left 190,82,20,12" "out-right 814,82,20,12" >"$ART/list.spots"
  screen dialog
  search_open 1 || return 1
  press a l
  shown search-al "$MATCH" "$ART/dialog.spots" '^(Alpha|Charlie)$' || return 1
  press p
  shown search-alp "$MATCH" "$ART/dialog.spots" '^Alpha$' || return 1
  press bsp
  shown search-widened "$MATCH" "$ART/dialog.spots" '^(Alpha|Charlie)$' || return 1
  same search-widened search-al || return 1
  press z
  shown search-none "$MATCH" "$ART/dialog.spots" '^$' || return 1
  shown search-none-query "$PILL" "$ART/query.spots" '' || return 1
  press 2 bsp bsp
  shown search-back "$MATCH" "$ART/dialog.spots" '^(Alpha|Charlie)$' || return 1
  same search-back search-al || return 1
  press esc
  ended search 1 "6. search" || return 1
  same search-cancelled dialog || return 1
  search_open 2 --windows || return 1
  shown search-windows "$MATCH" "$ART/list.spots" '^in' || return 1
  press esc
  ended search 2 "6. search" || return 1
  search_open 3 || return 1
  press a l shift-2
  ended search 3 "6. search" || return 1
  # A button of a dialog has no menu, so the answer is an error.
  poll 30 logged "dispatch: AXShowMenu" 1 || { fail "6. search: Shift+2 did not ask for a menu (see $ART/app.log)"; return 1; }
  same search-menu dialog || return 1
  search_open 4 || return 1
  press a l 2
  ended search 4 "6. search" || return 1
  picked() { [ "$(vm cat "$PICKED" 2>/dev/null)" = Charlie ]; }
  poll 30 picked || { fail "6. search: want the dialog to answer Charlie, got '$(vm cat "$PICKED" 2>/dev/null)' (see $ART/app.log)"; return 1; }
  shown search-ended "$MATCH" "$ART/dialog.spots" '^$' || return 1
  say "6. search — al numbers Alpha and Charlie, alp Alpha alone, Backspace widens it, alz numbers nothing, Shift+2 asks for a menu, 2 presses Charlie; the list cuts a title at 64 characters"
}
