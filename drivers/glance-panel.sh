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
# life of the app, and the launches differ only in their flags:
#   1. titled, --markdown — the window carries --title, and the text is
#      the fixture RENDERED: its words are there and its `**` and `|`
#      markers are not. A drag on the title bar moves the panel and does
#      not dismiss it. A click in another app ends it.
#   2. --hud, plain — a window with no title, and the text is the fixture
#      AS IT IS, `**` included. The same file passing both ways is what
#      shows that the flags, not the fixture, made the difference. Esc
#      ends it, after a click in the margin gave the panel key.
#   3. --height 120 — less than the text: the wheel scrolls it, and so
#      does End after a click. ⌘F opens the find bar, which takes the
#      focus, and its Done button gives it back: Page Up scrolls with no
#      click in between. ⌘W ends it.
#   4. --sticky — a click in another app does NOT end it, the close button
#      does.
#   5. --auto-close 1 — it ends by itself.
# Every launch also gates on:
#   - focus-proof — Calculator is in front before the launch and still in
#     front with the panel up. Never taking focus is glance's design core.
#   - place-proof — the whole panel, title bar included, starts at --at.
#   - dismiss-proof — what ends a launch ends the PROCESS, not only the
#     panel: a pipeline waits for glance to exit.
# In 1 and 2 the panel is as high as its text and margins, no line hidden.

GLANCE_PROC="/Contents/MacOS/glance"

# glance_state — "running" or "gone". The guest says which, so an ssh that
# failed (empty) is not read as an exit.
glance_state() {
  vmsh "pgrep -f '[/]Contents/MacOS/glance' >/dev/null && echo running || echo gone" 2>/dev/null || true
}

glance_gone() { [ "$(glance_state)" = gone ]; }

# frame_of <ax-file> <role> — "x y w h" of the first element with that role.
# A text's value spans lines, so its frame is not on the line of its role and
# ax_frame does not find it.
frame_of() {
  perl -0777 -ne "print \"\$1 \$2 \$3 \$4\n\" if /^ *$2\\b.*? at \\((-?\\d+),(-?\\d+)\\) (\\d+)x(\\d+)\$/ms" "$1"
}

# The panel's top left: --at in Cocoa coordinates, and the same point in the
# clone's 1024x768 display counted from the top, as AX and the events do.
AT=(--at 580 640) AT_X=580 AT_Y=128
MARGIN=14   # above and below the text (glance's Defaults.textInsetY)

# show <artifact-name> <label-to-poll-for> <flag…> — launch glance at --at
# with the flags, wait until its AX tree carries the label, and check that
# Calculator kept the front and that the panel starts at --at.
show() {
  local name="$1" label="$2" wx wy; shift 2
  launch_and_wait "$GLANCE_PROC" "glance ($name)" "panel presented" "${AT[@]}" "$@" || return 1
  ax_wait glance "$name" 10 -F -- "$label" || {
    app_log >"$ART/$name.log"
    fail "$name: the panel never showed '$label' (see $ART/$name.txt, $ART/$name.log)"
    return 1
  }
  in_front Calculator || {
    fail "$name: '$(front_app)' is in front with the panel up, want Calculator"
    return 1
  }
  read -r wx wy _ < <(frame_of "$ART/$name.txt" AXWindow)
  [ "$wx,$wy" = "$AT_X,$AT_Y" ] || {
    fail "$name: the panel starts at $wx,$wy, want --at's $AT_X,$AT_Y (see $ART/$name.txt)"
    return 1
  }
}

# fits <artifact-name> — the panel ends one margin below its text.
fits() {
  local wy wh ty th
  read -r _ wy _ wh < <(frame_of "$ART/$1.txt" AXWindow)
  read -r _ ty _ th < <(frame_of "$ART/$1.txt" AXTextArea)
  [ $((wy + wh)) = $((ty + th + MARGIN)) ] || {
    fail "$1: the panel ends at y $((wy + wh)) and its text at $((ty + th)), want $MARGIN pt between them (see $ART/$1.txt)"
    return 1
  }
}

# text_y <artifact-name> — where the text starts now, scrolled or not.
text_y() {
  ax_dump glance "$1" || return 1
  frame_of "$ART/$1.txt" AXTextArea | cut -d' ' -f2
}

# moves <artifact-name> <from-y> — the text leaves <from-y> within 5 s; the
# new y goes to stdout. An empty <from-y> is a dump that failed, and any y
# would look like a move from it.
moves() {
  local y=""
  [ -n "$2" ] || { fail "$1: no AX dump says where the text was (see $ART/$1.err)"; return 1; }
  for _ in $(seq 5); do
    y="$(text_y "$1")"
    [ -n "$y" ] && [ "$y" != "$2" ] && { echo "$y"; return 0; }
    sleep 1
  done
  fail "$1: the text stayed at y $2 (see $ART/$1.txt)"
}

key() { vm "$CLICK" key "$@"; }

# The find bar's Done button.
DONE='^ *AXButton.* title="Done"'

# click_text — the first click on the panel's text, which gives it key. The
# point is in the first line under either kind of panel.
click_text() { click $((AT_X + 60)) $((AT_Y + 32 + MARGIN + 8)) left; }

# click_calculator <artifact-name> — a click on the padding at the middle of
# Calculator's left edge. Calculator and not the desktop: it keeps the front
# for the next launch.
click_calculator() {
  local x y h
  ax_dump Calculator calc-ax || { fail "$1: no AX dump of Calculator (see $ART/calc-ax.err)"; return 1; }
  read -r x y _ h < <(ax_frame "$ART/calc-ax.txt" '^AXWindow') \
    || { fail "$1: no Calculator window to click (see $ART/calc-ax.txt)"; return 1; }
  click $((x + 4)) $((y + h / 2)) left || { fail "$1: capsule-click failed"; return 1; }
}

# ends <artifact-name> <what> <command…> — glance runs until the command, and
# its process ends within 10 s of it.
ends() {
  local name="$1" what="$2"; shift 2
  [ "$(glance_state)" = running ] || { fail "$name: glance ended before $what"; return 1; }
  "$@" || { fail "$name: could not send $what"; return 1; }
  poll 10 glance_gone || {
    app_log >"$ART/$name.log"
    fail "$name: glance still runs 10 s after $what (see $ART/$name.log)"
    return 1
  }
  app_log >"$ART/$name.log"
  say "$name — $what ended the process"
}

drive() {
  local ax y x wx wy

  # The app that must keep the front. It has the front before the launch:
  # otherwise the focus gate would measure the race.
  open_calculator || return 1

  # 1. Titled panel, Markdown rendered.
  show titled "Capsule Alpha" --title "capsule glance" --markdown || return 1
  ax="$ART/titled.txt"
  assert_labels "$ax" "titled panel" '^AXWindow.* title="capsule glance"' \
    'Plain bravo words with charlie-code' 'delta' 'echo' 'foxtrot' || return 1
  if grep -qF -e '**' -e '| delta' "$ax"; then
    fail "titled panel: --markdown left Markdown markers in the text (see $ax)"
    return 1
  fi
  fits titled || return 1
  say "titled — window title, rendered fixture, at --at, Calculator still in front"
  vm "$CLICK" drag left "$((AT_X + 200)),$((AT_Y + 16))" "$((AT_X + 160)),$((AT_Y + 76))" >/dev/null
  # A drag to the right or down ends 1 pt short in a macOS 27 guest, TextEdit's
  # too (docs/design.md §A window drag on macOS 27).
  ax_wait glance titled-moved 5 -E "^AXWindow.* at \($((AT_X - 40)),($((AT_Y + 59))|$((AT_Y + 60)))\)" || {
    fail "titled: a drag on the title bar did not move the panel by -40,60 (see $ART/titled-moved.txt)"
    return 1
  }
  say "titled — follows a drag on its title bar"
  ends titled "a click on Calculator" click_calculator titled || return 1

  # 2. HUD, plain text.
  show hud "Capsule Alpha" --hud || return 1
  ax="$ART/hud.txt"
  assert_labels "$ax" "HUD panel" '^AXWindow' '\*\*bravo\*\*' '| delta | echo' || return 1
  if grep -q '^AXWindow.* title=' "$ax"; then
    fail "HUD panel: the borderless window has a title (see $ax)"
    return 1
  fi
  fits hud || return 1
  say "hud — no title, the fixture as it is, at --at, Calculator still in front"
  click $((AT_X + 6)) $((AT_Y + 40)) left
  ends hud "Esc after a click in the margin" key 53 || return 1

  # 3. A panel shorter than its text.
  show scrolled "Capsule Alpha" --title "scrolled" --height 120 || return 1
  y="$(text_y scrolled)"
  vm "$CLICK" wheel $((AT_X + 60)) $((AT_Y + 80)) 3
  y="$(moves scrolled "$y")" || return 1
  in_front Calculator || { fail "scrolled: the wheel took the front from Calculator"; return 1; }
  click_text
  key 119
  y="$(moves scrolled "$y")" || return 1
  say "scrolled — the wheel scrolls the text with Calculator in front, and End after a click does"
  key 3 cmd
  ax_wait glance find-bar 5 "$DONE" || { fail "scrolled: ⌘F opened no find bar (see $ART/find-bar.txt)"; return 1; }
  read -r x y < <(ax_centre "$ART/find-bar.txt" "$DONE")
  click "$x" "$y" left
  ax_wait glance find-bar-gone 5 ! "$DONE" || { fail "scrolled: Done left the find bar open (see $ART/find-bar-gone.txt)"; return 1; }
  y="$(text_y scrolled)"
  key 116
  y="$(moves scrolled "$y")" || return 1
  say "scrolled — Page Up scrolls the text right after the find bar closed"
  ends scrolled "⌘W" key 13 cmd || return 1

  # 4. Sticky.
  show sticky "Capsule Alpha" --title "sticky" --sticky || return 1
  click_calculator sticky || return 1
  sleep 2
  [ "$(glance_state)" = running ] || { fail "sticky: a click on Calculator ended glance"; return 1; }
  say "sticky — stays after a click on Calculator"
  read -r x y wx wy < <(frame_of "$ART/sticky.txt" 'AXButton\/AXCloseButton')
  ends sticky "the close button" click $((x + wx / 2)) $((y + wy / 2)) left || return 1

  # 5. Auto-close. No AX here: the panel is gone before a dump would come.
  launch_and_wait "$GLANCE_PROC" "glance (auto-close)" "panel presented" "${AT[@]}" --auto-close 1 || return 1
  poll 10 glance_gone || { fail "auto-close: glance still runs 10 s after --auto-close 1"; return 1; }
  say "auto-close — ended by itself"

  # The picture comes after the last gate: a capture raises an alert that
  # takes the front from Calculator seconds later (docs/design.md §Keys
  # into an app that takes key). Two processes, so one picture has both.
  launch_and_wait "$GLANCE_PROC" "glance (picture, titled)" "panel presented" \
    --title "capsule glance" --markdown --at 580 700 || return 1
  launch_and_wait "$GLANCE_PROC" "glance (picture, HUD)" "panel presented" \
    --hud --at 580 340 || return 1
  snap_bonus glance-panels
  return 0
}
