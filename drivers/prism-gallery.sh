#!/usr/bin/env bash
# capsule driver: sill/prism — gallery AX-proof (the t-c4pv measurement).
#
# Sourced by verify.sh, which has already cloned a consented VM, shared
# the host-built Prism.app read-only, and installed
# fixtures/prism-gallery.toml at the guest path $PRISM_CONFIG points to.
# Everything below runs on the HOST through verify.sh's helpers.
#
# prism is a plain single-window gallery: launch it, wait for the
# window, and assert the AX dump. Two independent facts:
#   1. config-proof — the top bar shows the fixture's theme name
#      ("synthwave"; the default would be "dracula"), so prism parsed
#      OUR config.
#   2. SwiftUI-content-proof — the WidgetPage segmented control
#      (Overview | Specimens | API) is readable. This is t-c4pv's
#      headline: peekaboo saw ui_elements 0, so ANY readable SwiftUI
#      text here proves the raw walker closed the gap.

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

  vm pkill -f "/Contents/MacOS/prism" >/dev/null 2>&1 || true
  return 0
}
