#!/usr/bin/env bash
# provision/start-refused.sh <who> — sourced by verify.sh and provision/boot.sh:
# start a VM again when macOS refused the start for a reason that passes. <who>
# begins each line of output. The messages are tart's (2.42.0); packer passes them on.
#
# Two reasons pass:
# - No VM slot. macOS runs two macOS VMs at a time, whoever started them. The
#   refused start is the only check that cannot race: a `tart list` before the
#   start missed a slot that another session took during the build (t-e794). The
#   message names only the VMs that tart runs.
# - The disk is in use. A VM locks its disk, and fails with "Internal
#   Virtualization error" when something else has it locked. `tart list` and
#   `tart get` lock an ASIF disk, the format of the macOS 27 images: they read its
#   size with `diskutil image info`, which held one for 0.6 s. With both slots
#   free, 3 of 12 starts beside a loop of `tart list` failed (2026-12-30). The
#   error does not say how long the disk stays locked, so START_TRIES limits these
#   starts.
START_WHO="${1:?usage: . provision/start-refused.sh <who>}"
START_TRIES=5
SLOT_WAIT="${CAPSULE_SLOT_WAIT:-1200}"
[[ "$SLOT_WAIT" =~ ^(0|[1-9][0-9]*)$ ]] || {
  echo "$START_WHO: CAPSULE_SLOT_WAIT is a number of seconds, not '$SLOT_WAIT'" >&2; exit 2; }

SLOT_T0="" START_T="" START_FAILS=0
# start_refused <what> <log> — <what> has ended, and wrote this log, before its VM
# answered. Return 0 once it is time to start it again, 3 with no slot in time, or 1
# for any other reason. It says why it returns 3 or 1.
start_refused() {
  local what="$1" log="$2" holders left=2 times=""
  if grep -q 'The number of VMs exceeds the system limit' "$log"; then
    holders="$(sed -n 's/.*(other running VMs: \(.*\)).*/\1/p' "$log" | tail -n 1)"
    [ -n "$holders" ] || holders="VMs that tart does not list"
    [ -n "$SLOT_T0" ] || {
      SLOT_T0=$SECONDS
      echo "$START_WHO: no free VM slot, taken by: $holders — waiting up to $SLOT_WAIT s (CAPSULE_SLOT_WAIT)"; }
    left=$((SLOT_WAIT - (SECONDS - SLOT_T0)))
    [ "$left" -gt 0 ] || {
      echo "$START_WHO: no free VM slot within $SLOT_WAIT s (CAPSULE_SLOT_WAIT), taken by: $holders" >&2
      return 3; }
  elif grep -q 'Internal Virtualization error' "$log" && [ "$((START_FAILS += 1))" -lt "$START_TRIES" ]; then
    echo "$START_WHO: Internal Virtualization error, as when \`tart list\` reads the disk — starting again ($START_FAILS of $((START_TRIES - 1)))"
  else
    [ "$START_FAILS" -lt "$START_TRIES" ] || times=" $START_FAILS times"
    echo "$START_WHO: $what failed$times — the end of $log:" >&2
    tail -n 20 "$log" | sed 's/^/        /' >&2
    return 1
  fi
  # Short, to win the slot from a session that polls `tart list` every 10 s:
  # with 15 s here, one start every 19 s, two waits of 1200 s got none of the
  # slots that came free (2026-12-22).
  sleep $((left < 2 ? left : 2))
  START_T=$SECONDS
}
# start_ran — the VM ran. The next start gets the full wait and all its tries.
start_ran() {
  [ -z "$SLOT_T0" ] || echo "$START_WHO: got a VM slot after $((START_T - SLOT_T0)) s"
  SLOT_T0="" START_FAILS=0
}
