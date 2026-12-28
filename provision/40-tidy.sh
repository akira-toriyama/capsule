#!/usr/bin/env bash
# provision/40-tidy.sh — the bake's last boot: leave <image> so that every
# clone of it logs in to a bare desktop.
#
#   usage: 40-tidy.sh <image-name> <ssh-private-key>
#
# loginwindow reopens at login every app in its persistent-apps (TAL) list
# (~/Library/Group Containers/group.com.apple.loginwindow.persistent-apps),
# and it rewrites that list only in a snapshot a few seconds after an app
# launches or quits (5.6 and 6.8 s after a kill), not at `shutdown`
# (t-sqky, 2026-12-15). The consent step quits System Settings 3 s before
# it shuts down, so the image kept [System Settings, Finder] and every
# clone reopened System Settings 2-25 s after its first ssh, in front of
# whatever the driver had opened. This boot logs in once more, kills every
# app the login reopened besides Finder, waits for the snapshot that no
# longer names them, and shuts down. Run on an image whose list is already
# clean, it reports "nothing but Finder" and changes nothing else.
#
# The TAL lines come from loginwindow's own log (subsystem
# com.apple.loginwindow.logging, category TAL), read with sudo in the
# guest; verify.sh reads the same lines to refuse an image this step did
# not tidy.
set -euo pipefail
cd "$(dirname "$0")/.."

IMG="${1:?usage: 40-tidy.sh <image-name> <ssh-private-key>}"
KEY="${2:?usage: 40-tidy.sh <image-name> <ssh-private-key>}"

export TART_NO_AUTO_PRUNE=1

say() { echo "tidy: $*"; }
die() { echo "tidy: $*" >&2; exit 1; }

RUNLOG="$(mktemp -t capsule-tidy)"
tart run "$IMG" --no-graphics >"$RUNLOG" 2>&1 &
TART_PID=$!
cleanup() { kill "$TART_PID" 2>/dev/null || true; }
trap cleanup EXIT

SSH_OPTS=(-i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
          -o LogLevel=ERROR -o ConnectTimeout=5 -o BatchMode=yes)
IP=""
for _ in $(seq 1 60); do
  kill -0 "$TART_PID" 2>/dev/null || die "tart run died — $RUNLOG"
  IP="$(tart ip "$IMG" 2>/dev/null || true)"
  [ -n "$IP" ] && ssh -n "${SSH_OPTS[@]}" "admin@$IP" true 2>/dev/null && break
  IP=""
  sleep 3
done
[ -n "$IP" ] || die "$IMG never ran an ssh command — $RUNLOG"
sshvm() { ssh -n "${SSH_OPTS[@]}" "admin@$IP" "$1"; }

# `--last boot`: the previous boot's pass is still in the log, and on a
# second run within 10 min `--last 10m` read it as this login's.
tal_log() {
  sshvm "sudo -n /usr/bin/log show --last boot --style compact --predicate 'subsystem == \"com.apple.loginwindow.logging\" AND category == \"TAL\"'" 2>/dev/null
}

# 1. The login's reopen pass. It ran 1-25 s after the first ssh answered
#    (later on a loaded host), so wait for its first line, then read the
#    log once more: the pass logs its "Launching:" lines 50 ms after it.
log=""
for _ in $(seq 1 60); do
  log="$(tal_log || true)"
  grep -q 'previouslyRunningApps count:' <<<"$log" && break
  sleep 2
done
grep -q 'previouslyRunningApps count:' <<<"$log" \
  || die "loginwindow logged no persistent-apps pass within 120 s of ssh"
sleep 5
log="$(tal_log)" || die "could not read loginwindow's log"
say "$(grep -o 'finderIsFirstEntryInAppList:.*' <<<"$log" | head -1)"
# "Launching:<bundle path>, hiddenFlag:…" — one line per reopened app.
paths="$(sed -n 's/.*persistentAppPreLaunch\] | *Launching:\(.*\.app\), hiddenFlag:.*/\1/p' <<<"$log" \
           | grep -v '/Finder\.app$' || true)"
if [ -z "$paths" ]; then
  say "login reopened nothing but Finder — $IMG is already tidy"
else
  say "login reopened: $(tr '\n' ' ' <<<"$paths")"
  # 2. Kill each one, its agents and plug-ins with it (a path match),
  #    until none is left. SIGKILL: systemsettingsagent outlived a SIGTERM
  #    by 8 s.
  gone=""
  for _ in $(seq 1 15); do
    alive=""
    while IFS= read -r p; do
      sshvm "pkill -KILL -f $(printf '%q' "$p/Contents") 2>/dev/null; sleep 1; pgrep -f $(printf '%q' "$p/Contents") >/dev/null" \
        && alive=1
    done <<<"$paths"
    [ -z "$alive" ] && { gone=1; break; }
    sleep 2
  done
  [ -n "$gone" ] || die "the reopened apps were still running after 45 s of kills"
  # 3. The list on disk is the LAST snapshot loginwindow wrote: wait for
  #    one that names none of the killed apps.
  ok=""
  for _ in $(seq 1 30); do
    last="$(tal_log | awk '/Contents:\(/ {buf = ""; on = 1}
                            on {buf = buf $0 "\n"}
                            /Persistant app list saved/ {snap = buf; on = 0}
                            END {printf "%s", snap}' || true)"
    if [ -n "$last" ]; then
      ok=1
      while IFS= read -r p; do
        grep -qF "Path = \"$p\"" <<<"$last" && ok=""
      done <<<"$paths"
      [ -n "$ok" ] && break
    fi
    sleep 2
  done
  [ -n "$ok" ] || die "loginwindow wrote no snapshot without the killed apps within 60 s"
  say "loginwindow's persistent-apps list now holds: $(sed -n 's/.*BundleID = "\(.*\)";/\1/p' <<<"$last" | tr '\n' ' ')"
fi

# Window restore is a second way back (observed 2026-08-03). The whole
# directory, not a glob: the guest shell is zsh, which aborts the command
# on an unmatched glob.
sshvm 'rm -rf ~/Library/"Saved Application State" 2>/dev/null || true'
sshvm 'sudo shutdown -h now' 2>/dev/null || true
state=""
for _ in $(seq 1 30); do
  # `tart list` fails while another session deletes a VM (see verify.sh): ask again.
  state="$(tart list 2>/dev/null | awk -v img="$IMG" '$2 == img {print $NF}' || true)"
  [ "$state" = "stopped" ] && break
  sleep 3
done
[ "$state" = "stopped" ] || die "$IMG did not stop cleanly"
say "DONE — every clone of $IMG logs in with nothing reopened but Finder"
