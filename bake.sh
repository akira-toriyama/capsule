#!/usr/bin/env bash
# capsule/bake.sh — RARE, LOCAL bake: turn the recipe into a baked,
# TCC-consented base image cached in ~/.tart. Runs on the host Mac and
# is not host-disruptive: packer provisions inside a headless VM over
# SSH, and the consent step drives the VM's screen over VNC — zero host
# windows end-to-end (gate-proven 2026-08-03, docs/design.md).
#
#   usage: ./bake.sh <vanilla-base> <output-image-name>
#   env:   CAPSULE_SLOT_WAIT=<seconds>  how long each stage waits for a VM slot
#                           (default 1200; 0 gives up at the first refusal)
#
# Stages:
#   1. host prep — capsule SSH key, peekaboo location, compile ax-dump
#   2. packer build — ships binaries + pubkey into a fresh VM (headless)
#   3. provision/30-consent-core.sh — bakes the ssh-context TCC grants
#      (Accessibility + Screen Recording for sshd-keygen-wrapper) over
#      VNC, then shuts the VM down -> consented base.
#   4. provision/40-tidy.sh — one more login, so that the login of every
#      clone reopens nothing but Finder -> reusable consented base.
# No step grants an app on its own: an app started as a child of the
# SSH session is covered by these grants (docs/design.md §An app the loop
# launches needs no signing identity).
set -euo pipefail
cd "$(dirname "$0")"
. provision/boot.sh

BASE="${1:?usage: bake.sh <vanilla-base> <output-image-name>}"
OUT="${2:?usage: bake.sh <vanilla-base> <output-image-name>}"

export TART_NO_AUTO_PRUNE=1

command -v packer >/dev/null 2>&1 || {
  echo "bake: packer not installed — run 'brew install hashicorp/tap/packer'" >&2
  echo "      (packer is third-party HashiCorp; brew is fine here — the" >&2
  echo "       source-over-brew rule binds only akira-toriyama's own CLIs)" >&2
  exit 3
}

# --- 1. host prep ---------------------------------------------------

# Durable per-host keypair for driving capsule VMs (never in git).
KEYDIR="$HOME/.tart/capsule-ssh"
KEY="$KEYDIR/id_ed25519"
if [ ! -f "$KEY" ]; then
  mkdir -p "$KEYDIR"
  ssh-keygen -t ed25519 -N "" -C "capsule" -f "$KEY" -q
  echo "bake: generated capsule SSH key at $KEY"
fi
PUBKEY="$(cat "$KEY.pub")"

# peekaboo install dir on the host (whole dir → @rpath dylibs ride along).
PEEKABOO_BIN="$(command -v peekaboo)" || {
  echo "bake: peekaboo not found on host — brew install openclaw/tap/peekaboo" >&2
  exit 3
}
PEEKABOO_DIR="$(dirname "$(dirname "$(readlink -f "$PEEKABOO_BIN")")")"

# The recipe PINS peekaboo: the bake ships whatever the host has, and the
# consent step and every run read the grants from peekaboo's report. An
# unrelated `brew upgrade` must fail the bake loudly, not change what that
# report says. To bump it, update the pin, bake under another name
# (`make bake IMAGE=<name>`), and `make verify IMAGE=<name>` for every profile.
PEEKABOO_PIN="4.11.1"
PEEKABOO_VER="$("$PEEKABOO_BIN" --version 2>/dev/null | awk '{print $2; exit}')"
[ "$PEEKABOO_VER" = "$PEEKABOO_PIN" ] || {
  echo "bake: host peekaboo is '${PEEKABOO_VER:-unreadable}' but the recipe pins $PEEKABOO_PIN" >&2
  echo "      install the pinned version, or bump PEEKABOO_PIN deliberately" >&2
  echo "      (then bake under another IMAGE and verify every profile on it)" >&2
  exit 3
}

# Compile the guest helper on the HOST (guest has no toolchain).
# capsule-click is not baked: verify.sh compiles it each run and ships it
# over the share (docs/design.md, "A synthetic event needs its sender alive").
# Without -target it would run on the host's macOS and newer ones only, and the
# guest can be older.
mkdir -p .build
swiftc -O -target "$(uname -m)-apple-macos26.0" -o .build/capsule-ax-dump helpers/ax-dump.swift
echo "bake: compiled helpers/ax-dump.swift -> .build/"

# --- 2. packer build ------------------------------------------------

echo "bake: baking $OUT from $BASE (headless — no host windows)"
tart pull "$BASE"
packer init packer/base.pkr.hcl
# A recipe that cannot be re-run is not a recipe: the previous image of this
# name goes (VMs are disposable by policy). Clone it first if you want a
# fallback while re-baking. `packer build -force` does not do it: the tart plugin
# (1.21.0) has no use for the flag, and its `tart clone` refuses a name that is
# taken (tart 2.42.0). What a refused start leaves, the plugin deletes.
if tart get "$OUT" >/dev/null 2>&1; then
  echo "bake: replacing the image $OUT"
  tart delete "$OUT"
fi
mkdir -p artifacts
# By image: two bakes of one checkout can wait side by side, and each reads its own.
PACKER_LOG="artifacts/bake-packer-$OUT.log"
until packer build \
  -var "vm_base_name=${BASE}" \
  -var "vm_name=${OUT}" \
  -var "ssh_pubkey=${PUBKEY}" \
  -var "peekaboo_dir=${PEEKABOO_DIR}" \
  -var "axdump_bin=.build/capsule-ax-dump" \
  packer/base.pkr.hcl >"$PACKER_LOG" 2>&1
do
  slot_refused "$PACKER_LOG" || {
    echo "bake: packer failed — the end of $PACKER_LOG:" >&2
    tail -n 20 "$PACKER_LOG" >&2
    exit 1; }
done
slot_taken
echo "bake: packer is done ($PACKER_LOG)"

# stage <script> [<script that follows it>…] — a step that exits 3 (no VM slot, or
# a tool that is missing) did not start, so the stages before it still count.
stage() {
  local rc=0
  "$1" "$OUT" "$KEY" || rc=$?
  [ "$rc" != 3 ] || {
    echo "bake: $OUT keeps the stages before this one — go on with:" >&2
    printf "      %s '$OUT' '$KEY'\n" "$@" >&2; }
  [ "$rc" = 0 ] || exit "$rc"
}

# --- 3. TCC consent (scripted, human-zero) --------------------------

stage ./provision/30-consent-core.sh ./provision/40-tidy.sh

# --- 4. tidy the login ------------------------------------------------

stage ./provision/40-tidy.sh

echo "bake: DONE — $OUT is baked and consented. Daily loop: make verify"
