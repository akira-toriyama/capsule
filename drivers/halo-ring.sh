#!/usr/bin/env bash
# capsule driver: halo — what the ring looks like and how it moves.
#
# Sourced by verify.sh, which has already cloned a consented VM, shared
# the host-built Halo.app read-only, and installed fixtures/halo-ring.toml
# at ~/.config/halo/config.toml. Everything below runs on the HOST
# through verify.sh's helpers.
#
# halo-hug.sh turns every light and motion off and gates on the overlay's
# frame alone. This driver is the other half, and it is the yardstick the
# ring's move onto sill is held against: it reads the pixels halo draws,
# never halo's own words for them, so the same gate judges both drawings.
# The guest half is helpers/window-watch.swift (capsule-watch): it samples
# halo's windows, and only those, up to 60 times a second, and it follows a
# window and its ring through a drag.
#
#   1. hug    — the ring follows a drag while it runs (by window events: the
#               0.4 s poll alone would lag up to 400 ms), and hugs the
#               window after the drag and after a resize.
#   2. rest   — default config: neon's steady colour, a 3 pt line, light
#               outside the line, a round corner, and nothing moves.
#   3. flash  — each focus change blinks the ring through neon's palette,
#               wider than at rest, and it settles again.
#   4. reload — a config save that lands in the middle of a flash applies
#               at once and does not cut the flash.
#   5. hide   — no window qualifies: the overlay goes. One does again: it
#               comes back with a flash.
#   6. still  — effect off, glow on, 8 pt, corner 0: `color` as it is, light
#               outside the line, a square corner, no flash.
#   7. pets   — chomp leads, ghost trails it, one lap in `pet-lap-seconds`.
#   8. cost   — halo's CPU at rest on the default config. With pets it is
#               printed and not judged.
#
# A failed leg does not end the run: a change to the drawing breaks several
# legs at once, and each `fail` names its own.

# The geometry the samples are aimed with, in points outside the window's
# edge: the overlay reaches GLOW_PAD out (HaloCore/RingGeometry.swift), and
# the centre of the line runs PAD out (the default of `pad`).
GLOW_PAD=24 PAD=4
NEON=7AA2F7   # sill Effects `EffectSpec.neon.steady`
PINK=FF2D95   # the `color` leg 6 sets

# halo 4694c08 takes 0.7-1.5% at rest, and 18.5% with a redraw clock that
# never stops (docs/design.md §Pixels and motion as a gate). sill's ring with
# such a clock took 4.6 points more than without (projects t-s3f2).
REST_CPU_MAX=3.0

HALO_PID="" CALC_PID="" EDIT_PID=""

# An ssh whose connection dies has to end. This driver makes about a hundred
# of them, and one waited 9 minutes on a connection that the guest had
# already dropped (2026-12-22; why it dropped is not known).
SSH_OPTS+=(-o ServerAliveInterval=5 -o ServerAliveCountMax=3)

# watch_ring <name> <seconds> <guest-snippet> <x,y>… — record the points into
# $ART/<name>.px with `capsule-watch pixels`, and run the snippet in the guest
# 0.3 s after the recording is live.
watch_ring() {
  local name="$1" secs="$2" snippet="$3"; shift 3
  vmsh "f=/tmp/$name.px; '$SHARE/capsule-watch' pixels $HALO_PID $secs $* >\$f 2>&1 &
        for i in \$(seq 100); do grep -q ready \$f && break; sleep 0.05; done
        sleep 0.3; $snippet
        wait; cat \$f" >"$ART/$name.px" 2>"$ART/$name.err"
  grep -q '^end ' "$ART/$name.px" || {
    fail "$name: the recording did not finish (see $ART/$name.px, $ART/$name.err)"
    return 1
  }
}

# follow <name> <target-pid> <seconds> [<guest-snippet>] — the same for
# `capsule-watch frames`, into $ART/<name>.frames.
follow() {
  vmsh "f=/tmp/$1.frames; '$SHARE/capsule-watch' frames $HALO_PID $2 $3 >\$f 2>&1 &
        sleep 0.3; ${4:-true}
        wait; cat \$f" >"$ART/$1.frames" 2>"$ART/$1.err"
  grep -q '^end ' "$ART/$1.frames"
}

# hugged <name> <target-pid> — up to 5 looks: the window and the overlay of
# the last frame line are GLOW_PAD apart on every side.
hugged() {
  for _ in 1 2 3 4 5; do
    follow "$1" "$2" 1 && awk -v p="$GLOW_PAD" '
      NF == 9 { ok = $2 != "-" && $6 != "-" && $6 == $2 - p && $7 == $3 - p && $8 == $4 + 2 * p && $9 == $5 + 2 * p }
      END { exit !ok }' "$ART/$1.frames" && return 0
  done
  return 1
}

# rect_of <name> — "x y w h" of the target window in the last frame line.
rect_of() { awk 'NF == 9 { r = $2 " " $3 " " $4 " " $5 } END { print r }' "$ART/$1.frames"; }

# scan <x> <y> <w> <h> — the sample points across the left side of the ring
# at half height: the 24 pixels outside the window's edge, outermost first.
scan() {
  local i
  for i in $(seq "$GLOW_PAD" -1 1); do printf '%d,%d ' $(($1 - i)) $(($2 + $4 / 2)); done
}

# Perl over a .px file: rows() = [time, sample…], level() = how lit a sample
# is, near() = the same colour within a tolerance per channel, and line() =
# the colour of the line in a scan and its width in points. The width adds up
# how much of the line each pixel holds, because the edges of the same line
# fell differently on the pixel grid on two windows (halo 4694c08); what is
# below 0.3 is the glow. The width is 0 when the line is not where it belongs:
# an overlay that is ordered in grows into place over a few frames.
PX_LIB='
  use strict; use warnings; use List::Util qw(max sum);
  sub rows { open my $f, "<", $_[0] or die; map { [split] } grep /^\d+\.\d+ /, <$f> }
  sub rgb { map hex, $_[0] =~ /(..)(..)(..)/ }
  sub level { max(rgb($_[0])) }
  sub near { my @p = rgb($_[0]); my @q = rgb($_[1]); !grep { abs($p[$_] - $q[$_]) > $_[2] } 0..2 }
  sub line { my @s = @_; my $c = $s['$((GLOW_PAD - PAD))']; my $top = max(map { level($_) } @s);
             ($c, $top < 128 || level($c) < 0.7 * $top ? 0 : sum(grep { $_ >= 0.3 } map { level($_) / $top } @s)) }
'
px() { perl -e "$PX_LIB$1" "${@:2}"; }

# next_config [<toml>] — the fixture plus <toml>, ready in the guest for
# SAVE, which replaces the config atomically: one save, one reload.
next_config() {
  { cat "$FIXTURE"; printf '%s\n' "${1:-}"; } | vmsh 'cat >/tmp/halo-next.toml'
}
SAVE='mv /tmp/halo-next.toml $HOME/.config/halo/config.toml;'
reloads() { app_log | grep -c 'config changed → hot-reload' || true; }

# config [<toml>] — save it, and wait until halo has reloaded.
config() {
  local before; before="$(reloads)"
  next_config "${1:-}" && vmsh "$SAVE" || { fail "lab: the save over ssh failed: ${1:-the fixture}"; return 1; }
  for _ in $(seq 1 20); do
    [ "$(reloads)" -gt "$before" ] && return 0
    sleep 0.5
  done
  fail "halo did not reload within 10 s of a save: ${1:-the fixture}"
}

# flash_of <file> <scan-number from 0> <rest-colour> — what the ring did on
# that window: "<blinks> <ms> <line pt at rest> <line pt in a blink> <rested
# yes|no> <survived yes|no>". A blink is a run of frames in one colour that
# is not the rest colour; "survived" is a blink drawn with the 3 pt line and
# a later one with the 9 pt line of leg 4.
flash_of() {
  px '
    my ($file, $n, $rest) = @ARGV;
    my ($blinks, $from, $to, $wide, $calm, $last, $narrow, $survived) = (0, 0, 0, 0, 0, "", 0, 0);
    for (rows($file)) {
      my ($t, @s) = @$_;
      my ($c, $pt) = line(@s[24 * $n .. 24 * $n + 23]);
      next unless $pt;
      if (near($c, $rest, 24)) { $to ||= $t if $from; $calm = $pt; $last = "rest"; next }
      $from ||= $t; $to = 0;
      $blinks++ unless $last ne "rest" && $last ne "" && near($c, $last, 24);
      $wide = max($wide, $pt); $last = $c;
      $narrow = 1 if $pt < 6; $survived = 1 if $narrow && $pt > 7;
    }
    printf "%d %d %.1f %.1f %s %s\n", $blinks, $from && $to ? 1000 * ($to - $from) : 0, $calm, $wide,
      $last eq "rest" ? "yes" : "no", $survived ? "yes" : "no";
  ' "$@"
}

# flashed <file> <scan-number> <what> — leg 3's gate, for legs 3 and 5. One
# blink is enough here, since a guest that stalls for 150 ms shows no more
# (measured once in 11 flashes); MOST_BLINKS keeps the best of them, and the
# end of leg 5 wants two.
MOST_BLINKS=0
flashed() {
  local blinks ms calm wide rested _s
  read -r blinks ms calm wide rested _s < <(flash_of "$ART/$1.px" "$2" "$NEON")
  [ "$blinks" -gt "$MOST_BLINKS" ] && MOST_BLINKS="$blinks"
  if [ "$blinks" -ge 1 ] && [ "$ms" -ge 80 ] && [ "$ms" -le 400 ] && [ "$rested" = yes ] \
       && awk -v w="$wide" -v c="$calm" 'BEGIN { exit !(w - c >= 0.8) }'; then
    say "$3: $blinks blinks in $ms ms, the line $wide pt wide (rest: $calm), then at rest"
  else
    fail "$3: want a blink or more in 80-400 ms, wider than at rest, then rest; got $blinks in $ms ms, $wide pt (rest: $calm), rested: $rested (see $ART/$1.px)"
  fi
}

# look <file> <colour> <line-pt> <square|round> — one row of scan + the 3
# corner samples: the colour, the width, the light outside, the corner.
look() {
  px '
    my ($file, $want, $width, $corner) = @ARGV;
    my @r = rows($file); my @s = @{$r[-1]}; shift @s;
    my @scan = @s[0..23]; my ($arc, $on, $out) = @s[24..26];
    my ($c, $pt) = line(@scan); my $full = level($want); my @bad;
    push @bad, "colour $c, want $want" unless near($c, $want, 12);
    push @bad, sprintf "line %.1f pt, want $width", $pt unless abs($pt - $width) <= 1;
    # 3 pt outside the line, where the glow is and no antialiasing reaches.
    my $glow = level($scan['$((GLOW_PAD - PAD))' - int(($width + 1) / 2) - 3]);
    push @bad, "no light outside the line ($glow of 255)" unless $glow >= 15;
    my $square = level($on) >= 0.9 * $full && level($out) >= 0.9 * $full;
    push @bad, "corner samples $arc $on $out, want it $corner"
      unless $corner eq "square" ? $square : !$square && level($arc) >= 0.9 * $full;
    push @bad, "it changed " . (@r - 1) . " times at rest" if @r > 1;
    my @light = map { sprintf "%d", 255 * level($_) / $full } grep { level($_) < 0.3 * $full } @scan[0 .. '$((GLOW_PAD - PAD))'];
    print @bad ? "BAD " . join("; ", @bad)
               : sprintf "OK $c, %.1f pt; light outside of 255, 1 pt a step, outermost first: @light", $pt; print "\n";
  ' "$@"
}

# corner <x> <y> — on the arc of a 10 pt corner; where a square corner has
# the line; and the outer edge of an 8 pt square corner.
corner() { printf '%d,%d %d,%d %d,%d' $(($1 - 2)) $(($2 - 2)) $(($1 - 4)) $(($2 - 4)) $(($1 - 7)) $(($2 - 7)); }

# cpu <seconds> — halo's CPU time over them, in % of one core.
cpu() {
  vmsh "ps -o time= -p $HALO_PID; sleep $1; ps -o time= -p $HALO_PID" \
    | awk -v s="$1" '{ split($1, m, ":"); t[NR] = m[1] * 60 + m[2] } END { printf "%.1f\n", 100 * (t[2] - t[1]) / s }'
}

# answer_capture_alert — the first capture of a clone makes macOS ask about
# it 5-20 s later, in an alert that takes the front and covers the middle of
# the screen. One click on Allow answers it for the rest of the clone's life
# (docs/design.md §Pixels and motion as a gate).
answer_capture_alert() {
  local x y
  ax_wait UserNotificationCenter capture-alert 15 'title="Allow"' || {
    say "lab: no capture alert within 30 s of the first capture"
    return 0
  }
  read -r x y < <(sed -nE 's/.*title="Allow" at \(([0-9]+),([0-9]+)\) ([0-9]+)x([0-9]+)$/\1 \2/p' "$ART/capture-alert.txt")
  click $((x + 40)) $((y + 10)) left
  ax_wait UserNotificationCenter capture-alert-gone 5 ! 'title="Allow"' \
    || { fail "lab: the capture alert is still up after a click on Allow (see $ART/capture-alert-gone.txt)"; return 1; }
}

drive() {
  swiftc -O -target "$(uname -m)-apple-macos26.0" -o "$STAGE/capsule-watch" helpers/window-watch.swift \
    >>"$ART/build.log" 2>&1 || { fail "helpers/window-watch.swift did not compile (see $ART/build.log)"; return 1; }

  # Two windows of two apps, side by side, both clear of each other's ring.
  vmsh 'echo capsule >/tmp/ring.txt; open -a Calculator; open -a TextEdit /tmp/ring.txt'
  wait_proc 'MacOS/Calculator' && wait_proc 'MacOS/TextEdit' || { fail "Calculator or TextEdit never started"; return 1; }
  CALC_PID="$(vm pgrep -x Calculator)" EDIT_PID="$(vm pgrep -x TextEdit)"
  ax_wait Calculator calc-ax 10 '^AXWindow' && ax_wait TextEdit edit-ax 10 '^AXWindow' \
    || { fail "Calculator or TextEdit never showed a window"; return 1; }
  # Any process with a window raises the alert, so halo need not be up yet.
  vm "$SHARE/capsule-watch" pixels "$CALC_PID" 1 0,0 >"$ART/first-capture.px" 2>&1 \
    || { fail "capsule-watch cannot capture (see $ART/first-capture.px)"; return 1; }
  launch_and_wait "/Contents/MacOS/halo" "halo" "halo up" || return 1
  HALO_PID="$(vm pgrep -f '[/]Contents/MacOS/halo')"
  answer_capture_alert || return 1
  pb window move --app Calculator --x 60 --y 300 >"$ART/place.out" 2>&1
  pb window set-bounds --app TextEdit --x 420 --y 80 --width 480 --height 260 >>"$ART/place.out" 2>&1
  vmsh 'open -a TextEdit'

  # --- 1. hug ---------------------------------------------------------------
  hugged start "$EDIT_PID" || { app_log >"$ART/app.log"; fail "1. the ring never hugged TextEdit (see $ART/start.frames, $ART/app.log)"; return 1; }
  local x y w h lag
  read -r x y w h < <(rect_of start)
  # The recording outlasts the drag: peekaboo exits before the last moves land.
  follow drag "$EDIT_PID" 5 "PEEKABOO_NO_REMOTE=1 PEEKABOO_VISUAL_FEEDBACK=false $PB drag \
    --from-coords $((x + w / 2)),$((y + 14)) --to-coords $((x + w / 2 + 40)),$((y + 114)) --duration 1500 --steps 60 >/dev/null"
  # How long the ring took to reach each position the window had.
  lag="$(awk -v p="$GLOW_PAD" '
    NF != 9 || $2 == "-" { next }
    $2 " " $3 != at { at = $2 " " $3; n++; pos[n] = at; since[n] = $1 }
    $6 != "-" { for (i = n; i > done; i--) if (pos[i] == ($6 + p) " " ($7 + p)) {
                  for (j = done + 1; j <= i; j++) print 1000 * ($1 - since[j]); done = i } }
    END { for (j = done + 1; j <= n; j++) print 9999 }' "$ART/drag.frames" | sort -n \
    | awk '{ v[NR] = $1 } END { printf "%d %d %d %d", NR, v[int((NR + 1) / 2)], v[int(0.95 * NR + 0.5)], v[NR] }')"
  local moves p50 p95 worst
  read -r moves p50 p95 worst <<<"$lag"
  # The median, not p95: a guest that stalls holds the ring back too (p95 was
  # 27-181 ms), while following by the poll alone shows in every position
  # (median 194 and 198 ms, on a halo with its MOVE events cut).
  if [ "$moves" -ge 20 ] && [ "$p50" -le 100 ]; then
    say "1a. through a drag the ring reached $moves window positions $p50 ms (median), $p95 ms (p95), $worst ms (worst) after the window"
  else
    fail "1a. the ring did not follow the drag: $moves positions, median $p50 ms, p95 $p95 ms (want 20+ and a median of 100 ms at most; 9999 = never; see $ART/drag.frames)"
  fi
  hugged dragged "$EDIT_PID" || fail "1b. the ring does not hug TextEdit after the drag (see $ART/dragged.frames)"
  pb window set-bounds --app TextEdit --x 420 --y 80 --width 520 --height 300 >>"$ART/place.out" 2>&1
  if hugged resized "$EDIT_PID"; then
    say "1b. it hugs the window after the drag ($(rect_of dragged)) and after a resize ($(rect_of resized))"
  else
    fail "1b. the ring does not hug TextEdit after a resize (see $ART/resized.frames)"
  fi

  # The points every later leg samples: scan 0 on Calculator, 1 on TextEdit.
  local cx cy cw ch scans
  read -r x y w h < <(rect_of resized)
  follow calc "$CALC_PID" 0.5; read -r cx cy cw ch < <(rect_of calc)
  [ -n "$ch" ] || { fail "no Calculator window (see $ART/calc.frames)"; return 1; }
  scans="$(scan "$cx" "$cy" "$cw" "$ch") $(scan "$x" "$y" "$w" "$h")"

  # --- 2. rest --------------------------------------------------------------
  local verdict
  watch_ring rest 2 true "$(scan "$x" "$y" "$w" "$h") $(corner "$x" "$y")" || return 1
  verdict="$(look "$ART/rest.px" "$NEON" 3 round)"
  case "$verdict" in OK*) say "2. at rest: ${verdict#OK }" ;; *) fail "2. at rest: ${verdict#BAD } (see $ART/rest.px)" ;; esac

  # --- 3. flash -------------------------------------------------------------
  watch_ring flash 5 'open -a Calculator; sleep 1.8; open -a TextEdit' "$scans" || return 1
  flashed flash 0 "3. flash on Calculator"
  flashed flash 1 "3. flash on TextEdit"

  # --- 4. a reload in the middle of a flash ------------------------------------
  # halo reloads ~150 ms after a save (its FileWatch debounce), and a click
  # reaches the window ~160 ms after capsule-click starts. So the save goes
  # out a moment after the click starts; how long a moment varies with the
  # guest's load, so the delay moves until one reload lands inside a flash.
  local delay try=0 n at survived="" ms rested _b _c _w
  for delay in 0.14 0.18 0.10 0.16 0.12 0.06 0.20 0.14; do
    # TextEdit is in front now, so the clicks go to Calculator first.
    n=$((try % 2)) try=$((try + 1))
    [ "$n" = 0 ] && at="$((cx + 4)) $((cy + ch / 2))" || at="$((x + w / 2)) $((y + h / 2))"
    config '' || return 1
    next_config $'[border]\nwidth = 9'
    watch_ring "reload-$try" 2 "'$CLICK' $at left & sleep $delay; $SAVE" "$scans" || return 1
    read -r _b ms _c _w rested survived < <(flash_of "$ART/reload-$try.px" "$n" "$NEON")
    [ "$survived" = yes ] && break
  done
  if [ "$survived" = yes ] && [ "$ms" -ge 80 ] && [ "$rested" = yes ]; then
    say "4. a reload in the middle of a flash took effect and did not cut it ($ms ms; try $try, save ${delay} s after the click)"
  else
    fail "4. in $try tries no flash went on across a reload (see $ART/reload-*.px)"
  fi

  # --- 5. hide and return ------------------------------------------------------
  config $'[exclude]\napps = ["com.apple.calculator", "com.apple.TextEdit"]' || return 1
  if follow hidden "$EDIT_PID" 2 && awk 'NF == 9 { ring = $6 } END { exit ring != "-" }' "$ART/hidden.frames"; then
    say "5. with no window left to ring, the overlay is gone"
  else
    fail "5. the overlay is still up with both apps excluded (see $ART/hidden.frames)"
  fi
  next_config ''
  vmsh 'open -a TextEdit'
  watch_ring return 3 "$SAVE" "$scans" || return 1
  flashed return 1 "5. flash on the return"
  [ "$MOST_BLINKS" -ge 2 ] || fail "3. no flash showed two colours (see $ART/flash.px, $ART/return.px)"

  # --- 6. still -------------------------------------------------------------
  config $'[border]\neffect = "off"\ncolor = "#'"$PINK"$'"\nwidth = 8\ncorner-radius = 0' || return 1
  watch_ring still 2 true "$(scan "$x" "$y" "$w" "$h") $(corner "$x" "$y")" || return 1
  verdict="$(look "$ART/still.px" "$PINK" 8 square)"
  case "$verdict" in OK*) say "6. effect off: ${verdict#OK }" ;; *) fail "6. effect off: ${verdict#BAD } (see $ART/still.px)" ;; esac
  watch_ring still-focus 2 'open -a Calculator' "$scans" || return 1
  local blinks calm
  read -r blinks _b calm _c < <(flash_of "$ART/still-focus.px" 0 "$PINK")
  if [ "$blinks" = 0 ] && awk -v c="$calm" 'BEGIN { exit !(c >= 7) }'; then
    say "6. effect off: a focus change moves the ring without a flash"
  else
    fail "6. effect off: want no blink on a focus change, got $blinks, line $calm pt (see $ART/still-focus.px)"
  fi

  # --- 7. pets --------------------------------------------------------------
  # One sample every 4 pt along the line, clockwise from the top left corner,
  # the way the pets walk.
  config $'[pets]\nline-pets = ["chomp", "ghost"]\npet-lap-seconds = 4' || return 1
  local lap
  lap="$(px 'my ($x, $y, $w, $h) = @ARGV; $_ -= '"$PAD"' for $x, $y; $_ += 2 * '"$PAD"' for $w, $h;
    for (my $d = 0; $d < 2 * ($w + $h); $d += 4) {
      my @p = $d < $w ? ($x + $d, $y) : $d < $w + $h ? ($x + $w, $y + $d - $w)
            : $d < 2 * $w + $h ? ($x + 2 * $w + $h - $d, $y + $h) : ($x, $y + 2 * ($w + $h) - $d);
      printf "%d,%d ", map int, @p }' "$cx" "$cy" "$cw" "$ch")"
  watch_ring pets 5 true "$lap" || return 1
  verdict="$(px '
    my @r = rows($ARGV[0]); my $n = @{$r[0]} - 1; my $tau = 8 * atan2(1, 1);
    # Where the samples that match sit along the lap, 0..1, or nothing.
    my $where = sub { my ($row, $is) = @_; my ($s, $c, $k) = (0, 0, 0);
      for my $i (1 .. $n) { my @p = rgb($row->[$i]); next unless $is->(@p);
        $s += sin($tau * $i / $n); $c += cos($tau * $i / $n); $k++ }
      return unless $k; my $a = atan2($s, $c) / $tau; $a < 0 ? $a + 1 : $a };
    my ($seen, $gone, $first, $last, $prev, @gap) = (0, 0);
    for my $row (@r) {
      my $chomp = $where->($row, sub { $_[0] > 200 && $_[1] > 180 && $_[2] < 90 });
      my $ghost = $where->($row, sub { $_[0] > 200 && $_[1] < 60 && $_[2] < 60 });
      next unless defined $chomp && defined $ghost;
      $seen++; $first //= $row->[0]; $last = $row->[0];
      if (defined $prev) { my $d = $chomp - $prev; $d -= 1 if $d > 0.5; $d += 1 if $d < -0.5; $gone += $d }
      $prev = $chomp; my $g = $chomp - $ghost; $g += 1 if $g < 0; push @gap, 4 * $n * $g;
    }
    if ($seen < 10 || $gone <= 0) { printf "BAD saw both pets in %d frames, chomp went %.2f laps\n", $seen, $gone; exit }
    my $lap = ($last - $first) / $gone; @gap = sort { $a <=> $b } @gap; my $gap = $gap[@gap / 2];
    printf "%s one lap in %.2f s, the ghost %.0f pt behind chomp, %.0f frames a second\n",
      $lap > 3.6 && $lap < 4.4 && $gap > 20 && $gap < 50 ? "OK" : "BAD", $lap, $gap, $seen / ($last - $first);
  ' "$ART/pets.px")"
  case "$verdict" in OK*) say "7. pets: ${verdict#OK }" ;; *) fail "7. pets: ${verdict#BAD }; want 4 s and 20-50 pt (see $ART/pets.px)" ;; esac

  # --- 8. cost --------------------------------------------------------------
  local rest pets
  pets="$(cpu 10)"
  config '' || return 1
  sleep 1
  rest="$(cpu 20)"
  if awk -v c="$rest" -v m="$REST_CPU_MAX" 'BEGIN { exit !(c <= m) }'; then
    say "8. halo at rest: $rest% of a core over 20 s (at most $REST_CPU_MAX%); with pets: $pets%"
  else
    fail "8. halo at rest takes $rest% of a core (want at most $REST_CPU_MAX%; with pets: $pets%)"
  fi

  app_log >"$ART/app.log"
  snap_bonus halo-ring
  vm pkill -f "/Contents/MacOS/halo" >/dev/null 2>&1 || true
  vm pkill -x Calculator >/dev/null 2>&1 || true
  vm pkill -x TextEdit >/dev/null 2>&1 || true
  return "$VERDICT"
}
