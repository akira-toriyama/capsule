#!/usr/bin/env bash
# capsule driver: halo — hug-proof by frame math + hot-reload.
#
# Sourced by verify.sh, which has already cloned a consented VM, shared
# the host-built Halo.app read-only, and installed fixtures/halo-hug.toml
# at ~/.config/halo/config.toml. Everything below runs on the HOST
# through verify.sh's helpers.
#
# halo draws its ring with Core Graphics — no AX text exists anywhere
# in the app — but the overlay is a real NSWindow whose FRAME is
# deterministic: the hugged window's rect expanded by glowPad = 24 pt
# per side (a compile-time constant — `RingGeometry.glowPad`, applied by
# `RingGeometry.overlayFrame(hugging:screenHeight:)` in
# HaloCore/RingGeometry.swift). Two gates:
#   1. hug-proof     — overlay frame == Calculator frame + 48 in both
#      dimensions. Calculator is the hug target: fixed-size,
#      dialog-free, present on every macOS.
#   2. config-proof  — edit the fixture inside the guest, once per way
#      an editor saves, and watch halo's hot-reload act on each:
#        a. atomic replace — BSD `sed -i ""` writes a new file and
#           renames it over config.toml (the driver asserts the inode
#           changed): exclude Calculator, the overlay must drop;
#        b. in-place write — `cat >` truncates and rewrites the SAME
#           inode (asserted): put `apps = []` back, the overlay must
#           return.
#      Each save must reload exactly once: halo logs one
#      "config changed → hot-reload" line per reload, and the driver
#      counts two. Only a daemon reading OUR file at OUR path reacts
#      to these edits.

# win_wh <dumpfile> — echo "W H" of the first AXWindow line, or fail.
win_wh() {
  awk '/^ *AXWindow/ {
    if (match($0, /[0-9]+x[0-9]+$/)) {
      split(substr($0, RSTART, RLENGTH), d, "x"); print d[1], d[2]; exit 0
    }
  }' "$1" | grep . || return 1
}

drive() {
  # The hug target must exist BEFORE halo looks for a frontmost window.
  # `open` re-parents Calculator to launchd, which is fine — Calculator
  # holds no grants; only halo must stay an SSH child.
  vmsh 'open -a Calculator' || { fail "could not open Calculator"; return 1; }
  wait_proc "Calculator" || { fail "Calculator never started"; return 1; }
  sleep 2

  launch_and_wait "/Contents/MacOS/halo" "halo" || return 1

  # SkyLight subscription + first update tick; poll for the overlay
  # window rather than trusting one fixed sleep.
  local cw ch hw hh
  if ! ax_wait halo halo-ax 10 '^ *AXWindow'; then
    app_log >"$ART/app.log"
    fail "halo never showed its overlay window (see $ART/halo-ax.txt, $ART/app.log)"
    return 1
  fi
  app_log >"$ART/app.log"

  ax_dump Calculator calc-ax || {
    fail "capsule-ax-dump Calculator failed (see $ART/calc-ax.err)"
    return 1
  }
  read -r cw ch < <(win_wh "$ART/calc-ax.txt") || {
    fail "no Calculator AXWindow frame to measure against (see $ART/calc-ax.txt)"
    return 1
  }
  read -r hw hh < <(win_wh "$ART/halo-ax.txt")
  # glowPad = 24 per side -> +48 exactly; ±2 absorbs AX rounding.
  local dw=$((hw - cw - 48)) dh=$((hh - ch - 48))
  if [ "${dw#-}" -gt 2 ] || [ "${dh#-}" -gt 2 ]; then
    fail "overlay is not hugging Calculator: halo ${hw}x${hh} vs calc ${cw}x${ch} (want +48/+48)"
    return 1
  fi
  say "overlay hugs Calculator — ${cw}x${ch} ringed at ${hw}x${hh} (+48/+48)"

  # Pixel tier first, while the ring is still up.
  snap_bonus halo-hug

  # Hot-reload config-proof, leg a: atomic replace. Exclude Calculator;
  # the reload must order the overlay out.
  local cfg='~/.config/halo/config.toml' ino0 ino1 ino2 reloads
  ino0="$(vmsh "stat -f %i $cfg")"
  vmsh "sed -i '' 's/^apps = \[\]/apps = [\"com.apple.calculator\"]/' $cfg"
  ino1="$(vmsh "stat -f %i $cfg")"
  [ "$ino1" != "$ino0" ] || {
    fail "sed -i kept config.toml's inode ($ino0) — the atomic-replace leg proves nothing"
    return 1
  }
  ax_wait halo halo-ax-excluded 5 ! '^ *AXWindow' || {
    fail "overlay survived the exclude edit — halo is not reading the fixture path (see $ART/halo-ax-excluded.txt)"
    return 1
  }
  say "atomic replace (inode $ino0 -> $ino1) dropped the overlay — halo live-reads the fixture"

  # Leg b: in-place write. Put `apps = []` back through `cat >`, which
  # keeps the inode; the reload must bring the overlay back.
  vmsh "sed 's/^apps = .*/apps = []/' $cfg >/tmp/halo-restore.toml && cat /tmp/halo-restore.toml >$cfg"
  ino2="$(vmsh "stat -f %i $cfg")"
  [ "$ino2" = "$ino1" ] || {
    fail "cat > replaced config.toml (inode $ino1 -> $ino2) — the in-place leg proves nothing"
    return 1
  }
  ax_wait halo halo-ax-restored 5 '^ *AXWindow' || {
    fail "overlay did not return after the in-place edit (see $ART/halo-ax-restored.txt)"
    return 1
  }
  say "in-place write (inode $ino2 kept) brought the overlay back"

  # One reload per save: two saves, two reload lines.
  app_log >"$ART/app.log"
  reloads="$(grep -c 'config changed → hot-reload' "$ART/app.log" || true)"
  [ "$reloads" = 2 ] || {
    fail "want 2 hot-reloads (one per save), the log has $reloads (see $ART/app.log)"
    return 1
  }
  say "each save reloaded exactly once"

  vm pkill -f "/Contents/MacOS/halo" >/dev/null 2>&1 || true
  vm pkill -x Calculator >/dev/null 2>&1 || true
  return 0
}
