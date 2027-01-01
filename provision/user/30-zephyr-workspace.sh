#!/bin/bash
# Copyright (c) 2026 Jim Wyatt
# SPDX-License-Identifier: MIT
# The Zephyr workspace (~2 GB). Runs as YOU, not root. This is the long one.
#
#   bash ~/two-computers-one-board/provision/user/30-zephyr-workspace.sh
#
# Idempotent: an existing workspace at the right version is left alone.
#
# THE MANIFEST FILTER
# -------------------
# Keeps the workspace at ~2 GB by skipping vendor HALs for hardware this board
# does not have - several more GB of other manufacturers' chips. It is not
# cosmetic: the home partition on this board is 8 GB.
#
# It lives in ../../west-project-filter and is READ from there, because CI now
# builds the same module set and a second copy would drift. Edit that file.
#
# NEVER `rm -rf` a module directory without filtering it out first: west would
# then be managing a project whose checkout has vanished, and every subsequent
# `west update` fails. Change the filter, then delete.
set -uo pipefail
# shellcheck source=provision/lib.sh
. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"

[ "$(id -u)" = 0 ] && fail "run this WITHOUT sudo - it installs into \$HOME"

export PATH="$HOME/.local/bin:$PATH"

WS="${ZEPHYR_WORKSPACE:-$HOME/zephyrproject}"
ZEPHYR_VERSION="${ZEPHYR_VERSION:-v4.5.1}"
PYTHON_VERSION="${WS_PYTHON:-3.13}"

# Shared with CI rather than copied into it - see the file's own header. Read,
# not sourced, so the same bytes reach `west config` here and the workflow there.
FILTER_FILE="$PROJECT/west-project-filter"
[ -r "$FILTER_FILE" ] || fail "missing $FILTER_FILE - the module filter lives there now"
FILTER="$(grep -vE '^[[:space:]]*(#|$)' "$FILTER_FILE" | head -1)"
[ -n "$FILTER" ] || fail "$FILTER_FILE has no filter line"

command -v uv >/dev/null 2>&1 || fail "uv missing - run provision/user/20-host-tools.sh first"

step "workspace venv"
mkdir -p "$WS"
if [ -x "$WS/.venv/bin/python" ]; then
  skip "$WS/.venv exists"
else
  uv venv --python "$PYTHON_VERSION" "$WS/.venv" >/dev/null 2>&1 ||
    fail "could not create $WS/.venv"
  did "created $WS/.venv (python $PYTHON_VERSION)"
fi

# Whether this environment was built to the lock file as it now is. If not -
# a pin moved, or it predates the lock - every install below runs again, and
# uv changes only what the lock now disagrees with.
ZLOCK="$PROJECT/mcu/requirements-zephyr-lock.txt"
LOCKED=0
lock_current "$WS/.venv" "$ZLOCK" && LOCKED=1

step "west + imgtool in the workspace venv"
if [ "$LOCKED" = 1 ] && [ -x "$WS/.venv/bin/west" ] && [ -x "$WS/.venv/bin/imgtool" ]; then
  skip "west and imgtool present, at the locked versions"
else
  # imgtool signs the MCUboot image; zbuild.sh calls it by this path.
  uv pip install --python "$WS/.venv/bin/python" -q \
    -c "$PROJECT/mcu/requirements-zephyr-lock.txt" \
    -b "$PROJECT/mcu/requirements-zephyr-lock.txt" west imgtool ||
    fail "could not install west/imgtool"
  did "west + imgtool installed"
fi

step "Zephyr $ZEPHYR_VERSION checkout"
# Set when the checkout moves: the modules and Zephyr's own requirements were
# for the old version, and each step below that would skip because something
# is already there must run instead.
MOVED=0
zgit() { git -c safe.directory="$WS/zephyr" -C "$WS/zephyr" "$@"; }
if [ -d "$WS/zephyr" ] && [ -f "$WS/.west/config" ]; then
  have="$(zgit describe --tags 2>/dev/null)"
  if [ "$have" = "$ZEPHYR_VERSION" ]; then
    skip "workspace at $have"
  else
    # This said "ok workspace initialized at v4.4.2" whatever the pin was. Move
    # the pin to v4.4.3 and re-run bootstrap, and every line was ok, west update
    # was skipped, the lock record then vouched for the venv, and the board
    # stayed on the old Zephyr: the failure tests/lock.bats exists to stop for
    # Python packages, left open for Zephyr itself.
    #
    # The zephyr directory is west's manifest repository, which `west update`
    # never moves - so it is moved here, the same way west init made it: the
    # one commit of the tag, no history. Local changes are not this script's
    # to throw away, so a tree with any stops the run instead.
    if [ -n "$(zgit status --porcelain --untracked-files=no 2>/dev/null)" ]; then
      fail "$WS/zephyr is at ${have:-an unknown version}, the pin is $ZEPHYR_VERSION, and it has local changes.
  Commit or discard them (git -C $WS/zephyr status), then run this again."
    fi
    echo "  moving Zephyr from ${have:-an unknown version} to $ZEPHYR_VERSION..."
    zgit fetch -q --depth=1 origin tag "$ZEPHYR_VERSION" >/dev/null 2>&1 ||
      fail "could not fetch Zephyr $ZEPHYR_VERSION into $WS/zephyr"
    zgit -c advice.detachedHead=false checkout -q "$ZEPHYR_VERSION" ||
      fail "could not check out Zephyr $ZEPHYR_VERSION in $WS/zephyr"
    MOVED=1
    LOCKED=0
    did "Zephyr moved from ${have:-an unknown version} to $ZEPHYR_VERSION"
  fi
else
  # --clone-opt=--depth=1: the one commit that is the release, not the 137,000
  # behind it. Zephyr's history is a gigabyte of git objects - measured, 1004 MB
  # against 126 MB - and it was most of the wait in this step. Nothing here
  # reads it: the build asks `git describe` for the tag, and the tag is the
  # commit that was fetched.
  # To get the history later, for `git log` or `git bisect` in Zephyr itself:
  #   git -C ~/zephyrproject/zephyr fetch --unshallow
  echo "  west init (this clones Zephyr at $ZEPHYR_VERSION, without its history)..."
  "$WS/.venv/bin/west" init -m https://github.com/zephyrproject-rtos/zephyr \
    --mr "$ZEPHYR_VERSION" --clone-opt=--depth=1 "$WS" >/dev/null 2>&1 ||
    fail "west init failed"
  did "west init at $ZEPHYR_VERSION"
fi

step "manifest filter"
# `cd "$WS"`, not `-z "$WS"`: -z is --zephyr-base, which is not how west finds a
# workspace. Read from outside, it returned empty every time, so this compared
# the filter against "" and reported "changed" on every run of an idempotent
# script. The write below always used `cd` and was therefore always correct -
# only the reporting lied, which is why it survived.
current="$(cd "$WS" && "$WS/.venv/bin/west" config manifest.project-filter 2>/dev/null || true)"
if [ "$current" = "$FILTER" ]; then
  skip "filter already set"
else
  (cd "$WS" && "$WS/.venv/bin/west" config manifest.project-filter -- "$FILTER") ||
    fail "could not set the manifest filter"
  did "manifest filter set (keeps the workspace at ~2 GB)"
fi

step "west update"
# --narrow -o=--depth=1 fetches only the tips: full history of every Zephyr
# module is several GB of git objects nobody on this board will read.
if [ "$MOVED" = 0 ] && [ -d "$WS/modules/hal/stm32" ]; then
  skip "modules already checked out (delete $WS/modules to force a refresh)"
else
  echo "  west update (the modules: about 1.3 GB on disk - this is the slow step)..."
  (cd "$WS" && "$WS/.venv/bin/west" update --narrow -o=--depth=1) >/dev/null 2>&1 ||
    fail "west update failed"
  did "modules checked out"
fi

step "Zephyr's own python requirements"
# Zephyr pins its tool versions per release; these are deliberate, and
# check-versions.sh explains why `pip list --outdated` flags them.
#
# TWO OF ZEPHYR'S FIVE LISTS, NOT ALL OF THEM
# scripts/requirements.txt is everything anyone working on Zephyr might want:
# OpenCV for its camera tests, NXP's provisioning tools, plotly, pylint, a
# second copy of clang-format. Installed whole it was 656 MB, and not one of
# those is imported by anything this project runs. What is:
#
#   requirements-base.txt        west build, the devicetree and Kconfig scripts
#   requirements-build-test.txt  twister, which mcu/ztest.sh runs
#   natsort                      imported by twister, listed by Zephyr under
#                                "run-test" with the hardware-in-the-loop tools
#
# 124 MB. A firmware build and the whole of mcu/ztest.sh pass on it, which is
# checked on every pull request by the provisioning workflow. If a Zephyr
# script you run by hand wants something more:
#   uv pip install --python ~/zephyrproject/.venv/bin/python -r ~/zephyrproject/zephyr/scripts/requirements.txt
# One import from each thing asked for below, so "already satisfied" is true of
# all three. It used to ask only for elftools, which is in the base list: a
# workspace with the base list and nothing else was reported complete, and
# mcu/ztest.sh then failed on its first import.
if [ "$LOCKED" = 1 ] &&
  "$WS/.venv/bin/python" -c 'import elftools, junitparser, natsort' 2>/dev/null; then
  skip "requirements already satisfied, at the locked versions"
else
  # Versions come from the lock file, compiled from these same lists at the
  # pinned Zephyr version (tools/update-constraints.sh).
  uv pip install --python "$WS/.venv/bin/python" -q \
    -c "$PROJECT/mcu/requirements-zephyr-lock.txt" \
    -b "$PROJECT/mcu/requirements-zephyr-lock.txt" \
    -r "$WS/zephyr/scripts/requirements-base.txt" \
    -r "$WS/zephyr/scripts/requirements-build-test.txt" \
    natsort ||
    fail "could not install Zephyr's requirements"
  did "Zephyr requirements installed (build and test)"
fi
# Only now, with every install above done: a run that died half way must find
# no record, and do them again.
lock_record "$WS/.venv" "$ZLOCK"

step "zephyr-export"
# After the requirements, not before: from Zephyr 4.5 this command imports
# jsonschema, which comes with them. Run first, it failed on a fresh board and
# on no other, because every board already set up had the package.
# THIS workspace registered, not any. Each entry in the registry is a file
# holding the path of one Zephyr's package directory, and the test was whether
# the directory of entries existed at all - so a registration left by another
# workspace, or one since deleted, counted, and this one was never exported.
# By either name. west zephyr-export registers the workspace's REAL path, so a
# ~/zephyrproject that is a link - bootstrap.sh makes one into /opt on a board
# whose home is too small - is registered as /opt/zephyrproject/..., and asked
# for only by its link name it was registered again on every run.
WS_REAL="$(cd "$WS" && pwd -P)"
if grep -rqsxF -e "$WS/zephyr/share/zephyr-package/cmake" \
  -e "$WS_REAL/zephyr/share/zephyr-package/cmake" "$HOME/.cmake/packages/Zephyr"; then
  skip "Zephyr already registered with CMake"
else
  (cd "$WS" && "$WS/.venv/bin/west" zephyr-export) >/dev/null 2>&1 ||
    fail "west zephyr-export failed"
  did "Zephyr registered with CMake"
fi

step "size"
skip "workspace: $(du -shD "$WS" 2>/dev/null | cut -f1)"

summary
