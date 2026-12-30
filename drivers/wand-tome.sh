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
#   2. the ends of Delete, on a tome of two entries: a group without entries is
#      gone, and so is a panel without rows.
#   3. a click on an entry of the list and of the toolbar runs its action.
#   4. one look after another, each a config save, a fresh panel, a film and
#      an AX dump: the row under the pointer, the child panel, a `dynamic`
#      row, the two toolbars, a DnD sort, the borders, the line-pets, the open
#      and close animations, and `wand tome --open`. AX gates what a look
#      lists. Nothing judges the pictures: they are there to compare two
#      builds of wand by eye, at the same places and with the same configs on
#      every run (docs/design.md §Films of a gesture).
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
# A tome in an AX dump. The overlay of a cast is an AXSystemDialog too, at
# (0,0), and is always there.
TOME='AXSystemDialog at \([1-9]'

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
  # tree via capsule-ax-dump: the tome is a non-activating NSPanel (layer
  # != 0), which peekaboo's `see --app` filters out.
  ax_dump Wand tome-ax || { fail "capsule-ax-dump Wand failed (see $ART/tome-ax.err)"; return 1; }
  assert_labels -i "$ART/tome-ax.txt" "tome panel is missing fixture rows" \
    '"Alpha"' '"Beta"' '"Sort"' '"Rows"' '"Cut"' '"Caption"' '"✓ Checked"' '"– Mixed"' '"Bell"' '"Lines"' || return 1
  say "tome panel open — AX lists the fixture's rows"

  # wand#128 — row context menu. Coordinates come from the AX listing
  # itself (`… value="Alpha" at (x,y) wxh`), never from the fixture: the
  # panel anchors on the cursor and its rows lay out from the font size,
  # so a hard-coded offset would silently drift with either.
  local at
  at=$(ax_centre "$ART/tome-ax.txt" '"Alpha"') || { fail "Alpha row has no AX frame (see $ART/tome-ax.txt)"; return 1; }
  click $at right
  sleep 2
  ax_dump Wand tome-ax-menu || { fail "capsule-ax-dump Wand failed after right-click (see $ART/tome-ax-menu.err)"; return 1; }
  assert_labels "$ART/tome-ax-menu.txt" "row context menu did not open (wand#128)" \
    '"Delete"' || return 1
  say "row context menu open — AX lists Delete"
  snap_bonus tome-context-menu

  at=$(ax_centre "$ART/tome-ax-menu.txt" '"Delete"') || { fail "Delete entry has no AX frame (see $ART/tome-ax-menu.txt)"; return 1; }
  # Where Delete is, seen from the click that opened the menu.
  read -r DELETE_DX DELETE_DY < <(paste -d' ' <(ax_centre "$ART/tome-ax.txt" '"Alpha"') <(echo "$at") \
    | awk '{ print $3 - $1, $4 - $2 }')
  click $at left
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

# entry_runs <artifact-name> <label> — a click on that entry of the open tome runs
# its action, once, and closes the tome.
entry_runs() {
  local at runs
  ax_wait Wand "$1" 5 "$2" && at=$(ax_centre "$ART/$1.txt" "$2") \
    || { fail "$1: no entry $2 to click (see $ART/$1.txt)"; return 1; }
  runs=$(count_log 'dispatch\.shell')
  click $at left
  ax_wait Wand "$1" 5 ! -E "$TOME" || { fail "$1: the tome is open after a click on $2 (see $ART/$1.txt)"; return 1; }
  if [ "$(count_log 'dispatch\.shell')" = "$((runs + 1))" ]; then
    say "$1: a click on $2 ran its action and closed the tome"
  else
    fail "$1: a click on $2 did not run its action once (see $ART/app.log)"
  fi
}

# delete_row <artifact-name> <label> — Delete on that row of the open tome. The
# AX tree after it is in $ART/<name>.txt.
delete_row() {
  local at
  ax_wait Wand "$1" 5 "$2" && at=$(ax_centre "$ART/$1.txt" "$2") \
    || { fail "$1: no row $2 to delete (see $ART/$1.txt)"; return 1; }
  click $at right
  ax_wait Wand "$1" 5 '"Delete"' && at=$(ax_centre "$ART/$1.txt" '"Delete"') \
    || { fail "$1: no context menu on $2 (see $ART/$1.txt)"; return 1; }
  click $at left
  ax_wait Wand "$1" 5 ! '"Delete"' || { fail "$1: the context menu on $2 is still up (see $ART/$1.txt)"; return 1; }
}

# A group whose last entry is deleted is not in the next tome. Without its last
# row the tome itself is gone, header and all, and the next click opens none.
delete_to_the_end() {
  { sed '/^\[\[/,$d' "$FIXTURE"; cat <<'ITEMS'; } | reconfig 'controller: reload \(' || return 1
[[tome.cursor.item]]
name = "Solo"
action-type = "shell"
action-cmd = "echo solo"

[[tome.cursor.item]]
name = "Twig"
group = ["Box"]
action-type = "shell"
action-cmd = "echo twig"
ITEMS
  local at name=tome-delete-group
  click $AT_X $AT_Y middle
  ax_wait Wand "$name" 5 '"Box"' && at=$(ax_centre "$ART/$name.txt" '"Box"') \
    || { fail "the tome does not list the group Box (see $ART/$name.txt)"; return 1; }
  click $at move
  delete_row "$name" '"Twig"' || return 1
  click $AWAY left
  click $AT_X $AT_Y middle
  if ax_wait Wand "$name-again" 5 '"Solo"' && ! grep -qE '"(Box|Twig)"' "$ART/$name-again.txt"; then
    say "a group without entries is not in the next tome"
  else
    fail "the group Box is in the next tome, without entries (see $ART/$name-again.txt)"; return 1
  fi
  name=tome-delete-all
  delete_row "$name" '"Solo"' || return 1
  click $AT_X $AT_Y middle
  if ax_wait Wand "$name" 5 ! -E "$TOME" && sleep 1 && ax_dump Wand "$name-again" \
     && ! grep -qE "$TOME" "$ART/$name-again.txt"; then
    say "a tome without rows closes, and does not open again"
  else
    fail "a tome without rows is still open (see $ART/$name.txt, $ART/$name-again.txt)"
  fi
}

surfaces() {
  # Where the rows are, on the default look. Every list look at font-size 13
  # without line-pets lays out the same way.
  look tome-list 'theme = "system"' "" "" up+600
  local list="$ART/tome-list.txt" alpha beta sort_ bell lines
  alpha=$(ax_centre "$list" '"Alpha"') && beta=$(ax_frame "$list" '"Beta"') \
    && sort_=$(ax_centre "$list" '"Sort"') && bell=$(ax_centre "$list" '"Bell"') \
    && lines=$(ax_centre "$list" '"Lines"') \
    || { fail "the default tome is missing rows (see $list)"; return 1; }

  # --- the row under the pointer ----------------------------------------------
  # A symbol, a shortcut and a subtitle. Under `splatoon` each row has an ink of
  # its own, so more rows show more of them.
  local v rows
  rows="$(for v in Alpha Cut Caption; do hover "$(ax_centre "$list" "$v\"")" "$v"; echo ' sleep 0.5;'; done)"
  look tome-hover 'theme = "system"' "" "$rows" Alpha+300 Cut+300 Caption+300
  rows="$(for v in Alpha Beta Cut Caption Checked Mixed Bell; do hover "$(ax_centre "$list" "$v\"")" "$v"; echo ' sleep 0.5;'; done)"
  look tome-theme-splatoon 'theme = "splatoon"' "" "$rows" \
    Alpha+300 Beta+300 Cut+300 Caption+300 Checked+300 Mixed+300 Bell+300

  # --- child panels -----------------------------------------------------------
  look tome-child 'theme = "system"' "" "$(hover "$sort_" child)" child+600
  assert_labels "$ART/tome-child.txt" "the folder's child panel is missing rows" '"By Name"' '"By Date"'
  look tome-badge-chip-off 'theme = "system"' $'[tome.row]\nshortcut-badge = false\nicon-chip = false' \
    "$(hover "$sort_" child)" child+600
  assert_labels "$ART/tome-badge-chip-off.txt" "the folder's child panel is missing rows" '"By Name"' '"By Date"'
  if grep -q '"⇧⌘N"' "$ART/tome-child.txt" && ! grep -qE '"(⇧⌘N|⌘X)"' "$ART/tome-badge-chip-off.txt"; then
    say "shortcut-badge = false holds in the child panel too"
  else
    fail "the shortcut badges do not follow shortcut-badge (see $ART/tome-child.txt, $ART/tome-badge-chip-off.txt)"
  fi
  # `bounce` on a plain row, then on the `dynamic` one, which opens its lines.
  look tome-dynamic 'theme = "system"' "" "$(hover "$bell" plain) sleep 0.8; $(hover "$lines" dynamic)" \
    plain+60 plain+130 plain+200 plain+700 dynamic+60 dynamic+130 dynamic+200 dynamic+700
  assert_labels "$ART/tome-dynamic.txt" "the dynamic row or its child panel is incomplete" '"a dynamic row"' '"Line one"' '"Line two"'

  # --- the toolbars -----------------------------------------------------------
  look tome-toolbar-root $'theme = "system"\nlayout = "toolbar"' "" "" up+350
  local button
  button=$(ax_centre "$ART/tome-toolbar-root.txt" '"Sort"') || { fail "the toolbar has no button Sort (see $ART/tome-toolbar-root.txt)"; return 1; }
  look tome-toolbar $'theme = "system"\nlayout = "toolbar"' "" "$(hover "$button" child)" child+600
  # The name of a button, which only its tooltip shows.
  local x y; read -r x y <<<"$button"
  look tome-toolbar-tooltip $'theme = "system"\nlayout = "toolbar"' "" "$(hover "$((x - 36)) $y" name) sleep 0.3; $(hover "$((x - 34)) $y" still)" still+3000
  assert_labels "$ART/tome-toolbar.txt" "the toolbar's folder did not open its child panel" '"By Name"' '"By Date"'
  REGION=280,110,744,420 look tome-labeled-toolbar-root $'theme = "system"\nlayout = "labeled-toolbar"' "" "" up+600
  assert_labels "$ART/tome-labeled-toolbar-root.txt" "the labeled toolbar is missing entries" '"Alpha"' '"Sort"' '"Lines"'
  button=$(ax_centre "$ART/tome-labeled-toolbar-root.txt" '"Sort"') \
    && REGION=280,110,744,420 look tome-labeled-toolbar $'theme = "system"\nlayout = "labeled-toolbar"' "" "$(hover "$button" child)" child+600 \
    && assert_labels "$ART/tome-labeled-toolbar.txt" "the labeled toolbar's folder did not open its child panel" '"By Name"' '"By Date"'

  # --- DnD sort: Alpha onto the lower half of Beta ----------------------------
  # 4 pt above the lower edge: the edge itself is already the next row, which
  # draws the insertion line at its own top.
  # The first drag of a process can take over half a second to draw itself.
  local ax ay bx by bw bh
  read -r ax ay <<<"$alpha"; read -r bx by bw bh <<<"$beta"
  look tome-dnd 'theme = "system"' "" \
    "\"\$CLICK\" drag left $ax,$ay $ax,$((ay + 10)) $((ax + 20)),$((by + bh - 4)) hold=2 | sed 's/down/grab/; s/up/drop/'" \
    hold+1800 drop+800
  alpha=$(ax_frame "$ART/tome-dnd.txt" '"Alpha"') && beta=$(ax_frame "$ART/tome-dnd.txt" '"Beta"') || { fail "a row went missing in the DnD sort (see $ART/tome-dnd.txt)"; return 1; }
  if [ "$(cut -d' ' -f2 <<<"$alpha")" -gt "$(cut -d' ' -f2 <<<"$beta")" ]; then
    say "DnD sort moved Alpha below Beta"
  else
    fail "Alpha is not below Beta after the DnD sort (see $ART/tome-dnd.txt)"
  fi

  # The same in the child panel, which then has to open again in the new order
  # (projects t-d847).
  read -r ax ay < <(ax_centre "$ART/tome-child.txt" '"By Name"')
  read -r _ by _ bh < <(ax_frame "$ART/tome-child.txt" '"By Date"')
  look tome-child-dnd 'theme = "system"' "" \
    "$(hover "$sort_" child) sleep 0.6; \"\$CLICK\" drag left $ax,$ay $ax,$((ay + 10)) $((ax + 20)),$((by + bh - 4)) hold=1 | sed 's/down/grab/; s/up/drop/'; sleep 1; \
     $(hover "$bell" away) sleep 0.6; $(hover "$sort_" again)" drop+600 away+400 again+600
  ax=$(ax_frame "$ART/tome-child-dnd.txt" '"By Name"') && bx=$(ax_frame "$ART/tome-child-dnd.txt" '"By Date"') \
    || { fail "a row went missing in the child panel's DnD sort (see $ART/tome-child-dnd.txt)"; return 1; }
  if [ "$(cut -d' ' -f2 <<<"$ax")" -gt "$(cut -d' ' -f2 <<<"$bx")" ]; then
    say "a DnD sort in a child panel is still there when it opens again"
  else
    fail "the child panel opened again in its old order (see $ART/tome-child-dnd.txt)"
  fi

  # --- decoration, themes, size, animation ------------------------------------
  for v in terminal neon splatoon mono vapor chomp; do
    look "tome-border-$v" 'theme = "system"' "[tome.decoration.border]"$'\n'"effect = \"$v\"" "" up+600
  done
  look tome-border-rainbow 'theme = "system"' $'[tome.decoration.border]\neffect = "rainbow"\nwidth = 4' "" up+600 up+1600
  look tome-pets 'theme = "system"' $'[tome.decoration]\nline-pets = ["chomp", "ghost"]' \
    "$(hover "$((AT_X + 60)) $(($(cut -d' ' -f2 <<<"$sort_") + 14))" child)" up+350 child+600 child+1100
  # Delete with the pets on their way: they keep to the edge of the smaller
  # panel. After 3 s they are on the lower edge, the one that moves: on the upper
  # one, pets that went round the old edge would look the same. Everything is
  # 14 pt further in, for the pets' margin.
  read -r ax ay < <(ax_centre "$list" '"Alpha"')
  look tome-pets-delete 'theme = "system"' $'[tome.decoration]\nline-pets = ["chomp", "ghost"]' \
    "sleep 3; \"\$CLICK\" $((ax + 14)) $((ay + 14)) right; sleep 0.6; mark before; \"\$CLICK\" $((ax + 14 + DELETE_DX)) $((ay + 14 + DELETE_DY)) left; mark deleted" \
    before+0 deleted+60 deleted+300 deleted+900 deleted+1700 deleted+2500
  look tome-shadow 'theme = "system"' $'[tome.decoration]\nshadow = true' "" up+600
  look tome-theme-dracula 'theme = "dracula"' "" "$(hover "$sort_" child)" up+350 child+600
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
  # Nothing would keep a delete for the caller's next tome.
  local at
  at=$(ax_centre "$ART/tome-open.txt" '"From the caller"') && click $at right && sleep 2
  ax_dump Wand tome-open-right-click || fail "capsule-ax-dump Wand failed (see $ART/tome-open-right-click.err)"
  assert_labels "$ART/tome-open-right-click.txt" "a right-click closed the caller's tome" '"From the caller"'
  if grep -q '"Delete"' "$ART/tome-open-right-click.txt"; then
    fail "wand tome --open has a row context menu (see $ART/tome-open-right-click.txt)"
  else
    say "wand tome --open has no row context menu"
  fi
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
  delete_to_the_end
  # As the first click on a panel of an app that is never active.
  tome_config 'theme = "system"' "" && click $AT_X $AT_Y middle && entry_runs tome-click-list '"Beta"'
  tome_config $'theme = "system"\nlayout = "toolbar"' "" && click $AT_X $AT_Y middle \
    && entry_runs tome-click-toolbar '"Beta"'
  surfaces
  app_log >"$ART/app.log"
  # A main thread that stands still for about a second makes macOS switch a tap
  # off, and the button then reaches the app. A loaded host does that as well,
  # so it is said and does not fail the run.
  local off; off=$(grep -c 're-enabled after disable' "$ART/app.log" || true)
  [ "$off" = 0 ] || say "lab: macOS switched an event tap of wand off $off times (host load:$(sysctl -n vm.loadavg | tr -d '{}'); see $ART/app.log)"
  say "$(find "$ART" -name 'tome-*.png' | grep -c .) pictures: $(sed -nE 's/.*\.png ([0-9]+x[0-9]+ px, scale [0-9.]+),.*/\1/p' "$ART/tome-list.film" | head -1)"

  return 0
}
