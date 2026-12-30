#!/usr/bin/env bash
# capsule driver: sill/prism — gallery AX-proof (the t-c4pv measurement).
#
# Sourced by verify.sh, which has already cloned a consented VM, shared
# the host-built Prism.app read-only, and installed
# fixtures/prism-gallery.toml at the guest path $PRISM_CONFIG points to.
# Everything below runs on the HOST through verify.sh's helpers.
#
# prism is a plain single-window gallery: launch it, wait for the
# window, and assert the AX dump. Three independent facts:
#   1. config-proof — the top bar shows the fixture's theme name
#      ("synthwave"; the default would be "dracula"), so prism parsed
#      OUR config.
#   2. SwiftUI-content-proof — the WidgetPage segmented control
#      (Overview | Specimens | API) is readable. This is t-c4pv's
#      headline: peekaboo 3.9.4 saw ui_elements 0, so ANY readable SwiftUI
#      text here proves the raw walker closed the gap.
#   3. on-screen-proof — the window lies inside the display, and the
#      sidebar's search field inside the window's content. 1 and 2 do not
#      show this, because AX reads what is off the screen too: at sill
#      21d469a (before sill#325) both hold, with the window 356 pt past
#      the right edge and the field above the top one.

# The clone's display (verify.sh pins it), as "x y w h".
DISPLAY_FRAME="0 0 1024 768"

# within <frame> <frame> — the first "x y w h" lies inside the second.
within() {
  local x y w h ox oy ow oh
  read -r x y w h <<<"$1"
  read -r ox oy ow oh <<<"$2"
  [ "$x" -ge "$ox" ] && [ "$y" -ge "$oy" ] \
    && [ $((x + w)) -le $((ox + ow)) ] && [ $((y + h)) -le $((oy + oh)) ]
}

drive() {
  launch_and_wait "/Contents/MacOS/prism" "prism" || return 1
  app_log >"$ART/app.log"

  # prism logs no ready line, so the gallery itself is the signal: poll
  # for the config-proof label for as long as launch_and_wait gives an
  # app that does log one (each try sleeps 2 s before its dump).
  ax_wait prism gallery-ax $((READY_SECS / 2)) '"synthwave"' || {
    app_log >"$ART/app.log"
    fail "gallery never showed the fixture theme (see $ART/gallery-ax.txt, $ART/app.log)"
    return 1
  }

  # All three segment labels, not just one: a partial page would mean
  # the window rendered but the WidgetPage did not.
  assert_labels "$ART/gallery-ax.txt" "widget page chrome missing" \
    '"Overview"' '"Specimens"' '"API"' || return 1
  say "gallery open — AX reads theme 'synthwave' + WidgetPage chrome ($(wc -l <"$ART/gallery-ax.txt" | tr -d ' ') elements)"

  snap_bonus prism-gallery

  # The content and not the window for the field: content that is too high for
  # its window overflows at both ends, and slides the field under the title
  # bar first. The fixture's page has no text field, so the first one in the
  # dump is the sidebar's.
  local ax="$ART/gallery-ax.txt" window content field
  window="$(ax_frame "$ax" '^AXWindow')" \
    && content="$(ax_frame "$ax" '^  AXGroup/AXHostingView')" \
    && field="$(ax_frame "$ax" 'AXTextField')" || {
    fail "no frame for the window, its content or the search field (see $ax)"
    return 1
  }
  within "$window" "$DISPLAY_FRAME" \
    || fail "the window ($window) is not inside the display ($DISPLAY_FRAME), as x y w h (see $ax)"
  within "$field" "$content" \
    || fail "the search field ($field) is not inside the window's content ($content), as x y w h (see $ax)"
  [ "$VERDICT" = 0 ] || return 1
  say "on the screen — window ($window), search field ($field)"
}
