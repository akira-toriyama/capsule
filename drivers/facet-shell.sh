#!/usr/bin/env bash
# capsule driver: facet — the tree panel's window shell and the overlays
# around it.
#
# Sourced by verify.sh, through whose helpers it reaches the guest.
#
# facet t-yv9m moved the tree panel onto sill's window shell
# (`makeWindowShell`, key gated by `keyMode`), the line pets, the hover
# preview and the DnD prediction onto sill's `OverlayShell`, and the
# "Desktop N" band from an AppKit NSView to SwiftUI. Each step exercises one
# thing that move could break. The asserts read the guest's AX tree
# (capsule-ax-dump lists every on-screen facet window with its frame, the
# borderless click-through overlays included) and the FACET_DEBUG log, never
# pixels:
#
#   1. the tree takes key on a summon               — ShellPanel.keyMode
#   2. the pets window rides the panel, 24 pt larger, and stays after facet
#      goes inactive                                — OverlayShell + ChildOverlayGlue
#   3. the band, on a PASSIVE panel: a drag moves the panel on the first
#      click, a double-click puts it back to [tree]; on a keyed panel a
#      right-click opens the desktop menu, whose Search opens the field
#                                                   — the panel's mouse monitor
#   4. dragging a tiled TextEdit window shows the prediction overlay over the
#      tiles, and it goes away on release           — OverlayShell (DnD veil);
#      the drag ends with the pointer over the tree, for step 6
#   5. a row click on a passive tree wakes it (facet's R12), the second
#      focuses its window, between two windows of one app
#                                                   — the panel never holds key
#                                                     or main while focusing
#   6. a pointer move over a row reaches the tree, after step 3 opened and
#      closed the search field and step 4 dropped a window with the pointer
#      over the tree                                — SwiftUI's hover tracking,
#                                                     facet's PanelPointerReentry;
#      the keyboard cursor on a window row of the inactive workspace shows
#      the preview overlay beside the panel         — OverlayShell (preview)
#   7. every facet window on screen is listed in windows-*.txt (a 500x500
#      window nobody could name was seen in t-2d89's run); said, not failed
#
# Steps 2-6 record a failure and go on, so one run measures every row (the
# same driver measures main as the baseline). A step whose precondition is
# missing (no panel frame, no row) stops the run.
#
# A capture raises macOS's capture alert, which takes key from the tree
# (docs/design.md "Keys into an app that takes key"). facet captures too: the
# preview is a ScreenCaptureKit capture, so it is the last asserted step, step
# 6 answers the alert before it asserts, and the fixture turns facet's
# background thumbnail capture off. The one screenshot is the last thing the
# driver does.

PET_OUTSET=24
# Fixture [tree] geometry, top-left origin — where the band's double-click
# must put the panel back.
TREE_X=40 TREE_Y=80 TREE_W=260 TREE_H=360

# take_key — re-send `view --open tree` (idempotent; it re-keys the tree) until
# the last `panelKey` line of the FACET_DEBUG log is `gained`.
take_key() {
  for _ in $(seq 1 5); do
    vm "$GUEST_APP/Contents/MacOS/facet" view --open tree >/dev/null 2>&1
    sleep 1
    app_log | grep 'panelKey ' | tail -1 | grep -q 'gained' && return 0
  done
  return 1
}

# tiled_on <ws> — how many windows facet last tiled on workspace <ws> (its
# FACET_DEBUG `native: tile WS <ws> frames=N` line), or empty.
tiled_on() {
  app_log | sed -nE "s/.*native: tile WS $1 frames=([0-9]+).*/\\1/p" | tail -1
}

tiled() { [ "$(tiled_on "$1")" = "$2" ]; } # <ws> <n>

# hovered_since <n> — facet has logged more than <n> `tree hover` lines.
hovered_since() { [ "$(app_log | grep -c 'tree hover' || true)" -gt "$1" ]; }

# focus_ws <n> — `workspace --focus <n>`, then wait for facet's
# `native: switchWorkspace … -> …` line.
switches() { app_log | grep -c 'native: switchWorkspace ' || true; }
switched_since() { [ "$(switches)" -gt "$1" ]; }
focus_ws() {
  local before; before="$(switches)"
  vm "$GUEST_APP/Contents/MacOS/facet" workspace --focus "$1" >/dev/null 2>&1 || true
  poll 10 switched_since "$before"
}

# seed_windows — red-1 and blue-1 open on Alpha (the active workspace) and
# tile side by side; green-1 opens while Beta is active, so it is adopted
# there and is parked once Alpha is back: Beta holds one window to preview.
#
# Not `window --move-to 2`: it moves the window facet reads as focused, and
# three runs on 2026-12-15 lost it — once `error: window --move-to 2: no
# focused window` (TextEdit's first launch showed its windows only after the
# move), twice dropped without a word (no `native: moveWindow` line, also
# after clicking green-1 first), so green-1 stayed on Alpha.
seed_windows() {
  vm mkdir -p /Users/admin/capsule-seed
  local n
  for n in red-1 blue-1 green-1; do
    vmsh "printf '$n\n' > /Users/admin/capsule-seed/$n.txt"
  done
  for n in red-1 blue-1; do
    vm open -a TextEdit "/Users/admin/capsule-seed/$n.txt"
    sleep 3
  done
  poll 20 tiled 1 2 || say "lab: facet never tiled red-1 | blue-1 on Alpha (last count: $(tiled_on 1))"
  focus_ws 2 || say "lab: no switch to Beta logged"
  vm open -a TextEdit /Users/admin/capsule-seed/green-1.txt
  poll 20 tiled 2 1 || say "lab: facet never tiled green-1 on Beta (last count: $(tiled_on 2))"
  focus_ws 1 || say "lab: no switch back to Alpha logged"
  poll 20 tiled 1 2 || say "lab: Alpha does not tile two windows after the seed (last count: $(tiled_on 1))"
  sleep 2
}

# windows_of <dump> — one "x y w h" line per top-level window of an AX dump.
windows_of() { ax_frames "$1" '^AXWindow'; }

# panel_of <dump> — "x y w h" of the top-level window whose subtree holds the
# Alpha header (the tree panel). Empty when there is none.
panel_of() {
  awk '/^AXWindow/ { window = $0 } tolower($0) ~ /alpha/ && window { print window; exit }' "$1" | ax_frame - .
}

# has_window <dump> <x> <y> <w> <h> — a top-level window within 2 pt of it.
has_window() {
  local f="$1" x="$2" y="$3" w="$4" h="$5" a b c d
  while read -r a b c d; do
    [ $((a - x)) -ge -2 ] && [ $((a - x)) -le 2 ] && [ $((b - y)) -ge -2 ] && [ $((b - y)) -le 2 ] \
      && [ $((c - w)) -ge -2 ] && [ $((c - w)) -le 2 ] && [ $((d - h)) -ge -2 ] && [ $((d - h)) -le 2 ] \
      && return 0
  done < <(windows_of "$f")
  return 1
}

# others_of <dump> <panel x y w h> — the windows that are neither the panel
# nor the pets window riding it.
others_of() {
  local f="$1" px="$2" py="$3" pw="$4" ph="$5" a b c d
  local ex=$((px - PET_OUTSET)) ey=$((py - PET_OUTSET)) ew=$((pw + 2 * PET_OUTSET)) eh=$((ph + 2 * PET_OUTSET))
  while read -r a b c d; do
    [ "$a $b $c $d" = "$px $py $pw $ph" ] && continue
    [ $((a - ex)) -ge -2 ] && [ $((a - ex)) -le 2 ] && [ $((b - ey)) -ge -2 ] && [ $((b - ey)) -le 2 ] \
      && [ $((c - ew)) -ge -2 ] && [ $((c - ew)) -le 2 ] && continue
    echo "$a $b $c $d"
  done < <(windows_of "$f")
}

# preview_up <panel x y w h> — dump facet's windows, and keep those that can be
# the preview in preview-others.txt. The popover is at most 320 pt wide (facet's
# popoverFrame); the width filter keeps a DnD veil left over from step 4
# (>= 400) from passing for it.
preview_up() {
  ax_dump facet preview || return 1
  others_of "$ART/preview.txt" "$@" | awk '$3 <= 320' >"$ART/preview-others.txt"
  [ -s "$ART/preview-others.txt" ]
}

# inventory <dump> <name> — keep every top-level facet window line (role,
# subrole, frame) in $ART/windows-<name>.txt, and say any 500x500 one.
inventory() {
  grep -E '^AXWindow' "$1" >"$ART/windows-$2.txt" 2>/dev/null || true
  if grep -qE ' 500x500$' "$ART/windows-$2.txt"; then
    say "7. ($2) a 500x500 facet window is on screen: $(grep -E ' 500x500$' "$ART/windows-$2.txt" | head -1)"
  fi
}

# te_window <dump> <name> — "x y w h" of TextEdit's window titled <name>.
te_window() { ax_frame "$1" "^AXWindow.* title=\"$2"; }

# front_window_title — the title of TextEdit's frontmost window (AXWindows
# lists front to back), or empty.
front_window_title() {
  ax_dump TextEdit "$1" || return 0
  sed -nE 's/^AXWindow.* title="([^"]*)".*/\1/p' "$ART/$1.txt" | sed -n 1p
}

failed_log() { app_log >"$ART/app.log"; }

# lclick <x> <y> <button> — capsule-click, saying a lost event as the lab's:
# the helper exits non-zero when the window server never took an event
# (exit 4, t-n52k) or the ssh failed. The step's own assert still decides.
lclick() {
  click "$1" "$2" "$3" || say "lab: capsule-click did not get the $3 at $1,$2 to the window server"
}

# last_nav_line — facet's latest key / keyboard-nav line. The tree is passive
# when it is `exitActive` or `panelKey lost`: an act (R12's second click)
# ends in `exitActive` and logs no `panelKey lost` (run 4, 2026-12-15: the
# tree woke on the step-6 click after a "not passive" lab line).
last_nav_line() { app_log | grep -E 'enterActive|exitActive|panelKey (gained|lost)' | tail -1; }
tree_passive() { last_nav_line | grep -qE 'exitActive|panelKey lost'; }

drive() {
  launch_and_wait "/Contents/MacOS/facet" "facet server" "refresh fetched" || return 1
  if ax_dump facet launch; then inventory "$ART/launch.txt" launch; fi

  seed_windows
  summon_until "view --open tree" tree-ax 10 -i "Alpha" || {
    failed_log
    fail "tree never showed the fixture workspaces (see $ART/tree-ax.txt, $ART/app.log)"
    return 1
  }
  say "tree open"

  # --- 1. the tree takes key ------------------------------------------------
  take_key || {
    failed_log
    fail "the tree never held key (see $ART/app.log: panelKey lines)"
    return 1
  }
  say "1. the tree took key"
  ax_dump facet keyed || { fail "AX dump of the keyed tree failed"; return 1; }
  inventory "$ART/keyed.txt" keyed
  local px py pw ph
  read -r px py pw ph <<<"$(panel_of "$ART/keyed.txt")"
  [ -n "$ph" ] || { failed_log; fail "no tree panel frame in the AX dump (see $ART/keyed.txt)"; return 1; }
  say "   panel at ($px,$py) ${pw}x${ph}"

  # --- 2. pets ride the panel and survive deactivation ----------------------
  local ex=$((px - PET_OUTSET)) ey=$((py - PET_OUTSET))
  local ew=$((pw + 2 * PET_OUTSET)) eh=$((ph + 2 * PET_OUTSET))
  if has_window "$ART/keyed.txt" "$ex" "$ey" "$ew" "$eh"; then
    say "2a. the pets window rides the keyed panel at ($ex,$ey) ${ew}x${eh}"
  else
    fail "2a. no pets window at the panel grown by $PET_OUTSET (see $ART/windows-keyed.txt)"
  fi
  # Hand focus to TextEdit: facet leaves keyboard nav and goes inactive.
  # Click the right-hand tile of red-1 | blue-1 (which one it is follows the
  # order facet adopted them in, and it changed between runs): the left
  # tile's centre lies under the panel (and its pets window), so a click
  # there lands on the tree — measured 2026-12-15: it keyed the panel
  # (`treeMouseDown: blank → performDrag`, `panelKey gained`), and in step 6
  # it hit green-1's row and switched to Beta (`focusWindow … green-1.txt`).
  ax_dump TextEdit te-before || { fail "AX dump of TextEdit failed"; return 1; }
  local rx ry rw rh bx by bw bh tex tey
  read -r rx ry rw rh <<<"$(te_window "$ART/te-before.txt" red-1)"
  read -r bx by bw bh <<<"$(te_window "$ART/te-before.txt" blue-1)"
  [ -n "$rh" ] && [ -n "$bh" ] || { failed_log; fail "no red-1 / blue-1 TextEdit window (see $ART/te-before.txt)"; return 1; }
  if [ "$bx" -ge "$rx" ]; then tex=$((bx + bw / 2)) tey=$((by + bh / 2))
  else tex=$((rx + rw / 2)) tey=$((ry + rh / 2)); fi
  lclick "$tex" "$tey" left
  sleep 3
  app_log | grep 'panelKey ' | tail -1 | grep -q 'lost' \
    || say "lab?: the last panelKey line is not 'lost' after clicking TextEdit (front app: $(front_app))"
  ax_dump facet passive || { fail "AX dump of the passive tree failed"; return 1; }
  inventory "$ART/passive.txt" passive
  if has_window "$ART/passive.txt" "$ex" "$ey" "$ew" "$eh"; then
    say "2b. the pets window is still there with facet inactive"
  else
    fail "2b. the pets window went away when facet went inactive (see $ART/windows-passive.txt)"
  fi

  # --- 3. the band ------------------------------------------------------------
  # 3a. drag the band of the PASSIVE panel: the first click must move it.
  local cx=$((px + pw / 2)) cy=$((py + 21)) dx=120 dy=90
  pb drag --from-coords "$cx,$cy" --to-coords "$((cx + dx)),$((cy + dy))" \
          --duration 900 --steps 30 >"$ART/band-drag.out" 2>&1 \
    || say "lab: peekaboo drag returned non-zero (see $ART/band-drag.out)"
  sleep 2
  ax_dump facet band-moved || { fail "AX dump after the band drag failed"; return 1; }
  local mx my mw mh
  read -r mx my mw mh <<<"$(panel_of "$ART/band-moved.txt")"
  if [ -n "$mh" ] && [ $((mx - px - dx)) -ge -6 ] && [ $((mx - px - dx)) -le 6 ] \
       && [ $((my - py - dy)) -ge -6 ] && [ $((my - py - dy)) -le 6 ]; then
    say "3a. a band drag on the passive panel moved it to ($mx,$my)"
  else
    fail "3a. the band drag did not move the passive panel by ($dx,$dy): ($px,$py) → (${mx:-?},${my:-?}) (see $ART/band-moved.txt)"
  fi
  # 3b. double-click the band: back to the fixture's [tree] geometry.
  [ -n "$mh" ] || { mx=$px; my=$py; mw=$pw; }
  # --foreground: with no --app / --pid target peekaboo refuses a background
  # click ("Background click requires --app, --pid, --window-id …").
  pb click --coords "$((mx + mw / 2)),$((my + 21))" --double --foreground >"$ART/band-dbl.out" 2>&1 \
    || say "lab: peekaboo double-click returned non-zero (see $ART/band-dbl.out)"
  sleep 2
  ax_dump facet band-reset || { fail "AX dump after the band double-click failed"; return 1; }
  if [ "$(panel_of "$ART/band-reset.txt")" = "$TREE_X $TREE_Y $TREE_W $TREE_H" ]; then
    say "3b. a double-click on the band put the panel back at [tree] ($TREE_X,$TREE_Y) ${TREE_W}x${TREE_H}"
  else
    fail "3b. after the band double-click the panel is at $(panel_of "$ART/band-reset.txt"), not [tree] (see $ART/band-reset.txt)"
  fi
  read -r px py pw ph <<<"$(panel_of "$ART/band-reset.txt")"
  [ -n "$ph" ] || { failed_log; fail "no tree panel frame after the band steps"; return 1; }
  # 3c. right-click the band of the keyed tree: the desktop menu, Search.
  if take_key; then
    lclick $((px + pw / 2)) $((py + 21)) move
    sleep 1
    lclick $((px + pw / 2)) $((py + 21)) right
    sleep 1
    # The desktop menu's only entry is Search; keyboard selection starts on
    # it, so Return picks it (the tree holds key, so the menu takes keys).
    keys --return
    if ax_wait facet search-open 5 'AXTextField'; then
      say "3c. right-click on the band → desktop menu → Search opened the field"
    else
      fail "3c. the band's right-click menu did not open the search field (see $ART/search-open.txt)"
    fi
    keys --escape
    sleep 1
  else
    fail "3c. the tree did not take key back for the band's right-click"
  fi

  # --- 4. DnD prediction over the tiles -------------------------------------------
  # Move the pointer off the tree (onto the right-hand tile).
  lclick "$tex" "$tey" move
  sleep 2
  ax_dump TextEdit te-tiles || { fail "AX dump of TextEdit failed"; return 1; }
  read -r rx ry rw rh <<<"$(te_window "$ART/te-tiles.txt" red-1)"
  read -r bx by bw bh <<<"$(te_window "$ART/te-tiles.txt" blue-1)"
  # The right-hand tile, by its title bar, onto the centre of the left-hand
  # one. That point lies under the tree panel, so the drag ends with the
  # pointer over the tree: the drop that ended the tree's hover (step 6,
  # docs/design.md). Which of the two windows is on the right differs from
  # run to run; dragging red-1 onto blue-1 wherever they were ended under the
  # tree in about one run of two.
  local fx fy tx ty
  if [ "$rx" -ge "$bx" ]; then
    fx=$((rx + rw / 2)) fy=$((ry + 12)) tx=$((bx + bw / 2)) ty=$((by + bh / 2))
  else
    fx=$((bx + bw / 2)) fy=$((by + 12)) tx=$((rx + rw / 2)) ty=$((ry + rh / 2))
  fi
  echo "red-1=($rx,$ry ${rw}x${rh}) blue-1=($bx,$by ${bw}x${bh}) drag ($fx,$fy) -> ($tx,$ty)" >"$ART/dnd-aim.txt"
  if [ "$tx" -gt "$px" ] && [ "$tx" -lt $((px + pw)) ] && [ "$ty" -gt "$py" ] && [ "$ty" -lt $((py + ph)) ]; then
    say "4. the drag ends at ($tx,$ty), under the tree panel"
  else
    fail "4. the drag ends at ($tx,$ty), off the tree panel at ($px,$py) ${pw}x${ph}: step 6 will not see a drop over the tree"
  fi
  local commits i n f wide
  commits=$(app_log | grep -c 'rwdrag commit' || true)
  # Sample facet's windows from inside the guest until facet logs the
  # commit. facet takes the drag seconds after peekaboo posted it (run 3),
  # and the veil comes only once the cursor is over the target tile, then
  # stays until the release (run 4, 2026-12-15: `rwdrag grab` :19,
  # `dndOverlay show` :25, release and commit :28). A host poll, one ssh
  # round trip and one dump a turn, read three times in those nine seconds
  # and missed it.
  vmsh "rm -f /tmp/capsule-dnd-*; cat >/tmp/capsule-dnd-sampler.sh" <<SAMPLER
end=\$((\$(date +%s) + 30)); i=0
while [ \$(date +%s) -lt \$end ]; do
  i=\$((i + 1))
  { date -u +%T; $AXDUMP facet; } >/tmp/capsule-dnd-s\$i.txt 2>&1
  [ \$(grep -c 'rwdrag commit' /tmp/capsule-app.log) -gt $commits ] && break
  sleep 0.3
done
touch /tmp/capsule-dnd-done
SAMPLER
  vmsh "nohup sh /tmp/capsule-dnd-sampler.sh >/dev/null 2>&1 </dev/null & echo started" >/dev/null
  # The drag itself in the background, slowly, so the overlay can be read
  # mid-drag.
  vmsh "nohup env PEEKABOO_NO_REMOTE=1 PEEKABOO_VISUAL_FEEDBACK=false $PB drag \
        --from-coords $fx,$fy --to-coords $tx,$ty --duration 7000 --steps 70 \
        >/tmp/capsule-dnd.out 2>&1 </dev/null & echo started" >/dev/null
  for i in $(seq 1 40); do
    sleep 1
    vmsh 'test -e /tmp/capsule-dnd-done' && break
  done
  mkdir -p "$ART/dnd-samples"
  vmsh 'cd /tmp && tar cf - capsule-dnd-s*.txt' | tar xf - -C "$ART/dnd-samples" 2>/dev/null || true
  : >"$ART/dnd-samples.txt"
  rm -f "$ART/dnd-mid.txt"
  for n in $(seq 1 200); do
    f="$ART/dnd-samples/capsule-dnd-s$n.txt"
    [ -f "$f" ] || break
    others_of "$f" "$px" "$py" "$pw" "$ph" >"$ART/dnd-mid-others.txt"
    echo "s$n $(head -1 "$f"): $(tr '\n' ';' <"$ART/dnd-mid-others.txt")" >>"$ART/dnd-samples.txt"
    cp "$f" "$ART/dnd-mid.txt"
    wide=$(awk '$3 >= 400' "$ART/dnd-mid-others.txt" | head -1)
    [ -n "$wide" ] && break
  done
  [ -s "$ART/dnd-mid.txt" ] || fail "AX dump mid-drag failed"
  inventory "$ART/dnd-mid.txt" dnd-mid
  local committed=""
  for i in $(seq 1 30); do
    [ "$(app_log | grep -c 'rwdrag commit' || true)" -gt "$commits" ] && { committed=1; break; }
    sleep 1
  done
  [ -n "$committed" ] || say "lab: facet logged no 'rwdrag commit' within 30 s of the overlay check"
  sleep 2
  ax_dump facet dnd-after || fail "AX dump after the drop failed"
  inventory "$ART/dnd-after.txt" dnd-after
  others_of "$ART/dnd-after.txt" "$px" "$py" "$pw" "$ph" >"$ART/dnd-after-others.txt"
  wide=$(awk '$3 >= 400' "$ART/dnd-mid-others.txt" 2>/dev/null | head -1)
  if [ -n "$wide" ]; then
    say "4a. mid-drag the prediction overlay covers the tiles: $wide"
  else
    fail "4a. no wide overlay mid-drag in $(wc -l <"$ART/dnd-samples.txt" | tr -d ' ') samples (see $ART/dnd-samples.txt, $ART/dnd-aim.txt; app.log 'rwdrag')"
  fi
  if awk '$3 >= 400' "$ART/dnd-after-others.txt" | grep -q .; then
    fail "4b. the prediction overlay is still up after the drop (see $ART/windows-dnd-after.txt)"
  else
    say "4b. the prediction overlay went away on release"
  fi

  # --- 5. a row click focuses its window ---------------------------------------
  # facet's R12 (Controller+ActiveMode `activateTreeRow`): the first click on
  # a PASSIVE tree only wakes keyboard nav and parks the cursor on the row;
  # the second click acts. So each row takes two clicks: the first must key
  # the panel and focus nothing, the second must hand key back and bring
  # that TextEdit window to the front. Two windows of one app, each from the
  # other: start with the one that is not TextEdit's front window now (the
  # drag in step 4 fronted the dragged one). (Run 3, 2026-12-15, clicked
  # once after fronting Finder: R12 woke the tree both times, and the
  # Finder window became a third tile on Alpha.)
  local row title gx gy order wakes
  title="$(front_window_title te-front-start)"
  if [[ "$title" == red-1* ]]; then order="blue-1 red-1"; else order="red-1 blue-1"; fi
  tree_passive || say "lab?: the tree is not passive before step 5 (last nav line: $(last_nav_line))"
  for row in $order; do
    ax_dump facet rows-$row || { failed_log; fail "AX dump of the tree rows failed"; return 1; }
    read -r gx gy <<<"$(ax_centre "$ART/rows-$row.txt" -i "$row")"
    [ -n "$gy" ] || { fail "5. no $row row in the tree (see $ART/rows-$row.txt)"; continue; }
    wakes=$(app_log | grep -c 'panelKey gained' || true)
    lclick "$gx" "$gy" left
    sleep 2
    if [ "$(app_log | grep -c 'panelKey gained' || true)" -gt "$wakes" ] && [ "$(front_app)" = "facet" ]; then
      say "5. ($row) the first click woke the passive tree (panelKey gained, facet in front)"
    else
      fail "5. ($row) the first click did not wake the tree: front app '$(front_app)', last panelKey line '$(app_log | grep 'panelKey ' | tail -1)'"
    fi
    lclick "$gx" "$gy" left
    sleep 3
    title="$(front_window_title te-front-$row)"
    if [ "$(front_app)" = "TextEdit" ] && [[ "$title" == "$row"* ]]; then
      say "5. ($row) the second click focused TextEdit's $row window"
    else
      fail "5. ($row) the second click left front app '$(front_app)', TextEdit's front window '$title' (see $ART/te-front-$row.txt)"
    fi
  done

  # --- 6. preview of a parked window ---------------------------------------------
  # The first click is there to raise the capture alert, and the assert is on
  # a second one, after Allow has ended the alert for the clone. The alert
  # takes key from the tree 1.4-3.7 s after the click, and facet then drops the
  # preview, as it does for any app that takes key: polling faster for the
  # preview of the first click only races the alert.
  #
  # The preview follows the hovered row, else the keyboard cursor. The hover is
  # asserted on facet's `tree hover` line. Two things ended it for the rest of
  # the run, each until a facet fix: opening the search field in step 3, and
  # dropping a window with the pointer over the tree in step 4
  # (docs/design.md). The pointer has not left the tree since that drop (step
  # 5 clicks rows), and leaving it would bring a lost hover back, so the moves
  # here stay inside the row. There are up to three of them: a single
  # synthetic move inside a panel of an inactive app can go to the active app
  # with nothing wrong (docs/design.md). The preview's
  # asserted source is the cursor: a click on green-1's row of the passive tree
  # wakes it and parks the cursor there (R12, see step 5), and the cursor on a
  # window of the inactive workspace previews it.
  tree_passive || say "lab?: the tree is not passive before step 6 (last nav line: $(last_nav_line))"
  ax_dump facet rows || { failed_log; fail "AX dump of the tree rows failed"; return 1; }
  read -r gx gy <<<"$(ax_centre "$ART/rows.txt" -i green-1)"
  if [ -z "$gy" ]; then
    fail "6. no green-1 row in the tree (is it on Beta? see $ART/rows.txt, $ART/app.log)"
  else
    local hovers nudge moves=0
    hovers=$(app_log | grep -c 'tree hover' || true)
    for nudge in 0 4 -4; do
      lclick $((gx + nudge)) "$gy" move
      moves=$((moves + 1))
      poll 3 hovered_since "$hovers" && break
    done
    if hovered_since "$hovers"; then
      say "6. after step 3's search and step 4's drop over the tree, a pointer move over green-1 reached the tree's hover (move $moves of 3)"
    else
      fail "6. three pointer moves over green-1 logged no 'tree hover', after step 3 opened and closed the search field and step 4 dropped a window with the pointer over the tree"
    fi
    lclick "$gx" "$gy" left
    answer_capture_alert || { failed_log; return 1; }
    # Hand key back to TextEdit: a click on a row of a tree that holds key acts
    # on the row, and the tree may hold key here (the alert came before the
    # click, or not at all).
    lclick "$tex" "$tey" left
    poll 10 tree_passive || say "lab?: the tree is not passive before the second click (last nav line: $(last_nav_line))"
    lclick "$gx" "$gy" left
    # The capture can take seconds in the guest.
    poll 10 preview_up "$px" "$py" "$pw" "$ph"
    [ -s "$ART/preview.txt" ] || { fail "AX dump during the preview failed"; return 1; }
    inventory "$ART/preview.txt" preview
    if [ -s "$ART/preview-others.txt" ]; then
      say "6. the cursor on green-1 (Beta) showed the preview overlay: $(head -1 "$ART/preview-others.txt")"
    else
      # facet's FACET_DEBUG trace splits the miss: `preview: request` (a
      # target after the dwell), `capture wid=` (skipped or not listed),
      # `capture failed` (SCK refused), `previewOverlay show` (the overlay
      # was ordered front).
      fail "6. no preview overlay with the cursor on green-1 (see $ART/windows-preview.txt; in $ART/app.log: $(app_log | grep -cE 'preview: request|capture wid=|capture failed|previewOverlay show') preview/capture lines)"
    fi
  fi

  # --- 7. inventory at the end, then the screenshot ------------------------------
  if ax_dump facet end; then inventory "$ART/end.txt" end; fi
  app_log >"$ART/app.log"
  vm "$GUEST_APP/Contents/MacOS/facet" view --open tree >/dev/null 2>&1 || true
  sleep 2
  snap_bonus facet-shell

  [ "${VERDICT:-0}" = 0 ]
}
