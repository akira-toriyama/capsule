# capsule — see docs/design.md for the WHY behind every target.
#
# Baking is RARE and LOCAL: GitHub-hosted CI cannot bake (Apple's
# Virtualization Framework nests Linux guests only, so a Tart macOS VM
# can't run on a hosted macOS runner). `make verify` is the DAILY op and
# is nearly free (APFS copy-on-write clone).

# The macOS of the guest, 27 or 26: it picks both the image that a bake starts
# from and the one that it makes. The tags are versions, so that a bake
# next month starts from the same macOS. vanilla suffices (gate-proven). NB: no
# trailing comments on assignments — make would keep the spaces in the value.
MACOS    ?= 27
BASE_27  := ghcr.io/cirruslabs/macos-golden-gate-vanilla:27.3
IMAGE_27 := capsule-base-27
BASE_26  := ghcr.io/cirruslabs/macos-tahoe-vanilla:26.5
IMAGE_26 := capsule-base
BASE     ?= $(BASE_$(MACOS))
IMAGE    ?= $(IMAGE_$(MACOS))
PROFILE  ?= wand
ifeq ($(IMAGE),)
$(error MACOS is 27 or 26, not '$(MACOS)')
endif

# A bare clone/pull auto-prunes the OCI cache (100 GB LRU) and could
# evict your other VMs, capsule-base included. Never let the loop do that.
export TART_NO_AUTO_PRUNE = 1

.PHONY: help bake verify export import
help:
	@echo "capsule targets:"
	@echo "  make bake                 # RARE/LOCAL: build the baked image from the recipe"
	@echo "  make verify PROFILE=wand  # DAILY: build -> clone -> :ro share -> drive -> delete"
	@echo "  … MACOS=26                # the macOS 26 guest, for any target (default: $(MACOS))"
	@echo "  make export / make import # move the image registry-free via a .tvm file"
	@echo "  (no 'push' target by design — see docs/design.md, tart#771)"
	@echo ""
	@echo "bake and verify env:"
	@echo "  CAPSULE_SLOT_WAIT=<s>  wait this long for one of the two VM slots (default 1200)"
	@echo "verify env:"
	@echo "  CAPSULE_KEEP=1     keep the clone running for post-mortem SSH"
	@echo "  CAPSULE_NO_BUILD=1 reuse the last host build (fast driver iteration)"
	@echo "  CAPSULE_REF=<ref>  build this ref, not the profile's (origin/main, fetched each run)"
	@echo "  CAPSULE_NAME=<tag> name the run <profile>-<tag>, to run beside the profile's own"
	@echo "  CAPSULE_DEPS=\"<package>=<path> ...\"  build against local packages"
	@echo "  CAPSULE_PATCH=<file>  git apply this to the build; the verdict says so"

bake:            ## rare, local: recipe -> baked image, human-zero (packer + scripted VNC consent)
	./bake.sh "$(BASE)" "$(IMAGE)"

verify:          ## daily: run the acceptance loop for PROFILE against a fresh clone
	./verify.sh "$(IMAGE)" "profiles/$(PROFILE).toml"

export:          ## registry-free .tvm — ship it WITH ~/.tart/capsule-ssh/ (image trusts only its baker)
	tart export "$(IMAGE)" "$(IMAGE).tvm"

import:
	tart import "$(IMAGE).tvm" "$(IMAGE)"

# Deliberately NO `push` target: `tart push` re-uploads all ~27 GB on
# every change (no layer reuse — cirruslabs/tart#771). Distribute via
# `make export` -> .tvm, and reserve ghcr for a real remote peer only.
