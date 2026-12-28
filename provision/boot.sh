#!/usr/bin/env bash
# provision/boot.sh — sourced by bake.sh and by the steps of provision/: start
# a VM of the bake, and wait for a VM slot when macOS refuses the start.
#
# macOS runs two macOS VMs at a time, whoever started them. Each stage of a bake
# boots the image anew, so the slot is free for another session between two
# stages: a bake lost it after both grants were in, and had to start over
# (2026-12-28). verify.sh waits in the same way, for the same time.
SLOT_WAIT="${CAPSULE_SLOT_WAIT:-1200}"
[[ "$SLOT_WAIT" =~ ^(0|[1-9][0-9]*)$ ]] || {
  echo "bake: CAPSULE_SLOT_WAIT is a number of seconds, not '$SLOT_WAIT'" >&2; exit 2; }

SLOT_T0=""
# slot_refused <log> — the start that wrote this log has ended. Say yes once it is
# time to start again, or no when the reason was not the VM slots. With no slot
# in time, exit 3. The refused start is the only check that cannot race
# (verify.sh, tart_run_ended). The message is tart's (2.42.0); packer passes it on.
slot_refused() {
  local holders left
  grep -q 'The number of VMs exceeds the system limit' "$1" || return 1
  holders="$(sed -n 's/.*(other running VMs: \(.*\)).*/\1/p' "$1" | tail -n 1)"
  [ -n "$holders" ] || holders="VMs that tart does not list"
  [ -n "$SLOT_T0" ] || {
    SLOT_T0=$SECONDS
    echo "bake: no free VM slot, taken by: $holders — waiting up to $SLOT_WAIT s (CAPSULE_SLOT_WAIT)"; }
  left=$((SLOT_WAIT - (SECONDS - SLOT_T0)))
  [ "$left" -gt 0 ] || {
    echo "bake: no free VM slot within $SLOT_WAIT s (CAPSULE_SLOT_WAIT), taken by: $holders" >&2
    exit 3; }
  sleep $((left < 2 ? left : 2))
}
# slot_taken — the VM ran. The next wait has its full time again.
slot_taken() {
  [ -z "$SLOT_T0" ] || echo "bake: got a VM slot"
  SLOT_T0=""
}

TART_PID=""
# start_vm <image> <ssh-private-key> [<flag of tart run>…] — boot it with no window,
# until an ssh command runs in it. It sets RUNLOG, IP and SSH_OPTS, and the VM
# ends with the script.
start_vm() {
  local img="$1" key="$2" tries=0
  shift 2
  RUNLOG="$(mktemp -t capsule-bake)"
  SSH_OPTS=(-i "$key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
            -o LogLevel=ERROR -o ConnectTimeout=15 -o BatchMode=yes)
  trap '[ -z "$TART_PID" ] || kill "$TART_PID" 2>/dev/null || true' EXIT
  while [ "$tries" -lt 60 ]; do
    if [ -z "$TART_PID" ]; then
      tart run "$img" --no-graphics "$@" >"$RUNLOG" 2>&1 &
      TART_PID=$!
      tries=0
    fi
    sleep 3
    kill -0 "$TART_PID" 2>/dev/null || {
      TART_PID=""   # it has exited; the trap must not signal its old pid
      slot_refused "$RUNLOG" && continue
      echo "bake: tart run $img died — the end of $RUNLOG:" >&2
      tail -n 5 "$RUNLOG" | sed 's/^/      /' >&2
      exit 1; }
    tries=$((tries + 1))
    IP="$(tart ip "$img" 2>/dev/null || true)"
    [ -n "$IP" ] && sshvm true 2>/dev/null && { slot_taken; return 0; }
  done
  echo "bake: $img never ran an ssh command — $RUNLOG" >&2
  exit 1
}
# sshvm <command> — run it in the shell of the guest.
sshvm() { ssh -n "${SSH_OPTS[@]}" "admin@$IP" "$@"; }
