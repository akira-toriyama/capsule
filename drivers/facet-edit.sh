#!/usr/bin/env bash
# capsule driver: facet — the two inline editors, end to end.
#
# Sourced by verify.sh (helpers: vm, vmsh, pb, click, launch_and_wait,
# ax_wait, ax_dump, assert_labels, snap_bonus, app_log, fail, say).
#
# facet t-2d89 rebuilt the tag editor and the section rename editor on sill
# parts. Each step below exercises one thing the rebuild could break, and
# each assert reads the guest's AX tree (capsule-ax-dump), never pixels:
#
#   tag editor, manage mode (`t`)
#     1. it opens as a key window over the tree       — the sill window shell
#     2. typing filters the rows                      — the IME field + binding
#     3. a right-click on a row opens Rename / Delete — the list's secondary click
#     4. Rename fills the field ALL SELECTED, so typing replaces the old name
#                                                     — the field handle
#     5. Return commits, Esc closes                   — the field's key seams
#   section rename (tree header right-click ▸ Rename)
#     6. the field opens with the label selected; typing + Return renames the
#        workspace in the tree                        — the same parts, second panel
#   both
#     7. no system window took key from an editor     — the one-time-code
#        AutoFill opt-out in facet's Info.plist (docs/design.md, "Keys into
#        an app that takes key"); read from the app log, so a popup that
#        happened to give key back before the next click still fails
#
# Nothing asserted follows a screenshot. A capture raises macOS's "bypass the
# system private window picker" alert 10-16 s later, the alert takes focus,
# and facet's editors hide when facet goes inactive: gate runs 3-5 lost a key
# or the whole editor that way (docs/design.md, "Keys into an app that takes
# key"). The screenshots are taken last, by shoot_editors.
#
# Keys go through `keys` (peekaboo in-process, visual feedback off) and the
# pointer through capsule-click: one less process that could take focus while
# a key is in flight. That is caution, not a measured fix — the losses line
# up with the capture alert.
#
# IME (Japanese conversion) is not driven here: the guest has no input
# method to compose with. The kit's own tests pin that (sill#245).

# summon_tree — `--view tree` is fire-and-forget over the DNC; re-send it.
summon_tree() {
  for _ in $(seq 1 10); do
    vm "$GUEST_APP/Contents/MacOS/facet" --view tree
    ax_wait facet tree-ax 1 -i "Alpha" && return 0
  done
  return 1
}

# settle_lab — verify.sh kills System Settings at run start, but in a fresh
# clone it can come back after that (t-2d89 gate run 1: a System Settings
# window appeared ~15 s after facet launched, took key from the tree, and the
# `t` typed next went nowhere). Every key this driver types needs facet to
# hold key, so kill it until it has stayed gone for 5 s in a row.
settle_lab() {
  local quiet=0
  for _ in $(seq 1 40); do
    if vm pgrep -f "System Settings.app/Contents" >/dev/null 2>&1; then
      vmsh 'pkill -f "System Settings.app/Contents" 2>/dev/null; true'
      quiet=0
    else
      quiet=$((quiet + 1))
      [ "$quiet" -ge 5 ] && return 0
    fi
    sleep 1
  done
  return 1
}

# take_key — re-send `--view tree` (idempotent; it re-keys the tree) and
# confirm from the FACET_DEBUG log that the tree holds key: its last
# `panelKey` line is `gained`. A typed key then reaches facet, and a step
# that fails after this is facet's failure, not a stolen focus.
take_key() {
  for _ in $(seq 1 5); do
    vm "$GUEST_APP/Contents/MacOS/facet" --view tree >/dev/null 2>&1
    sleep 1
    app_log | grep 'panelKey ' | tail -1 | grep -q 'gained' && return 0
  done
  return 1
}

# failed <message> — keep the app log (FACET_DEBUG traces every editor
# gesture, key edge and keyDown) beside the failure, then fail.
failed() {
  app_log >"$ART/app.log"
  grep -q 'editPopover: facet went inactive' "$ART/app.log" \
    && say "lab?: facet went inactive while an editor was up (an alert or another app took focus) — read app.log before blaming facet"
  grep -q 'took key — from /System/' "$ART/app.log" \
    && say "facet?: a system window took key from an editor (app.log: 'took key — from /System/') — see step 7"
  fail "$1"
}

# system_key_takers — app-log lines where a window from a system framework
# took key while an editor was up (FACET_DEBUG's key-taker trace). Empty when
# none did.
system_key_takers() {
  app_log | grep 'took key — from /System/' || true
}

# center_of <file> <perl-regex> — the centre "x y" of the FIRST AX line that
# matches, from capsule-ax-dump's `at (x,y) WxH`. Empty when none matches.
# perl, not awk: BSD awk's match() has no capture array.
center_of() {
  perl -ne '
    BEGIN { $re = shift @ARGV }
    next unless /$re/;
    if (/at \(([-0-9.]+),\s*([-0-9.]+)\)\s*([0-9.]+)x([0-9.]+)/) {
      printf "%d %d\n", $1 + $3 / 2, $2 + $4 / 2; exit
    }
  ' "$2" "$1"
}

# keys <peekaboo type args> — peekaboo in this process (no on-demand daemon)
# with its visual feedback off.
# A peekaboo error is the lab's, not facet's: it is said, with its output in
# $ART/keys.err, so the step that fails next is not read as facet's failure.
keys() {
  vm env PEEKABOO_NO_REMOTE=1 PEEKABOO_VISUAL_FEEDBACK=false "$PB" type "$@" \
    >/dev/null 2>>"$ART/keys.err" || say "lab: peekaboo type $* failed (see $ART/keys.err)"
}

# right_click_at <x> <y> — park the pointer first: the list reports a
# secondary click on the row the pointer HOVERS, and hover needs the move to
# land before the button does (a person's pointer is always there already).
# Non-zero when capsule-click could not hand an event to the window server
# (its exit 4) or the ssh failed: the lab's failure, said as such.
right_click_at() {
  click "$1" "$2" move && sleep 1 && click "$1" "$2" right && return 0
  say "lab: capsule-click did not get the right-click at $1,$2 to the window server"
  return 1
}

# right_click_reached_facet — facet's FACET_DEBUG trace logs every mouse-down
# that reaches an open editor (facet t-n52k). A right-click that opened no
# menu either never reached facet (the lab's loss) or reached it and facet
# did nothing with it (facet's bug); this tells the two apart.
right_click_reached_facet() {
  app_log | grep -q 'editPopover rightMouseDown'
}

# shoot_editors — reopen each editor and capture it. Bonus only: a step that
# misses is said, never failed (the capture alert may land between them).
shoot_editors() {
  local xy x y
  take_key && ax_dump facet tree-shot \
    && xy="$(center_of "$ART/tree-shot.txt" '(?i)AXHeading.*gamma')" && [ -n "$xy" ] || {
    say "section editor screenshot skipped (no Gamma header)"; return 0; }
  read -r x y <<<"$xy"
  right_click_at "$x" "$y" || { say "section editor screenshot skipped (the right-click failed)"; return 0; }
  sleep 1
  keys "rename"
  keys --return
  if ax_wait facet section-shot 3 'AXTextField.*value="Gamma"'; then
    snap_bonus facet-edit-section
  else
    say "section editor screenshot skipped (it did not reopen)"
  fi
  keys --escape
  if take_key && keys "t" && ax_wait facet tags-shot 3 '"Tags"'; then
    snap_bonus facet-edit-tags
  else
    say "tag editor screenshot skipped (it did not reopen)"
  fi
}

drive() {
  launch_and_wait "/Contents/MacOS/facet" "facet server" || return 1
  settle_lab || say "lab: System Settings kept coming back for 40 s — keys may miss facet"
  summon_tree || {
    failed "tree never showed the fixture workspaces (see $ART/tree-ax.txt, $ART/app.log)"
    return 1
  }
  say "tree open"

  # --- 1. tag editor opens ------------------------------------------------
  take_key || {
    failed "the tree never held key, so no typed key can reach facet (see $ART/app.log: panelKey lines)"
    return 1
  }
  keys "t"
  ax_wait facet tag-open 5 '"Tags"' || {
    failed "tag editor did not open on \`t\` (see $ART/tag-open.txt, $ART/app.log)"
    return 1
  }
  assert_labels "$ART/tag-open.txt" "tag editor is missing the fixture vocabulary" \
    '"build"' '"docs"' || return 1
  say "1. tag editor open with build / docs"

  # --- 2. typing filters ----------------------------------------------------
  keys "bu"
  ax_wait facet tag-filter 5 ! '"docs"' || {
    failed "typing \"bu\" did not filter out docs (see $ART/tag-filter.txt)"
    return 1
  }
  assert_labels "$ART/tag-filter.txt" "the filter hid the match too" '"build"' || return 1
  say "2. filter \"bu\" keeps build, hides docs"

  # --- 3. right-click a row → Rename / Delete -------------------------------
  local xy x y
  xy="$(center_of "$ART/tag-filter.txt" '"build"')"
  [ -n "$xy" ] || { failed "no frame for the build row (see $ART/tag-filter.txt)"; return 1; }
  read -r x y <<<"$xy"
  right_click_at "$x" "$y" || { failed "the right-click on the build row was not delivered — the lab's failure, not facet's"; return 1; }
  sleep 1
  # The menu is facet's own PopupMenu (not in the AX tree): its first row is
  # Rename and keyboard selection starts there, so Return picks it.
  keys --return
  # --- 4. Rename fills the field, all selected ------------------------------
  ax_wait facet tag-rename 5 'AXTextField.*value="build"' || {
    if right_click_reached_facet; then
      failed "Rename did not put \"build\" in the field — facet got the right-click but no Rename followed (see $ART/tag-rename.txt, $ART/app.log)"
    else
      failed "Rename did not put \"build\" in the field — the right mouse-down never reached facet (see $ART/app.log)"
    fi
    return 1
  }
  say "3. right-click opened the menu, Rename filled the field"
  keys "ci"
  ax_wait facet tag-typed 5 'AXTextField.*value="ci"' || {
    failed "typing over the rename did not REPLACE the name — the select-all is missing (see $ART/tag-typed.txt)"
    return 1
  }
  say "4. typing replaced the selected name"

  # --- 5. Return commits, Esc closes -----------------------------------------
  keys --return
  # Wait on the ROW: the field already holds "ci", so a bare '"ci"' would
  # match before Return did anything.
  ax_wait facet tag-renamed 5 'AXButton desc="ci"' || {
    failed "Return did not commit the rename (see $ART/tag-renamed.txt)"
    return 1
  }
  if grep -q '"build"' "$ART/tag-renamed.txt"; then
    failed "the old name is still listed after the rename (see $ART/tag-renamed.txt)"
    return 1
  fi
  keys --escape
  ax_wait facet tag-closed 5 ! '"Tags"' || {
    failed "Esc did not close the tag editor (see $ART/tag-closed.txt)"
    return 1
  }
  say "5. Return renamed build → ci, Esc closed the editor"

  # --- 6. section rename from the tree header ---------------------------------
  take_key || {
    failed "the tree did not take key back after the tag editor closed (see $ART/app.log: panelKey lines)"
    return 1
  }
  ax_dump facet tree-before || { failed "AX dump of the tree failed"; return 1; }
  xy="$(center_of "$ART/tree-before.txt" '(?i)AXHeading.*alpha')"
  [ -n "$xy" ] || { failed "no frame for the Alpha header (see $ART/tree-before.txt)"; return 1; }
  read -r x y <<<"$xy"
  right_click_at "$x" "$y" || { failed "the right-click on the Alpha header was not delivered — the lab's failure, not facet's"; return 1; }
  sleep 1
  # The tree holds key, so the header menu is type-to-filter: "rename" leaves
  # SECTION ▸ Rename as the only pickable row, highlighted, and Return picks it.
  keys "rename"
  keys --return
  ax_wait facet section-open 5 'AXTextField.*value="Alpha"' || {
    failed "Rename did not open the section editor with \"Alpha\" (see $ART/section-open.txt)"
    return 1
  }
  keys "Gamma"
  keys --return
  ax_wait facet section-renamed 5 -i 'AXHeading.*gamma' || {
    failed "the workspace was not renamed to Gamma (see $ART/section-renamed.txt, $ART/app.log)"
    return 1
  }
  if grep -qi 'AXHeading.*alpha' "$ART/section-renamed.txt"; then
    failed "Alpha is still a header — typing did not replace the selected label (see $ART/section-renamed.txt)"
    return 1
  fi
  say "6. section editor renamed Alpha → Gamma"

  local takers
  takers=$(system_key_takers)
  if [ -n "$takers" ]; then
    printf '%s\n' "$takers" >"$ART/system-key-takers.txt"
    failed "a system window took key from an editor — SafariPlatformSupport means facet's Info.plist lost NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac (see $ART/system-key-takers.txt)"
    return 1
  fi
  say "7. no system window took key from an editor"

  # --- screenshots, after the last asserted key -----------------------------
  # A capture raises macOS's "bypass the system private window picker" alert
  # (replayd, for the sshd-session responsible process) 10-16 s later, and the
  # alert takes key and closes an open editor (gate run 5, guest unified log).
  # So nothing asserted follows a capture: the section editor is reopened on
  # Gamma and captured, then the tag editor, each a bonus.
  shoot_editors

  app_log >"$ART/app.log"
  vm pkill -f "/Contents/MacOS/facet" >/dev/null 2>&1 || true
  return 0
}
