#!/usr/bin/env bash
# provision/boot.sh — sourced by bake.sh and by the steps of provision/: start
# a VM of the bake.
#
# Each stage of a bake boots the image anew, so the VM slot is free for another
# session between two stages: a bake lost it after both grants were in, and had to
# start over (2026-12-28). So each start waits for a slot.
. provision/start-refused.sh bake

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
      start_refused "tart run $img" "$RUNLOG" || exit $?
      continue; }
    tries=$((tries + 1))
    IP="$(tart ip "$img" 2>/dev/null || true)"
    [ -n "$IP" ] && sshvm true 2>/dev/null && { start_ran; return 0; }
  done
  echo "bake: $img never ran an ssh command — $RUNLOG" >&2
  exit 1
}
# sshvm <command> — run it in the shell of the guest.
sshvm() { ssh -n "${SSH_OPTS[@]}" "admin@$IP" "$@"; }
