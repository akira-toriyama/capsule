#!/usr/bin/env bash
# capsule driver: perch — hint-proof through perch's own AX reader.
#
# Sourced by verify.sh, which has already cloned a consented VM, shared
# the host-built Perch.app read-only, and installed
# fixtures/perch-hints.toml at ~/.config/perch/config.toml. Everything
# below runs on the HOST through verify.sh's helpers.
#
# perch's pills are pixels (no AX text of their own), but its core is
# an AX READER, and `perch ax --dump` runs that reader standalone,
# loading the config fresh per invocation. Five gates:
#   1. daemon-proof — the server starts and logs "controller: started"
#      (polled for up to 90 s: a fresh clone's first exec is slow).
#   2. reader-proof — `ax --dump` with Calculator frontmost enumerates
#      a keypad-sized set of Buttons through perch's own AXSource: the
#      wrapper AX grant armed perch's walker.
#   3. overlay-proof — `overlay --activate` round-trips the DNC control
#      channel: the log records N hint(s), and must NOT record a
#      keytap-install failure (the tap is the TCC-gated part).
#   4. config-proof — sed [behavior].roles to ["Slider"] in the guest,
#      re-dump: "found 0 labelable" can only come from perch re-reading
#      OUR file at OUR path (Calculator has no sliders).
#   5. hot-reload-proof — the RUNNING daemon follows both kinds of save
#      (sill FileWatch, perch#211), once per save:
#        a. atomic replace — gate 4's BSD `sed -i ""` writes a new file
#           and renames it over config.toml (inode asserted changed);
#           the daemon must log one "config: reloading (fs)", and
#           `overlay --activate` must then find nothing to label;
#        b. in-place write — `cp` over the file rewrites the SAME inode
#           (asserted): roles back to ["Button"], a second reload, and
#           `overlay --activate` labels Calculator again.
#      The log must hold exactly two fs reloads. Gate 4 alone cannot
#      tell a live reload from a fresh read: `ax --dump` is a new
#      process that loads the file itself.

# count_log <pattern> — how many app-log lines match (grep -c, 0 when
# none). Refreshes $ART/app.log.
count_log() {
  app_log >"$ART/app.log"
  grep -c -- "$1" "$ART/app.log" || true
}

# wait_log <pattern> <seconds> — poll the app log every second until a
# line matches. Returns 1 if none does in time.
wait_log() {
  for _ in $(seq 1 "$2"); do
    sleep 1
    [ "$(count_log "$1")" != 0 ] && return 0
  done
  return 1
}

# wait_count <pattern> <n> — poll the app log every second (10 tries)
# until exactly <n> lines match. Returns 1 if it never gets there.
wait_count() {
  for _ in $(seq 1 10); do
    sleep 1
    [ "$(count_log "$1")" = "$2" ] && return 0
  done
  return 1
}

drive() {
  local perch="$GUEST_APP/Contents/MacOS/perch"

  # Frontmost target first: the dump and the overlay both read
  # whatever is frontmost, and a bare desktop labels nothing.
  vmsh 'open -a Calculator' || { fail "could not open Calculator"; return 1; }
  wait_proc "Calculator" || { fail "Calculator never started"; return 1; }
  sleep 2

  # Daemon-proof. Poll, never a fixed sleep: in a fresh clone the first
  # exec of the ad-hoc bundle took ~43 s to perch's first log line and
  # 5.5 s more to "controller: started" (2026-12-15, t-hx78; a `sleep 3`
  # read the log before the controller existed, twice).
  launch_and_wait "/Contents/MacOS/perch" "perch daemon" || return 1
  local t0=$SECONDS
  wait_log "controller: started" 90 || {
    fail "daemon never logged 'controller: started' within 90 s (see $ART/app.log)"
    return 1
  }
  say "daemon-proof — controller started $((SECONDS - t0)) s after launch"

  # Reader-proof. Structure, not titles: Calculator's SwiftUI buttons
  # expose NO title through perch's label extraction (measured
  # 2026-08-04 — 21 Buttons, every one "<no title>"), and perch's own
  # pill letters come from [labels].alphabet anyway. The proof is the
  # dump addressing com.apple.calculator and enumerating a
  # keypad-sized set of Buttons; the roles flip below is what makes
  # the count attributable to OUR config. First dump after boot can
  # lag while Calculator finishes rendering, so poll.
  local n=0
  for _ in $(seq 1 10); do
    sleep 2
    vm "$perch" ax --dump >"$ART/ax-dump.txt" 2>"$ART/ax-dump.err" || continue
    n="$(sed -n 's/^found \([0-9]*\) labelable.*/\1/p' "$ART/ax-dump.txt")"
    [ -n "$n" ] && [ "$n" -ge 10 ] && break
    n=0
  done
  if [ "$n" -lt 10 ]; then
    fail "perch's AX reader never enumerated Calculator's keypad (found ${n:-0}; see $ART/ax-dump.txt, $ART/ax-dump.err)"
    return 1
  fi
  grep -q "dump-ax → com.apple.calculator" "$ART/ax-dump.txt" || {
    fail "ax --dump read some other frontmost app (see $ART/ax-dump.txt)"
    return 1
  }
  say "reader-proof — perch's AXSource enumerates Calculator ($n Buttons)"

  # Overlay-proof BEFORE the config flip: the daemon read the fixture
  # at startup, and the flip below must not race the activation.
  vm "$perch" overlay --activate || {
    fail "overlay --activate refused (no daemon detected?)"
    return 1
  }
  local ok=""
  for _ in $(seq 1 8); do
    sleep 2
    app_log >"$ART/app.log"
    grep -q "hint(s)" "$ART/app.log" && { ok=1; break; }
  done
  if grep -q "keytap install failed" "$ART/app.log"; then
    fail "overlay keytap refused — the wrapper grant did not arm perch's tap (see $ART/app.log)"
    return 1
  fi
  if [ -z "$ok" ]; then
    fail "overlay never reported hints (see $ART/app.log)"
    return 1
  fi
  local hints
  hints="$(grep -o '[0-9]* hint(s)' "$ART/app.log" | tail -1)"
  say "overlay-proof — DNC round trip, $hints over Calculator"

  # Pixel tier while the pills are up.
  snap_bonus perch-hints
  vm "$perch" overlay --cancel >/dev/null 2>&1 || true

  # Config-proof + hot-reload leg a (atomic replace): Calculator has no
  # sliders, so a zero-count dump after the flip can only mean perch read
  # the edited fixture. BSD `sed -i ""` writes a temp file and renames it
  # over config.toml; the inode check proves the leg is an atomic replace.
  local cfg='~/.config/perch/config.toml' ino0 ino1 ino2 reloads
  local reload_line='config: reloading (fs)'
  local hint_line='activate: [0-9]* hint(s)'
  local empty_line='activate: no labelable elements'
  ino0="$(vmsh "stat -f %i $cfg")"
  vmsh "sed -i '' 's/^roles = \[\"Button\"\]/roles = [\"Slider\"]/' $cfg"
  ino1="$(vmsh "stat -f %i $cfg")"
  [ "$ino1" != "$ino0" ] || {
    fail "sed -i kept config.toml's inode ($ino0) — the atomic-replace leg proves nothing"
    return 1
  }
  vm "$perch" ax --dump >"$ART/ax-dump-slider.txt" 2>&1 || {
    fail "ax --dump failed after the roles flip (see $ART/ax-dump-slider.txt)"
    return 1
  }
  grep -q "found 0 labelable" "$ART/ax-dump-slider.txt" || {
    fail "roles flip did not change the dump — perch is not reading the fixture path (see $ART/ax-dump-slider.txt)"
    return 1
  }
  say "config-proof — roles flip zeroed the dump (perch re-reads the fixture)"

  # The running daemon: one fs reload, then an activation that finds
  # nothing to label — its own AXSource now walks for sliders.
  wait_count "$reload_line" 1 || {
    fail "the daemon did not reload once after the atomic replace (want 1 '$reload_line', got $(count_log "$reload_line"); see $ART/app.log)"
    return 1
  }
  vm "$perch" overlay --activate || {
    fail "overlay --activate refused after the atomic replace"
    return 1
  }
  wait_count "$empty_line" 1 || {
    fail "the daemon still labels Calculator after the atomic replace — the reload did not reach its AXSource (see $ART/app.log)"
    return 1
  }
  say "hot-reload leg a — atomic replace (inode $ino0 -> $ino1): one reload, the daemon walks for sliders"

  # Leg b: in-place write. `cp` opens the existing file with O_TRUNC and
  # writes it from one process, as an editor's in-place save does. Not
  # `cat >`: the shell truncates at the redirection before cat runs, and
  # that gap can outlast the 150 ms debounce (halo, 2026-12-15: a reload
  # of an EMPTY config.toml, then a second one).
  vmsh "sed 's/^roles = .*/roles = [\"Button\"]/' $cfg >/tmp/perch-restore.toml && cp /tmp/perch-restore.toml $cfg"
  ino2="$(vmsh "stat -f %i $cfg")"
  [ "$ino2" = "$ino1" ] || {
    fail "cp replaced config.toml (inode $ino1 -> $ino2) — the in-place leg proves nothing"
    return 1
  }
  wait_count "$reload_line" 2 || {
    fail "the daemon did not reload once after the in-place write (want 2 '$reload_line' in all, got $(count_log "$reload_line"); see $ART/app.log)"
    return 1
  }
  vm "$perch" overlay --activate || {
    fail "overlay --activate refused after the in-place write"
    return 1
  }
  wait_count "$hint_line" 2 || {
    fail "the daemon did not label Calculator again after the in-place write (see $ART/app.log)"
    return 1
  }
  vm "$perch" overlay --cancel >/dev/null 2>&1 || true
  say "hot-reload leg b — in-place write (inode $ino2 kept): one reload, Calculator labelled again"

  # One reload per save: settle past the debounce, then two saves must
  # still be exactly two reloads.
  sleep 2
  reloads="$(count_log "$reload_line")"
  [ "$reloads" = 2 ] || {
    fail "want 2 fs reloads (one per save), the log has $reloads (see $ART/app.log)"
    return 1
  }
  say "hot-reload-proof — each save reloaded the running daemon exactly once"

  vm pkill -f "/Contents/MacOS/perch" >/dev/null 2>&1 || true
  vm pkill -x Calculator >/dev/null 2>&1 || true
  return 0
}
