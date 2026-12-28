#!/bin/bash
# Copyright (c) 2026 Jim Wyatt
# SPDX-License-Identifier: MIT
# Take a stock, freshly flashed Arduino UNO Q to a working hybrid dev board.
#
#   git clone https://github.com/jim-wyatt/two-computers-one-board.git ~/two-computers-one-board
#   cd ~/two-computers-one-board && ./bootstrap.sh
#
# Run it as YOURSELF, not as root: it calls sudo for the parts that need it and
# keeps everything else owned by you. A bootstrap that runs wholly as root
# leaves a $HOME full of root-owned files, which is the most common way this
# kind of script half-works.
#
# IDEMPOTENT. Re-running is the recovery path: every step reports "changed" or
# "already correct", so a run that died halfway is fixed by running it again,
# not by unpicking what it did.
#
# WHAT IT SETS UP, WITH NO OPTIONS
# --------------------------------
# The board the course is taught on, whole: the toolchain, this project's
# firmware, and the three things that make it a board you can use from the
# computer next to it.
#
#   - the CPU-bars demo on the LED matrix, from boot      (--no-cpu-bars)
#   - the course, served by the board on port 8080        (--no-learning)
#   - network and a drive over the USB cable               (--no-usb-gadget)
#
# They were options once. Someone following the setup page then had to know to
# ask for the demo the exercises are built on, and found out about the web page
# by wondering where it was. Each costs something - the demo holds the MCU's
# serial port, the web server has no password, the USB link takes the port from
# adb and switches SSH on - and the notice printed before anything happens says
# so, with the option that leaves it out. --minimal leaves out all three.
#
# WHAT IT STILL DOES NOT DO, UNLESS ASKED
# ---------------------------------------
#   - purge the Arduino packages (--with-purge; it is the one step you cannot
#     casually undo, and the stock MCU firmware is not ours to redistribute)
#   - remove the browser, the desktop, Docker and the GPU compute tools, about
#     1.6 GB of the root (--with-slim). Nothing here uses them, and the list
#     of what went is saved first, but a monitor gets no desktop afterwards
#     and App Lab would need Docker back
#   - keep the microcontroller's temperature log on Linux, with a graph on the
#     web server (--with-temp-log). It takes the serial port over from the
#     CPU-bars demo, so it is that demo's alternative and not an addition
#   - turn the LED matrix into a build light for a GitHub Actions workflow
#     (--with-buildlight). The panel and the serial port go to it, instead of
#     to the demo or the temperature log; it is a third alternative
#   - serve a BME680's readings to a phone over Bluetooth LE
#     (--with-ble-sensor). Bluetooth comes back on for it, the one exception
#     to what 10-optimize-board.sh switches off; it is a fourth alternative
#     for the serial port. Needs the part, which has not been tried yet
#   - arm the hardware watchdog (--with-watchdog) or tighten the EFI
#     partition's permissions (--with-esp-lockdown). Each has been run on one
#     board, through reboots, and that is all: one can reset the board and the
#     other edits the fstab entry it boots from
#   - add a rescue boot entry (--with-rescue-entry, or --with-recovery for it
#     and boot counting together). It is built and tested as code and has not
#     been booted on a board yet
#   - install the tool that plans two root filesystems (--with-root-slots).
#     It writes nothing to the disk: `unoq-root plan` is a dry run, and the
#     split itself is a separate step, by hand, not in this release (#169)
#
# TIME AND SPACE: 18 minutes 59 seconds on a factory-restored board over home
# broadband, with no options, timed on 2026-10-11. The Zephyr workspace (~2 GB) and SDK (~0.8 GB) are most of the
# download, and 3.3 GB ends up in the home directory. Make sure you have ~6 GB
# free: the builds and the drive image need room as well.
set -uo pipefail

PROJECT="$(cd "$(dirname "$0")" && pwd)"
cd "$PROJECT" || exit 1
# shellcheck source=provision/lib.sh
. "$PROJECT/provision/lib.sh"

WITH_PURGE=0
WITH_SLIM=0
WITH_CPU_BARS=1
WITH_USB_GADGET=1
WITH_LEARNING=1
WITH_WATCHDOG=0
WITH_ESP_LOCKDOWN=0
WITH_BOOT_COUNTING=0
WITH_RESCUE_ENTRY=0
WITH_ROOT_SLOTS=0
WITH_TEMP_LOG=0
WITH_BUILDLIGHT=0
WITH_BLE_SENSOR=0
SKIP_MCU=0

usage() {
  sed -n '2,/^set -uo pipefail$/p' "$0" | sed '$d'
  cat <<'EOF'

Leave out something that is on by default:
  --no-cpu-bars       no LED-matrix demo at boot (65). It holds /dev/ttyHS1.
  --no-learning       no web server for the course on port 8080 (75)
  --no-usb-gadget     no network and drive over USB (95). Keeps adb on the
                      USB port, and leaves SSH as it was.
  --minimal           none of those three

Add something that is not:
  --with-purge        also remove the Arduino Debian packages (55)
  --with-slim         also remove the browser, the desktop, Docker and the GPU
                      compute tools (56): about 1.6 GB of the root. The list
                      of what goes is saved first, in
                      ~/uno-q-backup/slim-removed-packages.txt, and it refuses
                      if apt would take anything the board needs. No desktop
                      on a monitor afterwards; App Lab would need Docker back.
  --with-temp-log     keep the microcontroller's temperature log on Linux
                      instead of running the CPU-bars demo (66), with a graph
                      at http://<board>:8080/data/. The two cannot share the
                      serial port. A board that has it keeps it on a re-run.
  --with-buildlight   show a GitHub Actions workflow's latest run on the LED
                      matrix instead of the CPU-bars demo (67): a check, a
                      cross, a moving bar, or a question mark. Settings, and
                      a token if you want one, in /etc/unoq/buildlight.env.
                      Not with --with-temp-log: they want the same port. A
                      board that has it keeps it on a re-run.
  --with-ble-sensor   serve a BME680's temperature, humidity and pressure over
                      Bluetooth LE instead of running the CPU-bars demo (68),
                      as the Environmental Sensing service a phone app such
                      as nRF Connect reads. Switches Bluetooth back on. Not
                      with --with-temp-log or --with-buildlight: the same
                      port. A board that has it keeps it on a re-run.
  --with-watchdog     also arm the hardware watchdog (80): the board resets if
                      systemd stops for 30s. It came through one firmware build
                      under heavy swap without firing; it has never been made
                      to fire on purpose.
  --with-esp-lockdown also make the EFI partition root-only (85). Edits the
                      /etc/fstab entry the board boots from, backed up first.
  --with-boot-counting
                      also boot new kernels on trial (82): one that does not
                      come up with SSH three times running is set aside for
                      the previous kernel.
  --with-rescue-entry also add a rescue boot entry (84): SSH over the USB
                      cable at 169.254.77.1 from a system that mounts no root
                      filesystem. Sorts below every kernel, so it is reached
                      only by fallback or on purpose. Never booted by this
                      run; needs your SSH key in ~/.ssh/authorized_keys.
  --with-recovery     --with-boot-counting and --with-rescue-entry together
  --with-root-slots   also install root's copy of unoq-root (86), whose
                      `plan` shows how this board's root would be split into
                      two 10 GiB roots, and the exact sfdisk script. It only
                      reads; the split is a separate step, by hand, not in
                      this release (issue #169).

  --skip-mcu          do not build or flash the MCU firmware
  -h, --help          this

--with-cpu-bars, --with-learning, --with-usb-gadget and --everything are still
accepted: the first three ask for what now happens anyway, and --everything
adds --with-purge and --with-boot-counting.
EOF
}

for arg in "$@"; do
  case "$arg" in
    --with-purge) WITH_PURGE=1 ;;
    # Not in --everything: it takes away the desktop someone with a monitor
    # may be using, and that is asked for by name.
    --with-slim) WITH_SLIM=1 ;;
    --no-cpu-bars) WITH_CPU_BARS=0 ;;
    --no-usb-gadget) WITH_USB_GADGET=0 ;;
    --no-learning) WITH_LEARNING=0 ;;
    --minimal)
      WITH_CPU_BARS=0
      WITH_USB_GADGET=0
      WITH_LEARNING=0
      ;;
    # Once the way to ask for these. They are the default now, and a command
    # copied from an older page must go on meaning what it meant.
    --with-cpu-bars) WITH_CPU_BARS=1 ;;
    --with-usb-gadget) WITH_USB_GADGET=1 ;;
    --with-learning) WITH_LEARNING=1 ;;
    --with-watchdog) WITH_WATCHDOG=1 ;;
    --with-esp-lockdown) WITH_ESP_LOCKDOWN=1 ;;
    --with-boot-counting) WITH_BOOT_COUNTING=1 ;;
    --with-rescue-entry) WITH_RESCUE_ENTRY=1 ;;
    # Not in --everything either: it leads to a step that rewrites the
    # partition table, and that is asked for by name or not at all.
    --with-root-slots) WITH_ROOT_SLOTS=1 ;;
    # The "one command" of #170, as far as it exists: both halves of the
    # recovery path that are built. The rescue entry is not in --everything:
    # it has yet to be booted on any board.
    --with-recovery)
      WITH_BOOT_COUNTING=1
      WITH_RESCUE_ENTRY=1
      ;;
    --with-temp-log) WITH_TEMP_LOG=1 ;;
    --with-buildlight) WITH_BUILDLIGHT=1 ;;
    --with-ble-sensor) WITH_BLE_SENSOR=1 ;;
    # The watchdog and the EFI lockdown are in neither the default nor
    # --everything, on purpose. For those two the evidence is one board: each
    # ran there and came back from reboots, the watchdog through a firmware
    # build with swap nearly full. That is a board it works on, not a reason to
    # switch it on for everybody - one can reset the board mid-build, the other
    # edits the fstab entry it boots from. Each has to be asked for by name
    # until it has been seen on more than one.
    # Boot counting is in --everything: on its own board it went through a
    # counted boot and was marked good, and what it risks is a kernel that has
    # yet to be installed, with the previous one there to fall back to.
    --everything)
      WITH_PURGE=1
      WITH_BOOT_COUNTING=1
      WITH_CPU_BARS=1
      WITH_USB_GADGET=1
      WITH_LEARNING=1
      ;;
    --skip-mcu) SKIP_MCU=1 ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "unknown argument: $arg (try --help)" >&2
      exit 2
      ;;
  esac
done

[ "$(id -u)" = 0 ] && fail "run this as yourself, not with sudo - it calls sudo where needed"

# The temperature logger and the CPU-bars demo both hold /dev/ttyHS1, so a run
# sets up one of them. A board that already logs goes on logging: re-running
# this is the recovery path, and handing the port back to the demo is not a
# recovery, it is a choice - provision/66-temp-log.sh says how to make it.
#
# The build light is the third program that holds it, and the same goes for
# it. Asked for by name, either one wins over what the board already runs; the
# two together are refused, since only one of them could have the port.
if [ "$WITH_TEMP_LOG" = 1 ] && [ "$WITH_BUILDLIGHT" = 1 ]; then
  echo "--with-temp-log and --with-buildlight both want the serial port to the MCU: pick one" >&2
  exit 2
fi
# The Bluetooth sensor is the fourth, with the same rule.
if [ "$WITH_BLE_SENSOR" = 1 ] && { [ "$WITH_TEMP_LOG" = 1 ] || [ "$WITH_BUILDLIGHT" = 1 ]; }; then
  other=--with-buildlight
  [ "$WITH_TEMP_LOG" = 1 ] && other=--with-temp-log
  echo "--with-ble-sensor and $other both want the serial port to the MCU: pick one" >&2
  exit 2
fi
unit_enabled() {
  [ "$(systemctl show "$1" -p UnitFileState --value 2>/dev/null)" = enabled ]
}
TEMP_LOG_KEPT=0
BUILDLIGHT_KEPT=0
BLE_SENSOR_KEPT=0
if [ "$WITH_TEMP_LOG" = 0 ] && [ "$WITH_BUILDLIGHT" = 0 ] && [ "$WITH_BLE_SENSOR" = 0 ]; then
  if unit_enabled unoq-buildlight.service; then
    WITH_BUILDLIGHT=1
    BUILDLIGHT_KEPT=1
  elif unit_enabled unoq-temp-log.service; then
    WITH_TEMP_LOG=1
    TEMP_LOG_KEPT=1
  elif unit_enabled unoq-ble-sensor.service; then
    WITH_BLE_SENSOR=1
    BLE_SENSOR_KEPT=1
  fi
fi
[ "$WITH_TEMP_LOG" = 1 ] && WITH_CPU_BARS=0
[ "$WITH_BUILDLIGHT" = 1 ] && WITH_CPU_BARS=0
[ "$WITH_BLE_SENSOR" = 1 ] && WITH_CPU_BARS=0

# The user-level steps install cmake, ninja, west and uv into ~/.local/bin. On a
# board that has been logged into since, the login shell put that on PATH. On a
# first run it did not exist at login, so nothing did - and everything after
# the step that created it could not find what it had just installed.
export PATH="$HOME/.local/bin:$PATH"

# A SHELL ADB STARTED, BUT DID NOT LOG IN.
#
# adbd hands its shells Android's environment: TMPDIR=/data/local/tmp, which
# does not exist on this Debian, and umask 0000. The stock image corrects both
# in /etc/profile.d/50-fix-adb-shell.sh, which only a login shell reads - so
# `adb shell` typed at a prompt is fine, and `adb shell '<command>'` is not.
# Found on a 2 GB board started that way: uv's installer died in mktemp in
# step 20, saying only "check network access", and every file the user steps
# had written so far was writable by anyone.
#
# Put right here, for this run and every step under it, rather than refused:
# the corrections are the ones the image itself makes. A TMPDIR that exists is
# somebody's choice and is kept, and so is any umask that already keeps other
# users from writing.
ENV_FIXED=""
if [ -n "${TMPDIR:-}" ] && [ ! -d "$TMPDIR" ]; then
  ENV_FIXED="TMPDIR=$TMPDIR, which does not exist, is now /tmp"
  export TMPDIR=/tmp
fi
if [ $((8#$(umask) & 8#0002)) -eq 0 ]; then
  ENV_FIXED="${ENV_FIXED:+$ENV_FIXED; }umask $(umask), which lets anyone write what this creates, is now 0002"
  umask 0002
fi

# Tells each step it is one of many, so that warnings about the board as a
# whole are left for the end of this script. -E carries it through sudo.
export UNOQ_IN_BOOTSTRAP=1

# --- what this is about to do ----------------------------------------------

# Said before anything happens, not discovered afterwards. The two-line install
# in the README is all most people read, and it used to be possible to lose a
# sketch, the desktop and App Lab on the strength of it.
#
# A pause, not a prompt: a prompt would stop this being runnable unattended,
# and re-running it unattended is the recovery path. Only on a terminal, so a
# script driving this is not held up for a notice nobody is reading.
echo
echo "This will change this board. With the options given, it will:"
echo
echo "  - switch off the desktop, Arduino's services, Docker and automatic updates"
echo "  - upgrade the installed packages"
echo "  - install the Zephyr SDK and workspace into $HOME (~3 GB)"
[ "$SKIP_MCU" = 0 ] &&
  echo "  - REPLACE THE FIRMWARE ON THE MICROCONTROLLER (the stock image is saved first)"
[ "$WITH_PURGE" = 1 ] &&
  echo "  - REMOVE THE ARDUINO PACKAGES (--with-purge; hard to undo)"
[ "$WITH_SLIM" = 1 ] &&
  echo "  - REMOVE THE BROWSER, THE DESKTOP, DOCKER AND THE GPU TOOLS, about 1.6 GB (--with-slim; the list is saved first, to put them back)"
[ "$WITH_CPU_BARS" = 1 ] &&
  echo "  - run the CPU-bars demo from boot, which holds the serial port to the microcontroller (--no-cpu-bars to leave it out)"
if [ "$TEMP_LOG_KEPT" = 1 ]; then
  echo "  - keep the temperature logger this board already runs, instead of the CPU-bars demo"
elif [ "$WITH_TEMP_LOG" = 1 ]; then
  echo "  - log the microcontroller's temperature from boot INSTEAD OF the CPU-bars demo, which it stops and disables (--with-temp-log)"
fi
if [ "$BUILDLIGHT_KEPT" = 1 ]; then
  echo "  - keep the build light this board already runs, instead of the CPU-bars demo"
elif [ "$WITH_BUILDLIGHT" = 1 ]; then
  echo "  - show a GitHub Actions workflow on the LED matrix INSTEAD OF the CPU-bars demo, which it stops and disables, polling api.github.com once a minute (--with-buildlight)"
fi
if [ "$BLE_SENSOR_KEPT" = 1 ]; then
  echo "  - keep the Bluetooth sensor this board already runs, instead of the CPU-bars demo"
elif [ "$WITH_BLE_SENSOR" = 1 ]; then
  echo "  - switch Bluetooth back on and serve the BME680's readings over it, to anything in range, INSTEAD OF the CPU-bars demo, which it stops and disables (--with-ble-sensor)"
fi
[ "$WITH_LEARNING" = 1 ] &&
  echo "  - serve the course on port 8080, with no password, to anything that can reach the board (--no-learning)"
[ "$WITH_USB_GADGET" = 1 ] &&
  echo "  - make the USB port a network link and a drive: adb stops working, SSH is switched on, and the port can no longer host devices (--no-usb-gadget)"
[ "$WITH_WATCHDOG" = 1 ] &&
  echo "  - arm the hardware watchdog: the board RESETS ITSELF if systemd stalls (--with-watchdog; held through one loaded build, on one board)"
[ "$WITH_ESP_LOCKDOWN" = 1 ] &&
  echo "  - edit the /boot/efi line of /etc/fstab, the partition this board boots from (--with-esp-lockdown; backed up first)"
[ "$WITH_BOOT_COUNTING" = 1 ] &&
  echo "  - boot every new kernel on trial, falling back to the previous one by itself (--with-boot-counting)"
[ "$WITH_RESCUE_ENTRY" = 1 ] &&
  echo "  - add a rescue boot entry to the EFI partition, below every kernel; the default is not changed (--with-rescue-entry)"
[ "$WITH_ROOT_SLOTS" = 1 ] &&
  echo "  - install root's copy of unoq-root, which plans two root filesystems; nothing on the disk is changed, and the split is a separate step by hand (--with-root-slots)"
echo
echo "Every change is listed, with how to undo it, in docs/setup.md."
if [ -t 0 ]; then
  echo "Ctrl-C now if that is not what you want. Starting in 10 seconds..."
  sleep 10
fi

# --- preflight -------------------------------------------------------------

step "preflight"

# `compatible` is a list of NUL-separated strings, most-specific first. It has
# to be split ON the NULs, not stripped OF them: `tr -d` concatenated the three
# tokens into "arduino,imolaqcom,qrb2210qcom,qcm2290", which matches neither
# board, so this check warned "unrecognized board" on every UNO Q and every
# VENTUNO Q it ever ran on - an identity check that had never once identified
# anything.
#
# Not called BOARD. env.sh exports BOARD=arduino_uno_q for west, and a login
# shell has sourced it on every board that has been bootstrapped once - so
# assigning to BOARD here changed the EXPORTED value, and zbuild.sh asked west
# to build for "arduino,imola". The first run on a fresh board, with nothing
# exported yet, built fine; every re-run failed the build and skipped the flash.
#
# The VENTUNO Q is a different board, which this project does not target.
# Nothing here was written for it or tried on it, so it stops here, before
# changing anything, rather than half-provisioning a board it does not know.
COMPATIBLE="$(tr '\0' '\n' <"$SYSROOT/sys/firmware/devicetree/base/compatible" 2>/dev/null | head -1)"
case "$COMPATIBLE" in
  arduino,imola) skip "board: Arduino UNO Q ($COMPATIBLE)" ;;
  arduino,monza) fail "this is an Arduino VENTUNO Q ($COMPATIBLE). This project is for the UNO Q only, and nothing was changed." ;;
  "") warn "cannot read the devicetree - this may not be an UNO Q. Continuing." ;;
  *) warn "unrecognized board '$COMPATIBLE' - written for arduino,imola. Continuing." ;;
esac

[ -n "$ENV_FIXED" ] && warn "this shell was not a login shell: $ENV_FIXED"

# The October 2025 factory image boots 6.16.7, a versioned kernel package with
# no meta package beside it, so no upgrade moves it on, and it names the status
# LEDs the way kernels before 7.0 did. Everything else works on it; LED 1 and
# LED 2 stay dark. Said now, so it is not first heard of in step 50.
if [ -e "$SYSROOT/sys/class/leds/red:user" ] && [ ! -e "$SYSROOT/sys/class/leds/unoq:user-red1" ]; then
  warn "kernel $(uname -r) is older than this project's LED names: step 50 says what to install"
fi

# Made now, as you. Steps that run as root keep HOME (sudo -E), and a tool one
# of them runs can make ~/.cache on a board that has none yet. It is then
# root's, and uv in step 20 cannot make its cache in it. Found on a 2 GB board
# that had been used before and had no ~/.cache.
if [ ! -d "$HOME/.cache" ]; then
  mkdir -p "$HOME/.cache" && did "made $HOME/.cache, as $(id -un)"
elif [ ! -w "$HOME/.cache" ] || { [ -e "$HOME/.cache/uv" ] && [ ! -w "$HOME/.cache/uv" ]; }; then
  fail "$HOME/.cache, or uv's directory in it, is not writable by $(id -un):
        sudo chown -R $(id -un): $HOME/.cache   and run this again"
fi

# SUDO, ONCE, AND THEN KEPT
# -------------------------
# sudo remembers a password for fifteen minutes. The Zephyr workspace alone
# takes longer than that to download, and the steps after it need root. So
# "once, cached for the run" was true only on a board with passwordless sudo,
# which is what this was developed on; a stock board asks again, an hour in, at
# a prompt nobody is sitting at. The first stock board to be looked at after a
# factory restore showed it: its sudo wants a password.
#
# So the timestamp is refreshed once a minute for as long as this script is
# alive - ALWAYS, not only when a password seems to be needed. Deciding that
# was tried twice and is not worth depending on:
#
#   sudo -n true        true for an account that needs a password and used
#                       sudo a minute ago, so the refresher never started
#   sudo -n -k -v       the careful version. False on a machine whose sudo
#                       needs no password at all, under one sudo
#                       implementation, and true under another
#
# A refresher on a passwordless machine is one command a minute that does
# nothing. One that is missing where it was needed is the original failure. So
# the probe below only chooses the wording, and nothing rests on it.
if sudo -n -k true 2>/dev/null; then
  skip "sudo available without a password"
else
  echo "  sudo will prompt for your password, once."
fi
# `sudo -n true` first: if a command already runs without a prompt, that is
# the whole of what is needed, and `sudo -v` must not be asked. -v wants a
# password unless EVERY rule for the account is NOPASSWD, so on a board with one
# rule that needs a password and one that does not, it prompts on a terminal
# and fails outright without one (over ssh, from a script) - for a run in which
# nothing would have asked. Found by the second run on a real board.
sudo -n true 2>/dev/null || sudo -v || fail "sudo is required"
# -n, so that if the timestamp has lapsed anyway the refresher stops quietly
# rather than putting a second prompt in the middle of somebody else's output;
# the step that needs root will then ask, which is no worse than before. It
# ends with this script, by the trap and by the check on $$. Its output is
# closed so that the sleep it leaves behind for up to a minute does not hold a
# pipe open (adb shell, | tee) after the script has finished.
(
  while kill -0 "$$" 2>/dev/null; do
    sleep 60
    sudo -n -v 2>/dev/null || exit 0
  done
) >/dev/null 2>&1 </dev/null &
SUDO_KEEPALIVE=$!
# shellcheck disable=SC2064  # the PID is known now, and must not change
trap "kill $SUDO_KEEPALIVE 2>/dev/null" EXIT

FREE_MB=$(df -Pm "$HOME" | awk 'NR==2 {print $4}')
# Asked only of a board that still has the downloading ahead of it. On a second
# run the SDK and the workspace are already there, about 3 GB of them, and this
# warned that there was not room for what was sitting on the disk.
#
# "Already there" is the test each step uses for itself, not a directory
# existing: an SDK is its compiler, and a workspace is its modules, which are
# the last and largest thing fetched. A run interrupted half way has the
# directories and still has the downloading to do.
INSTALLED_WS="${ZEPHYR_WORKSPACE:-$HOME/zephyrproject}"
# The SDK that will be asked for, not any SDK: an older one lying about does
# not save the download. Same default as provision/user/25-zephyr-sdk.sh.
INSTALLED_SDK="$HOME/zephyr-sdk-${ZEPHYR_SDK_VERSION:-1.0.1}"
if [ -d "$INSTALLED_WS/modules/hal/stm32" ] &&
  { [ -x "$INSTALLED_SDK/gnu/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc" ] ||
    [ -x "$INSTALLED_SDK/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc" ]; }; then
  skip "${FREE_MB} MB free in $HOME (the SDK and workspace are already installed)"
elif [ "$FREE_MB" -lt 6000 ] && [ -z "${ZEPHYR_WORKSPACE:-}" ] &&
  [ ! -e "$HOME/zephyrproject" ] && [ ! -L "$HOME/zephyrproject" ]; then
  # THE 2 GB BOARD. Its home is a 3.6 GB partition, 2.9 GB of it free on the
  # one looked at, and the workspace alone is ~2 GB of the 3.3 GB this needs.
  # Its root is 9.8 GB. So the workspace goes on the root, in /opt, owned by
  # you, and ~/zephyrproject is a link to it: every script, and every path in
  # the course, still says ~/zephyrproject. The SDK stays in home: it is the
  # smaller part, and 25-zephyr-sdk.sh has no other place for it.
  #
  # Only for a workspace that does not exist yet, and never over a
  # ZEPHYR_WORKSPACE you set: either of those is a choice already made. And
  # only where it helps: /opt on another filesystem, with more room than home.
  # A workspace already in /opt, whose link has gone, is linked again whatever
  # the room, because the alternative is a second copy in the smaller place.
  # UNOQ_OPT_DIR is for the tests, which cannot write to /opt.
  OPT_DIR="${UNOQ_OPT_DIR:-/opt}"
  HOME_MOUNT="$(df -Pm "$HOME" | awk 'NR==2 {print $6}')"
  read -r OPT_FREE_MB OPT_MOUNT < <(df -Pm "$OPT_DIR" 2>/dev/null | awk 'NR==2 {print $4, $6}')
  if [ -d "$OPT_DIR/zephyrproject/.west" ] ||
    { [ "${OPT_MOUNT:-}" != "$HOME_MOUNT" ] && [ "${OPT_FREE_MB:-0}" -ge 3500 ] &&
      [ "$OPT_FREE_MB" -gt "$FREE_MB" ]; }; then
    warn "only ${FREE_MB} MB free in $HOME - the Zephyr workspace goes in $OPT_DIR (${OPT_FREE_MB:-?} MB free) instead"
    sudo install -d -o "$(id -un)" -g "$(id -gn)" -m 0755 "$OPT_DIR/zephyrproject" ||
      fail "could not make $OPT_DIR/zephyrproject"
    ln -s "$OPT_DIR/zephyrproject" "$HOME/zephyrproject" ||
      fail "could not link $HOME/zephyrproject to $OPT_DIR/zephyrproject"
    # REVERT: rm ~/zephyrproject && sudo rm -rf /opt/zephyrproject
    did "$HOME/zephyrproject -> $OPT_DIR/zephyrproject"
  else
    warn "only ${FREE_MB} MB free in $HOME - the SDK and workspace need ~3 GB, and the builds more"
  fi
elif [ "$FREE_MB" -ge 2000 ] && [ -L "$HOME/zephyrproject" ] && [ -d "$HOME/zephyrproject" ] &&
  [ "$(df -Pm "$HOME/zephyrproject/" | awk 'NR==2 {print $6}')" != "$(df -Pm "$HOME" | awk 'NR==2 {print $6}')" ]; then
  # A run picked up again after the link was made: home has only the SDK and
  # the small things to hold, which came to 1.3 GB on the 2 GB board.
  skip "${FREE_MB} MB free in $HOME (the workspace is on another partition)"
elif [ "$FREE_MB" -lt 6000 ]; then
  warn "only ${FREE_MB} MB free in $HOME - the SDK and workspace need ~3 GB, and the builds more"
else
  skip "${FREE_MB} MB free in $HOME"
fi

# The rescue entry takes no passwords, so 84 refuses without a key to let in.
# Asked here, before an hour of work, rather than by 84 near the end, where a
# refusal stops the run ahead of the USB link.
if [ "$WITH_RESCUE_ENTRY" = 1 ]; then
  grep -qE '^[^#]*(ssh-|ecdsa-|sk-)' "$HOME/.ssh/authorized_keys" 2>/dev/null ||
    fail "--with-rescue-entry needs an SSH key in $HOME/.ssh/authorized_keys: the
        rescue system takes no passwords. From your computer: ssh-copy-id $(id -un)@<board>"
  skip "an SSH key in $HOME/.ssh/authorized_keys, for the rescue entry"
fi

# THE CLOCK, before anything that speaks HTTPS.
#
# A board that has been off the network keeps the time it last had, and a
# certificate is "not yet valid" to a clock that is months behind. A 2 GB board
# came up ten months slow, with systemd-timesyncd running and never once
# answered; a restart of it was enough. Checked here, because the alternative
# is every download failing and each one saying something different.
if command -v timedatectl >/dev/null 2>&1 &&
  [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" != yes ]; then
  sudo systemctl restart systemd-timesyncd >/dev/null 2>&1 || true
  for _ in $(seq 1 12); do
    [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ] && break
    sleep 5
  done
  if [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]; then
    did "clock set from the network: $(date -u '+%Y-%m-%d %H:%M UTC')"
  else
    warn "the clock is not synchronized, and says $(date -u '+%Y-%m-%d %H:%M UTC') - if that is wrong, HTTPS will fail"
  fi
fi

if ! curl_err="$(curl -fsS --max-time 20 -o /dev/null https://github.com 2>&1)"; then
  case "$curl_err" in
    *"not yet valid"*)
      fail "HTTPS fails because the clock is wrong: it says $(date -u '+%Y-%m-%d %H:%M UTC').
        sudo systemctl restart systemd-timesyncd   then   timedatectl   until it says synchronized: yes"
      ;;
  esac
  fail "no network access - the SDK, Zephyr and PyPI all need to be reachable"
fi
skip "network reachable"

# Take the stock MCU image now, while it is certainly still there.
#
# It ships in the arduino-* debs, so a factory-fresh board has one and a board
# that has been purged or reflashed does not. 55-purge-arduino.sh also saves it,
# but that step is optional and most people never run it - so on most boards the
# only copy sits in ~/.arduino15 until the day it is wanted, which is usually
# the day after something removed it. It is 634 KB and it is not ours to redistribute,
# so a lost copy means a factory restore to get it back.
HAVE_STOCK_FW=1
backup_stock_firmware || {
  HAVE_STOCK_FW=0
  warn "no stock MCU firmware found to back up, and no earlier copy in
        ${UNOQ_BACKUP:-$HOME/uno-q-backup}"
}

# --- run the steps ---------------------------------------------------------

# run_step <label> <sudo|user> <script> [args...]
run_step() {
  local label="$1" mode="$2" script="$3"
  shift 3
  printf '\n%s########## %s ##########%s\n' "$P_BOLD" "$label" "$P_OFF"
  if [ "$mode" = sudo ]; then
    sudo -E bash "$script" "$@" || fail "$label failed - fix it and re-run bootstrap.sh"
  else
    bash "$script" "$@" || fail "$label failed - fix it and re-run bootstrap.sh"
  fi
}

run_step "10  board optimization (root)" sudo "$PROJECT/provision/10-optimize-board.sh"
run_step "15  dev tools (root)" sudo "$PROJECT/provision/15-dev-tools.sh"

run_step "20  host tools: uv, cmake, ninja, west (you)" user "$PROJECT/provision/user/20-host-tools.sh"
run_step "25  Zephyr SDK (you)" user "$PROJECT/provision/user/25-zephyr-sdk.sh"
run_step "30  Zephyr workspace, the long download (you)" user "$PROJECT/provision/user/30-zephyr-workspace.sh"
run_step "35  python venv + unoq package (you)" user "$PROJECT/provision/user/35-python-venv.sh"
run_step "40  shell env + git hook (you)" user "$PROJECT/provision/user/40-shell-env.sh"

# 45 needs the venv from 35 to verify the GPIO lines, so it runs after it.
run_step "45  MCU link GPIOs (root)" sudo "$PROJECT/provision/45-mcu-link.sh"
# Unconditional, deliberately: these are the board's only output when the
# network is down and nobody can log in, so they must not depend on an extra.
run_step "50  status LEDs (root)" sudo "$PROJECT/provision/50-status-leds.sh"

[ "$WITH_PURGE" = 1 ] &&
  run_step "55  purge Arduino packages (root)" sudo "$PROJECT/provision/55-purge-arduino.sh"
# After 10, which deletes Docker's images and needs the daemon to do it, and
# 15, which switches Docker off: both are then done with it.
[ "$WITH_SLIM" = 1 ] &&
  run_step "56  browser, desktop, Docker and GPU tools removed (root)" sudo "$PROJECT/provision/56-slim-root.sh"

# --- MCU firmware ----------------------------------------------------------

# A build or a flash that fails does not stop the run - the optional extras
# below do not depend on it, and half a board is easier to fix than none. But
# it used to end there: a line of yellow in the middle of a long log, then
# "done" and exit status 0. On the board this project is developed on that hid
# a build that had been failing for two months. So it is remembered, the
# reason is shown where it happened, and the run ends by saying so and
# exiting non-zero.
#
# WHAT IS ON THE CHIP is remembered separately, because the two failures leave
# it in different states and the closing message used to give one answer for
# both: "the microcontroller is running whatever it ran before". True of a
# build that failed - nothing was written. Not something anyone can promise of
# a flash that failed: flash-all.sh writes the bootloader and then the
# application, as two operations, and stopping in or between them can leave a
# new bootloader in front of an old application, or half of either.
FIRMWARE_PROBLEM=""
FIRMWARE_STATE=""
# /tmp unless TMPDIR says otherwise, which is what lets tests/bootstrap.bats
# run this without writing over a real run's logs.
BUILD_LOG="${TMPDIR:-/tmp}/zbuild-bootstrap.log"
FLASH_LOG="${TMPDIR:-/tmp}/zflash-bootstrap.log"

if [ "$SKIP_MCU" = 0 ]; then
  printf '\n%s########## 60  MCU firmware ##########%s\n' "$P_BOLD" "$P_OFF"
  step "build"
  if bash "$PROJECT/mcu/zbuild.sh" "$PROJECT/mcu/app" >"$BUILD_LOG" 2>&1; then
    did "firmware built (log: $BUILD_LOG)"
  else
    warn "build failed - skipping the flash. The end of $BUILD_LOG:"
    tail -n 6 "$BUILD_LOG" | sed 's/^/          /' >&2
    FIRMWARE_PROBLEM="the firmware did not build"
    FIRMWARE_STATE="Nothing was written to the microcontroller: it is running whatever it
        ran before. Fix the cause shown under 'MCU firmware' above and run
        this again."
    SKIP_MCU=1
  fi
fi

# No copy of what is on the chip, so do not write over it.
#
# This used to be a warning that the flash then walked straight past, while
# 55-purge-arduino.sh - which only deletes the file the copy is made from -
# refuses outright in the same situation. The step that overwrites the firmware
# itself was the one that did not check. A factory restore brings the stock
# image back, so nothing here was unrecoverable; it was just not what anyone
# agreed to. The firmware is still built, so the override is one command away.
if [ "$SKIP_MCU" = 0 ] && [ "$HAVE_STOCK_FW" = 0 ] && [ "${UNOQ_ALLOW_NO_STOCK_FW:-0}" != 1 ]; then
  step "flash"
  warn "NOT flashing: there is no copy of the firmware currently on the microcontroller."
  warn "  If that is fine (the board already runs this firmware, or you do not"
  warn "  want the stock image back), flash it yourself:"
  warn "    $PROJECT/mcu/flash-all.sh"
  warn "  or re-run with UNOQ_ALLOW_NO_STOCK_FW=1 in front of ./bootstrap.sh"
  SKIP_MCU=1
fi

if [ "$SKIP_MCU" = 0 ]; then
  step "flash"
  # An MCUboot build must be flashed as the full chain the first time: the
  # signed app alone lands in slot0 with no bootloader in front of it.
  # The demo is paused while the chip is written. It talks to the MCU twice a
  # second and retries when it gets no answer, and it only has so many retries
  # before systemd calls it failed (see python/unoq-cpu-bars.service): a flash
  # was measured using seven of the twelve. Stopped, it uses none. It is
  # started again below - by step 65 in the usual case, and here when this run
  # was asked to leave the demo out but an earlier one installed it.
  # "activating" as well as "active": between attempts the unit sits in
  # activating (auto-restart) for RestartSec, and a run that began in that
  # gap would have left it retrying through the whole flash.
  # The temperature logger, the build light and the Bluetooth sensor the same
  # way: they hold the same port, and have the same twelve retries.
  PAUSED=""
  for unit in unoq-cpu-bars.service unoq-temp-log.service unoq-buildlight.service \
    unoq-ble-sensor.service; do
    case "$(systemctl show "$unit" -p ActiveState --value 2>/dev/null)" in
      active | activating)
        sudo systemctl stop "$unit" && PAUSED="$PAUSED $unit"
        ;;
    esac
  done
  # flash-all.sh derives the workspace itself.
  if bash "$PROJECT/mcu/flash-all.sh" >"$FLASH_LOG" 2>&1; then
    did "MCUboot + application flashed"
  else
    warn "flash failed. The end of $FLASH_LOG:"
    tail -n 6 "$FLASH_LOG" | sed 's/^/          /' >&2
    FIRMWARE_PROBLEM="the firmware was built but could not be flashed"
    FIRMWARE_STATE="DO NOT ASSUME THE MICROCONTROLLER IS AS IT WAS. The bootloader and the
        application are written one after the other, and a flash that stops
        part-way can leave it with one and not the other, or not booting.
        $FLASH_LOG shows how far it got. Once the cause is
        fixed, write both again:
          $PROJECT/mcu/flash-all.sh"
    warn "the microcontroller may be partly written. Recover with: $PROJECT/mcu/flash-all.sh"
  fi
  for unit in $PAUSED; do
    # Started again by its own step, 65, 66, 67 or 68, when this run includes
    # it. Started here when it does not: leaving stopped a service this run
    # did not install would be a change nobody asked for. 66, 67 and 68 take
    # the port from the others, so a run with one of them leaves the others
    # stopped.
    TAKER=0
    [ "$WITH_TEMP_LOG" = 1 ] || [ "$WITH_BUILDLIGHT" = 1 ] || [ "$WITH_BLE_SENSOR" = 1 ] && TAKER=1
    case "$unit" in
      unoq-cpu-bars.service) [ "$WITH_CPU_BARS" = 1 ] || [ "$TAKER" = 1 ] && continue ;;
      *) [ "$TAKER" = 1 ] && continue ;;
    esac
    # The count of recent starts first, for the same reason step 65 clears it:
    # a unit stopped on its last permitted attempt would be refused this start.
    sudo systemctl reset-failed "$unit" 2>/dev/null || true
    sudo systemctl start "$unit" ||
      warn "could not start $unit again - check: journalctl -u ${unit%.service} -n 20"
  done
fi

# --- optional extras -------------------------------------------------------

[ "$WITH_CPU_BARS" = 1 ] &&
  run_step "65  CPU bars at boot (root)" sudo "$PROJECT/provision/65-cpu-bars.sh"
# In 65's place. It needs nothing that comes after it.
[ "$WITH_BUILDLIGHT" = 1 ] &&
  run_step "67  build light, instead of the CPU bars (root)" sudo "$PROJECT/provision/67-buildlight.sh"
[ "$WITH_BLE_SENSOR" = 1 ] &&
  run_step "68  Bluetooth sensor, instead of the CPU bars (root)" sudo "$PROJECT/provision/68-ble-sensor.sh"
# Both of the next two hand out the same image: the web server serves from it
# and the gadget exports it as the drive. Nothing used to build it here, so
# --with-learning stopped at "has no content. Build the share first" on every
# board that had not already had it built by hand - which is every fresh one,
# and it took --everything down with it. build-image.sh renders the
# documentation itself, so this is the whole of what they need. The VS Code
# installers are a separate, deliberate download: share/fetch-vscode.sh.
if [ "$WITH_LEARNING" = 1 ] || [ "$WITH_USB_GADGET" = 1 ]; then
  run_step "70  the drive image, with this documentation on it (root)" sudo "$PROJECT/share/build-image.sh"
fi
[ "$WITH_LEARNING" = 1 ] &&
  run_step "75  learning content web server (root)" sudo "$PROJECT/provision/75-learning-web.sh"
# After 75, though numbered before it: 66 checks that the web server it finds
# serves the graph, and on a board being brought up to date that is the server
# 75 has just installed, not the one from before.
[ "$WITH_TEMP_LOG" = 1 ] &&
  run_step "66  temperature log, instead of the CPU bars (root)" sudo "$PROJECT/provision/66-temp-log.sh"
# The two that are asked for by name only (see the argument parsing). Down
# here, after the firmware build and the image build, so the watchdog is never
# armed for the first time with the longest jobs of the run still ahead of it,
# and 85 edits /etc/fstab after 70 has added its line, not before.
[ "$WITH_WATCHDOG" = 1 ] &&
  run_step "80  hardware watchdog (root)" sudo "$PROJECT/provision/80-watchdog.sh"
[ "$WITH_BOOT_COUNTING" = 1 ] &&
  run_step "82  kernels boot on trial (root)" sudo "$PROJECT/provision/82-boot-counting.sh"
# After 82: with --with-recovery, kernels are counted before anything is put
# below them to fall through to.
[ "$WITH_RESCUE_ENTRY" = 1 ] &&
  run_step "84  rescue boot entry (root)" sudo "$PROJECT/provision/84-rescue-entry.sh"
[ "$WITH_ESP_LOCKDOWN" = 1 ] &&
  run_step "85  EFI partition permissions (root)" sudo "$PROJECT/provision/85-esp-permissions.sh"
[ "$WITH_ROOT_SLOTS" = 1 ] &&
  run_step "86  two roots: the planning tool, nothing on the disk (root)" sudo "$PROJECT/provision/86-root-slots.sh"
# Always, and after everything that downloads or installs: what the run
# fetched in order to build things is not needed once they are built.
run_step "90  disk space back (root)" sudo "$PROJECT/provision/90-cleanup.sh"
# Last, always: it takes the USB host port down with it.
[ "$WITH_USB_GADGET" = 1 ] &&
  run_step "95  USB gadget (root)" sudo "$PROJECT/provision/95-usb-gadget.sh"

# --- done ------------------------------------------------------------------

printf '\n%s########## done ##########%s\n' "$P_BOLD" "$P_OFF"
cat <<EOF

  source $PROJECT/env.sh          # or open a new shell
  $PROJECT/tools/check.sh         # all quality gates
  mcucon                          # watch the MCU console

  hpy -c "from unoq import MCU; print(MCU().status())"   # ask the MCU how it is

EOF
if [ "$WITH_TEMP_LOG" = 1 ]; then
  echo "  The CPU-bars demo again:  sudo systemctl disable --now unoq-temp-log && sudo bash provision/65-cpu-bars.sh"
elif [ "$WITH_BUILDLIGHT" = 1 ]; then
  echo "  Build light settings:     sudoedit /etc/unoq/buildlight.env && sudo systemctl restart unoq-buildlight"
  echo "  The CPU-bars demo again:  sudo systemctl disable --now unoq-buildlight && sudo bash provision/65-cpu-bars.sh"
elif [ "$WITH_BLE_SENSOR" = 1 ]; then
  echo "  Bluetooth sensor:         journalctl -u unoq-ble-sensor -f   (settings: /etc/unoq/ble-sensor.env)"
  echo "  The CPU-bars demo again:  sudo systemctl disable --now unoq-ble-sensor && sudo bash provision/65-cpu-bars.sh"
elif [ "$WITH_CPU_BARS" = 0 ]; then
  echo "  LED matrix demo at boot:  sudo bash provision/65-cpu-bars.sh"
fi
[ "$WITH_TEMP_LOG" = 0 ] &&
  echo "  Log the MCU's temperature: sudo bash provision/66-temp-log.sh   (instead of the demo)"
[ "$WITH_BUILDLIGHT" = 0 ] &&
  echo "  A build light for CI:     sudo bash provision/67-buildlight.sh   (instead of the demo)"
[ "$WITH_BLE_SENSOR" = 0 ] &&
  echo "  A Bluetooth sensor:       sudo bash provision/68-ble-sensor.sh   (instead of the demo; needs a BME680)"
[ "$WITH_PURGE" = 0 ] &&
  echo "  Reclaim the Arduino disk: sudo bash provision/55-purge-arduino.sh"
[ "$WITH_SLIM" = 0 ] &&
  echo "  1.6 GB of unused desktop: sudo bash provision/56-slim-root.sh"
[ "$WITH_USB_GADGET" = 0 ] &&
  echo "  IP over USB + fileshare:  sudo bash provision/95-usb-gadget.sh"
echo

# Once, after everything that was going to run has run. What is left here is
# what this invocation did not reach - typically the USB units, on a board that
# has the gadget and was not asked for it again.
warn_stale_root_units
# And what the red light, if there is one, is about.
warn_failed_units
# And whether anything running is still the version from before the run.
advise_reboot

if [ -n "$FIRMWARE_PROBLEM" ]; then
  fail "everything above is in place, but $FIRMWARE_PROBLEM.
        $FIRMWARE_STATE"
fi
