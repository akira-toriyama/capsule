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
#           changed): exclude Calculator, the ring must leave it;
#        b. in-place write — `cp` over the file truncates and rewrites
#           the SAME inode (asserted): put `apps = []` back, the ring
#           must hug Calculator again.
#      "Leave it" means no overlay, OR an overlay that no longer
#      measures Calculator +48/+48: excluding the frontmost window moves
#      the ring to the next non-excluded one (FocusResolver.focused), and
#      a clone can still hold one — System Settings survived the lab
#      reset in a 2026-12-15 run, and the ring moved onto it (771x673).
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

# wait_hug <yes|no> <artifact-name> <calc-w> <calc-h> — poll halo's AX
# dump every 2 s (5 tries) until its overlay hugs Calculator (+48/+48,
# ±2 for AX rounding) or, for `no`, does not: no overlay at all, or one
# around another window. The last dump stays in $ART.
wait_hug() {
  local want="$1" name="$2" cw="$3" ch="$4" w h dw dh hugging
  for _ in 1 2 3 4 5; do
    sleep 2
    ax_dump halo "$name" || continue
    hugging=no
    if read -r w h < <(win_wh "$ART/$name.txt"); then
      dw=$((w - cw - 48)) dh=$((h - ch - 48))
      [ "${dw#-}" -le 2 ] && [ "${dh#-}" -le 2 ] && hugging=yes
    fi
    [ "$hugging" = "$want" ] && return 0
  done
  return 1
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
  wait_hug no halo-ax-excluded "$cw" "$ch" || {
    app_log >"$ART/app.log"
    fail "the ring still hugs Calculator after the exclude edit — halo is not reading the fixture path (see $ART/halo-ax-excluded.txt, $ART/app.log)"
    return 1
  }
  say "atomic replace (inode $ino0 -> $ino1) moved the ring off Calculator — halo live-reads the fixture"

  # Leg b: in-place write. Put `apps = []` back through `cp`, which opens
  # the existing file with O_TRUNC and writes it from the same process,
  # as an editor's in-place save does. Not `cat >`: the shell truncates
  # at the redirection and only then execs cat, and in a fresh clone that
  # gap outlasted halo's 150 ms debounce — two reloads, the first of an
  # EMPTY config.toml (all defaults, so the shake fired although the
  # fixture turns it off), 1.4 s before the second (2026-12-15).
  vmsh "sed 's/^apps = .*/apps = []/' $cfg >/tmp/halo-restore.toml && cp /tmp/halo-restore.toml $cfg"
  ino2="$(vmsh "stat -f %i $cfg")"
  [ "$ino2" = "$ino1" ] || {
    fail "cp replaced config.toml (inode $ino1 -> $ino2) — the in-place leg proves nothing"
    return 1
  }
  wait_hug yes halo-ax-restored "$cw" "$ch" || {
    app_log >"$ART/app.log"
    fail "the ring did not return to Calculator after the in-place edit (see $ART/halo-ax-restored.txt, $ART/app.log)"
    return 1
  }
  say "in-place write (inode $ino2 kept) put the ring back on Calculator"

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
