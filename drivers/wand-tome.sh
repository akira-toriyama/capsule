#!/usr/bin/env bash
# capsule driver: wand — the tome panel, in every look it has.
#
# Sourced by verify.sh, which has already cloned a consented VM, shared
# the host-built Wand.app read-only, and installed fixtures/wand-tome.toml
# as the guest's ~/.config/wand/config.toml. Everything below runs on the
# HOST and reaches the guest through verify.sh's helpers.
#
#   1. the gate of the 2026-08-03 bring-up and of wand#128: a middle-click
#      opens the tome, AX lists the fixture's rows, a right-click on a row
#      opens the themed context menu, and Delete drops that row, and only
#      that row, from the live panel.
#   2. one look after another, each a config save, a fresh panel, a film and
#      an AX dump: the child panel, a `dynamic` row, the two toolbars, a DnD
#      sort, the borders, the line-pets, the open and close animations, and
#      `wand tome --open`. AX gates what a look lists. Nothing judges the
#      pictures: they are there to compare two builds of wand by eye, at the
#      same places and with the same configs on every run (docs/design.md
#      §Films of a gesture).
#
# What differs between two runs on purpose: an animated look is caught at
# another phase.

# The panel's top left corner is the pointer: a point of the white TextEdit
# window, with room for the panel, its child panel and their shadows.
AT_X=300 AT_Y=130
AT="$AT_X,$AT_Y"
REGION=280,110,560,420
# Over TextEdit too, and clear of every panel: a click there closes the tome.
AWAY="900 640"

# ax_frame <ax-listing> <label> -> "x y w h" of the first element whose line
# carries <label> and a frame; exit 1 when none does.
ax_frame() {
  grep -m1 -- "$2" "$1" | sed -nE 's/.* at \(([0-9]+),([0-9]+)\) ([0-9]+)x([0-9]+).*/\1 \2 \3 \4/p' | grep .
}

# ax_centre "x y w h" -> "cx cy" (integer centre of the frame).
ax_centre() {
  local x y w h
  read -r x y w h <<<"$1"
  echo "$((x + w / 2)) $((y + h / 2))"
}

# tome_config <keys of [tome]> <tables> — save the fixture with those keys in
# place of its theme, and the tables after it.
tome_config() {
  { KEYS="$1" awk '/^theme = /{ print ENVIRON["KEYS"]; next } 1' "$FIXTURE"; printf '\n%s\n' "$2"; } \
    | reconfig 'controller: reload \('
}

# look <name> <keys of [tome]> <tables> <guest-snippet> <mark>+<ms>… — that
# config, a fresh panel, the snippet 0.4 s after the click that opened it, the
# film, and $ART/<name>.txt with the AX dump of what is open then. The click's
# marks are down and up: its hold is dropped, because a film keeps the first
# mark of a name and the snippet may drag too. The panel is closed again.
look() {
  local name="$1" keys="$2" tables="$3" snippet="$4"; shift 4
  tome_config "$keys" "$tables" || return 1
  film "$name" "$REGION" "\"\$CLICK\" drag middle $AT | grep -v hold; sleep 0.4; $snippet" "$@"
  ax_dump Wand "$name" || fail "$name: capsule-ax-dump Wand failed (see $ART/$name.err)"
  click $AWAY left
}

# hover "<x> <y>" <mark> — a guest snippet: the pointer goes there, then the mark.
hover() { printf '"$CLICK" %s move; mark %s;' "$1" "$2"; }

list_and_delete() {
  click "$AT_X" "$AT_Y" middle
  sleep 2

  # AX tier (the human-zero-forever signal). ax_dump raw-walks the AX
  # tree via capsule-ax-dump: peekaboo's `see --app` cannot target the
  # tome (non-activating NSPanel, layer != 0, filtered out of its
  # window pipeline), and its inspect-ui is blind to SwiftUI subtrees
  # elsewhere in the family — one walker covers both.
  ax_dump Wand tome-ax || { fail "capsule-ax-dump Wand failed (see $ART/tome-ax.err)"; return 1; }
  assert_labels "$ART/tome-ax.txt" "tome panel is missing fixture rows" \
    '"Alpha"' '"Beta"' '"Sort"' '"ROWS"' '"Cut"' '"Caption"' '"✓ Checked"' '"– Mixed"' '"Bell"' '"Lines"' || return 1
  say "tome panel open — AX lists the fixture's rows"

  # wand#128 — row context menu. Coordinates come from the AX listing
  # itself (`… value="Alpha" at (x,y) wxh`), never from the fixture: the
  # panel anchors on the cursor and its rows lay out from the font size,
  # so a hard-coded offset would silently drift with either.
  local alpha delete
  alpha=$(ax_frame "$ART/tome-ax.txt" '"Alpha"') || { fail "Alpha row has no AX frame (see $ART/tome-ax.txt)"; return 1; }
  click $(ax_centre "$alpha") right
  sleep 2
  ax_dump Wand tome-ax-menu || { fail "capsule-ax-dump Wand failed after right-click (see $ART/tome-ax-menu.err)"; return 1; }
  assert_labels "$ART/tome-ax-menu.txt" "row context menu did not open (wand#128)" \
    '"Delete"' || return 1
  say "row context menu open — AX lists Delete"
  snap_bonus tome-context-menu

  delete=$(ax_frame "$ART/tome-ax-menu.txt" '"Delete"') || { fail "Delete entry has no AX frame (see $ART/tome-ax-menu.txt)"; return 1; }
  click $(ax_centre "$delete") left
  sleep 2
  ax_dump Wand tome-ax-after || { fail "capsule-ax-dump Wand failed after Delete (see $ART/tome-ax-after.err)"; return 1; }
  if grep -q '"Alpha"' "$ART/tome-ax-after.txt"; then
    fail "Alpha is still listed after Delete (see $ART/tome-ax-after.txt)"
    return 1
  fi
  assert_labels "$ART/tome-ax-after.txt" "Delete took rows other than Alpha with it" \
    '"Beta"' '"Sort"' '"Lines"' || return 1
  say "Delete hid Alpha — AX lists the other rows only"
  click $AWAY left
}

surfaces() {
  # Where the rows are, on the default look. Every list look at font-size 13
  # without line-pets lays out the same way.
  look tome-list 'theme = "system"' "" "" up+600
  local list="$ART/tome-list.txt" alpha beta sort_ bell lines
  alpha=$(ax_frame "$list" '"Alpha"') && beta=$(ax_frame "$list" '"Beta"') \
    && sort_=$(ax_centre "$(ax_frame "$list" '"Sort"')") && bell=$(ax_centre "$(ax_frame "$list" '"Bell"')") \
    && lines=$(ax_centre "$(ax_frame "$list" '"Lines"')") \
    || { fail "the default tome is missing rows (see $list)"; return 1; }

  # --- child panels -----------------------------------------------------------
  look tome-child 'theme = "system"' "" "$(hover "$sort_" child)" child+600
  assert_labels "$ART/tome-child.txt" "the folder's child panel is missing rows" '"By Name"' '"By Date"'
  look tome-badge-chip-off 'theme = "system"' $'[tome.row]\nshortcut-badge = false\nicon-chip = false' \
    "$(hover "$sort_" child)" child+600
  assert_labels "$ART/tome-badge-chip-off.txt" "the folder's child panel is missing rows" '"By Name"' '"By Date"'
  # `bounce` on a plain row, then on the `dynamic` one, which opens its lines.
  look tome-dynamic 'theme = "system"' "" "$(hover "$bell" plain) sleep 0.8; $(hover "$lines" dynamic)" \
    plain+60 plain+130 plain+200 plain+700 dynamic+60 dynamic+130 dynamic+200 dynamic+700
  assert_labels "$ART/tome-dynamic.txt" "the dynamic row's child panel is missing its lines" '"Line one"' '"Line two"'

  # --- the toolbars -----------------------------------------------------------
  # A toolbar button has no AX label. The third one is the folder: 4 pt of
  # inset, then 34 pt buttons 2 pt apart.
  look tome-toolbar $'theme = "system"\nlayout = "toolbar"' "" "$(hover "$((AT_X + 93)) $((AT_Y + 21))" child)" up+350 child+600
  assert_labels "$ART/tome-toolbar.txt" "the toolbar's folder did not open its child panel" '"By Name"' '"By Date"'
  REGION=280,110,744,420 look tome-labeled-toolbar-root $'theme = "system"\nlayout = "labeled-toolbar"' "" "" up+600
  assert_labels "$ART/tome-labeled-toolbar-root.txt" "the labeled toolbar is missing entries" '"Alpha"' '"Sort"' '"Lines"'
  local pill
  pill=$(ax_frame "$ART/tome-labeled-toolbar-root.txt" '"Sort"') \
    && REGION=280,110,744,420 look tome-labeled-toolbar $'theme = "system"\nlayout = "labeled-toolbar"' "" "$(hover "$(ax_centre "$pill")" child)" child+600 \
    && assert_labels "$ART/tome-labeled-toolbar.txt" "the labeled toolbar's folder did not open its child panel" '"By Name"' '"By Date"'

  # --- DnD sort: Alpha onto the lower half of Beta ----------------------------
  # The first drag of a process can take over half a second to draw itself.
  local ax ay bx by bw bh
  read -r ax ay <<<"$(ax_centre "$alpha")"; read -r bx by bw bh <<<"$beta"
  look tome-dnd 'theme = "system"' "" \
    "\"\$CLICK\" drag left $ax,$ay $ax,$((ay + 10)) $((ax + 20)),$((by + bh)) hold=2 | sed 's/down/grab/; s/up/drop/'" \
    hold+1800 drop+800
  alpha=$(ax_frame "$ART/tome-dnd.txt" '"Alpha"') && beta=$(ax_frame "$ART/tome-dnd.txt" '"Beta"') || { fail "a row went missing in the DnD sort (see $ART/tome-dnd.txt)"; return 1; }
  if [ "$(cut -d' ' -f2 <<<"$alpha")" -gt "$(cut -d' ' -f2 <<<"$beta")" ]; then
    say "DnD sort moved Alpha below Beta"
  else
    fail "Alpha is not below Beta after the DnD sort (see $ART/tome-dnd.txt)"
  fi

  # --- decoration, themes, size, animation ------------------------------------
  local v
  for v in terminal neon splatoon mono vapor chomp; do
    look "tome-border-$v" 'theme = "system"' "[tome.decoration.border]"$'\n'"effect = \"$v\"" "" up+600
  done
  look tome-border-rainbow 'theme = "system"' $'[tome.decoration.border]\neffect = "rainbow"\nwidth = 4' "" up+600 up+1600
  look tome-pets 'theme = "system"' $'[tome.decoration]\nline-pets = ["chomp", "ghost"]' \
    "$(hover "$((AT_X + 60)) $(($(cut -d' ' -f2 <<<"$sort_") + 14))" child)" up+350 child+600 child+1100
  look tome-shadow 'theme = "system"' $'[tome.decoration]\nshadow = true' "" up+600
  look tome-theme-dracula 'theme = "dracula"' "" "$(hover "$sort_" child)" child+600
  REGION=280,110,560,560 look tome-font-20 'theme = "system"' $'[tome.row]\nfont-size = 20' "" up+600
  for v in fade pop; do
    look "tome-anim-$v" 'theme = "system"' "[tome.animation]"$'\n'"open = \"$v\""$'\n'"close = \"$v\"" \
      "\"\$CLICK\" drag left ${AWAY/ /,} | sed 's/down/close/; s/up/closed/'" \
      down+40 down+80 down+120 down+300 close+40 close+80 close+300
  done

  # --- wand tome --open: Cocoa coordinates, so y counts from the bottom -------
  vmsh 'cat >/tmp/items.toml' <<'ITEMS'
[tome]
layout = "list"

[[tome.cursor.item]]
name = "From the caller"
icon = "SF:tray.and.arrow.down"
action-type = "shell"
action-cmd = "echo caller"

[[tome.cursor.item]]
name = "Its child"
group = ["Its folder"]
action-type = "shell"
action-cmd = "echo child"
ITEMS
  tome_config 'theme = "system"' "" && vm open -a TextEdit
  film tome-open "$REGION" \
    "'$GUEST_APP/Contents/MacOS/$EXE' tome --open --items /tmp/items.toml --at $AT_X $((768 - AT_Y)) && mark sent" sent+800
  ax_dump Wand tome-open || fail "capsule-ax-dump Wand failed after tome --open (see $ART/tome-open.err)"
  assert_labels "$ART/tome-open.txt" "wand tome --open did not show the caller's entries" '"From the caller"' '"Its folder"'
  click $AWAY left
}

drive() {
  # The tap verdict, asserted rather than assumed. wand logs one line per
  # tap, the tome tap last. On 2026-12-13 a single read 3 s after the
  # process appeared found the log empty while the guest's log later
  # held both tap lines, so a check for "tapCreate failed" alone passed
  # on an empty log. Wait until a tap reports, then require that the
  # tome tap installed.
  launch_and_wait "/Contents/MacOS/wand" "wand" "tome-tap: installed|tapCreate failed" || return 1
  app_log >"$ART/app.log"
  if grep -q "tapCreate failed" "$ART/app.log"; then
    fail "event tap refused — the ssh-context AX grant did not reach wand (see $ART/app.log)"
    return 1
  fi
  grep -q "tome-tap: installed" "$ART/app.log" || {
    fail "wand never reported its tome tap (see $ART/app.log)"
    return 1
  }

  backdrop 40 60 940 620 && film_setup || return 1
  list_and_delete || return 1
  surfaces
  app_log >"$ART/app.log"
  say "$(find "$ART" -name 'tome-*.png' | grep -c .) pictures: $(sed -nE 's/.*\.png ([0-9]+x[0-9]+ px, scale [0-9.]+),.*/\1/p' "$ART/tome-list.film" | head -1)"

  vm pkill -f "/Contents/MacOS/wand" >/dev/null 2>&1 || true
  return 0
}
