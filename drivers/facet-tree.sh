#!/usr/bin/env bash
# capsule driver: facet — tree sidebar env-proof.
#
# Sourced by verify.sh, which has already cloned a consented VM, shared
# the host-built Facet.app read-only, and installed
# fixtures/facet-tree.toml as the guest's ~/.config/facet/config.toml.
# Everything below runs on the HOST and reaches the guest through
# verify.sh's helpers (vm, vmsh, pb, launch_and_wait, ax_wait,
# assert_labels, snap_bonus, app_log, fail, say).
#
# facet is a two-mode binary: no args = SERVER (agent-only, no panel),
# any recognised flag = CLIENT (posts a DistributedNotificationCenter
# control to the server, exits 0). launch_app starts the server as a
# direct child of the SSH session (inheriting the baked AX grant);
# summoning the tree is a second, client-mode invocation of the same
# shared binary.

drive() {
  # Ready = the server's first catalog refresh: Controller.start installs
  # the DNC observer before it, and a view summoned after it has the
  # fixture's workspaces to show.
  launch_and_wait "/Contents/MacOS/facet" "facet server" "refresh fetched" || return 1
  app_log >"$ART/app.log"

  # Client mode exits 0 once a server runs and the command is posted over
  # the DNC, so the summon itself proves nothing — the AX assert below
  # does. It is also FIRE-AND-FORGET: a post that lands before the server has
  # registered its observer is dropped on the floor with no error, and a
  # loaded host makes that window wide (measured 2026-08-11: a run whose
  # app.log carried no `dnc cmd=view:tree` line at all, so the tree was
  # never asked to open — the assert then blamed rendering). `view --open` is
  # documented idempotent, so the poll re-sends it each round rather
  # than trusting the first one.
  #
  # AX tier (the human-zero-forever signal). ax_wait walks the raw AX
  # tree via capsule-ax-dump — peekaboo's inspect-ui shows the SwiftUI
  # tree as ONE opaque childless element (the reason the helper exists;
  # see helpers/ax-dump.swift). The workspace rows surface as AXHeading
  # desc="WORKSPACE · ALPHA" — the label is small-caps-styled, so the
  # asserts match case-insensitively rather than encoding the styling.
  local ok=""
  for _ in $(seq 1 10); do
    vm "$GUEST_APP/Contents/MacOS/facet" view --open tree
    ax_wait facet tree-ax 1 -i "Alpha" && { ok=1; break; }
  done
  if [ -z "$ok" ]; then
    app_log >"$ART/app.log"
    fail "tree never showed the fixture workspaces (see $ART/tree-ax.txt, $ART/app.log)"
    return 1
  fi

  # Both fixture labels, not just the poll sentinel: one label present
  # + one missing would mean facet loaded SOME config but not ours.
  assert_labels -i "$ART/tree-ax.txt" "tree is missing fixture workspaces" \
    Alpha Beta || return 1
  say "tree open — AX lists workspaces Alpha / Beta"

  snap_bonus facet-tree

  vm pkill -f "/Contents/MacOS/facet" >/dev/null 2>&1 || true
  return 0
}
