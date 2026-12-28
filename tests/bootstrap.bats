#!/usr/bin/env bats
# Copyright (c) 2026 Jim Wyatt
# SPDX-License-Identifier: MIT
#
# bootstrap.sh, and only the last thing it says.
#
# A firmware build or flash that fails does not stop the run: the rest of the
# board is still worth setting up. So the run carries on, and ends by saying
# what did not happen - and that sentence is all most people will read of a
# forty-minute log.
#
# It used to be one sentence for both failures: "the microcontroller is running
# whatever it ran before". For a build that failed, true: nothing was written.
# For a flash that failed, a guess. flash-all.sh writes the bootloader and then
# the application, in two operations, and one that stops part-way can leave a
# chip that is neither what it was nor what was meant. Being told it is
# untouched is what sends someone looking everywhere but at the chip.
#
# Every step is a fake here - `sudo` and `bash` themselves are stubs, so no
# provisioning script runs at all. What is tested is which of the two endings
# is chosen, not anything a step does.
#
# What this cannot show: what state a real interrupted flash leaves the STM32
# in. That is the reason the message no longer claims to know.

setup() {
  load helpers/stub
  stub_setup

  # Where "packages changed in this boot" is noted. Not the real /run: this
  # machine's own state must not decide what a test of the script says.
  export UNOQ_RUN_DIR="$BATS_TEST_TMPDIR/run"
  mkdir -p "$UNOQ_RUN_DIR"

  PROJECT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  # Its two logs go to TMPDIR, not over the top of a real run's in /tmp.
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"
  mkdir -p "$TMPDIR"
  UNOQ_USER="$(id -un)"
  export UNOQ_USER
  # A saved copy of the stock firmware, so the flash is not skipped for want
  # of one - that refusal is a different ending, with its own words.
  export UNOQ_BACKUP="$BATS_TEST_TMPDIR/backup"
  mkdir -p "$UNOQ_BACKUP"
  : >"$UNOQ_BACKUP/stock.hex"
  unset UNOQ_ALLOW_NO_STOCK_FW

  FLAGS="$BATS_TEST_TMPDIR/flags"
  mkdir -p "$FLAGS"
  export FLAGS

  stub sudo
  stub curl
  # A clock that is already right, unless a test says otherwise: the machine
  # running the tests must not decide what the clock check says.
  stub timedatectl 0 yes
  # Where a workspace that does not fit in home goes. Not the real /opt.
  export UNOQ_OPT_DIR="$BATS_TEST_TMPDIR/opt"
  mkdir -p "$UNOQ_OPT_DIR/zephyrproject"
  unset ZEPHYR_WORKSPACE
  # The sudo refresher sleeps a minute between refreshes, in the background,
  # for the whole run. A sleep that returned at once would make it spin; this
  # one makes its minute a twentieth of a second.
  stub_body sleep <<'SH'
[ "$1" = 60 ] && exec /bin/sleep 0.05
exit 0
SH

  # `bash <script>` is how bootstrap.sh runs every step that is not sudo's, the
  # build and the flash among them. The fake goes in a directory of its own
  # that only bootstrap.sh is given, so that nothing bats itself runs finds it.
  STEPS_BIN="$BATS_TEST_TMPDIR/steps-bin"
  mkdir -p "$STEPS_BIN"
  cat >"$STEPS_BIN/bash" <<'SH'
#!/bin/bash
printf '%s\n' "bash${*:+ $*}" >>"$STUB_LOG"
case "$1" in
  */mcu/zbuild.sh)
    printf 'zbuild BOARD=%s\n' "${BOARD-<unset>}" >>"$STUB_LOG"
    # The one step here that takes any time at all, so that the sudo refresher
    # (a "minute" of a twentieth of a second, in these tests) gets to run.
    /bin/sleep 0.25
    if [ -e "$FLAGS/build-fails" ]; then
      echo "ninja: build stopped: subcommand failed."
      exit 1
    fi
    ;;
  */mcu/flash-all.sh)
    echo "== 1/2 MCUboot -> boot_partition =="
    if [ -e "$FLAGS/flash-fails" ]; then
      echo "== 2/2 signed application -> slot0 =="
      echo "Error: ** Programming Failed **"
      exit 1
    fi
    ;;
esac
exit 0
SH
  chmod +x "$STEPS_BIN/bash"
}

bootstrap() {
  run env PATH="$STEPS_BIN:$PATH" /bin/bash "$PROJECT/bootstrap.sh" "$@" </dev/null
}

@test "with nothing failing it builds, flashes, and ends cleanly" {
  bootstrap
  [ "$status" -eq 0 ]
  ran_like "^bash $PROJECT/mcu/zbuild\.sh "
  ran "bash $PROJECT/mcu/flash-all.sh"
  [[ "$output" != *"FAILED"* ]]
}

@test "a VENTUNO Q stops at the preflight, before anything is built or flashed" {
  export UNOQ_ROOT="$BATS_TEST_TMPDIR/sysroot"
  mkdir -p "$UNOQ_ROOT/sys/firmware/devicetree/base"
  printf 'arduino,monza\0' >"$UNOQ_ROOT/sys/firmware/devicetree/base/compatible"
  bootstrap
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAILED"*"VENTUNO Q"*"UNO Q only"* ]]
  refute ran_like 'mcu/zbuild\.sh'
  refute ran_like 'mcu/flash-all\.sh'
}

@test "the build gets the BOARD env.sh exported, not the devicetree's name" {
  # Every board bootstrapped once has a login shell that sourced env.sh. The
  # preflight's board check used to assign to BOARD, which overwrote this.
  BOARD=arduino_uno_q bootstrap
  [ "$status" -eq 0 ]
  ran "zbuild BOARD=arduino_uno_q"
}

@test "a build that fails: nothing was written, and it says so" {
  : >"$FLAGS/build-fails"
  bootstrap
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAILED"*"the firmware did not build"* ]]
  [[ "$output" == *"Nothing was written to the microcontroller"* ]]
  [[ "$output" == *"ninja: build stopped"* ]]
  # And nothing was: the flash was never started.
  refute ran_like 'mcu/flash-all\.sh'
  [[ "$output" != *"DO NOT ASSUME"* ]]
}

@test "a flash that fails: it does not claim the microcontroller is as it was" {
  : >"$FLAGS/flash-fails"
  bootstrap
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAILED"*"could not be flashed"* ]]
  [[ "$output" == *"DO NOT ASSUME THE MICROCONTROLLER IS AS IT WAS"* ]]
  # The sentence that used to be printed here, for a chip that may be half written.
  [[ "$output" != *"running whatever it"* ]]
  [[ "$output" != *"Nothing was written"* ]]
  # What to do about it, and where it got to.
  [[ "$output" == *"$PROJECT/mcu/flash-all.sh"* ]]
  [[ "$output" == *"Programming Failed"* ]]
  [[ "$output" == *"$TMPDIR/zflash-bootstrap.log"* ]]
}

@test "either failure still lets the rest of the run happen first" {
  : >"$FLAGS/flash-fails"
  bootstrap --with-learning
  [ "$status" -eq 1 ]
  ran_like "^sudo -E bash $PROJECT/provision/75-learning-web\.sh\$"
  [[ "$output" == *"########## done ##########"* ]]
}

@test "--skip-mcu touches the microcontroller not at all and has nothing to report" {
  : >"$FLAGS/flash-fails"
  bootstrap --skip-mcu
  [ "$status" -eq 0 ]
  refute ran_like 'mcu/(zbuild|flash-all)\.sh'
}

@test "--help is the header and the options, and not the first lines of the script" {
  bootstrap --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--with-watchdog"* ]]
  [[ "$output" == *"--with-temp-log"* ]]
  [[ "$output" == *"--with-buildlight"* ]]
  [[ "$output" == *"--with-ble-sensor"* ]]
  [[ "$output" == *"--with-root-slots"*"It only"*"reads"* ]]
  [[ "$output" == *"--with-slim"*"slim-removed-packages.txt"* ]]
  [[ "$output" == *"TIME AND SPACE"* ]]
  [[ "$output" != *"set -uo pipefail"* ]]
  [[ "$output" != *"PROJECT="* ]]
}

# --- sudo, on a board where it wants a password and one where it does not ----
#
# Every board this was developed on had passwordless sudo. A stock one does
# not, and sudo forgets a password after fifteen minutes - less than the
# workspace download takes.

# What `sudo -n -k true` says decides only the wording.
needs_a_password() {
  stub_body sudo <<'SH'
[ "$*" = "-n -k true" ] && exit 1
[ "$*" = "-n true" ] && exit 1
exit 0
SH
}

@test "sudo is validated once and then kept alive" {
  needs_a_password
  bootstrap
  [ "$status" -eq 0 ]
  [ "$(grep -cx 'sudo -v' "$STUB_LOG")" -eq 1 ]
  ran "sudo -n -v"
  [[ "$output" == *"will prompt for your password, once"* ]]
}

@test "it is kept alive on a passwordless machine too, where that costs nothing" {
  # Deciding which kind of machine this is was got wrong twice. Nothing rests
  # on the answer now: only the line that says whether a prompt is coming.
  bootstrap
  [ "$status" -eq 0 ]
  ran "sudo -n -v"
  [[ "$output" == *"without a password"* ]]
  [[ "$output" != *"will prompt"* ]]
}

@test "an account with one rule that wants a password and one that does not is not asked" {
  # `sudo -v` insists on a password unless every rule is NOPASSWD. With no
  # terminal that is not a prompt, it is a failure - on a board where every
  # command the run needs would have gone through untouched.
  stub_body sudo <<'SH'
[ "$*" = "-v" ] && exit 1
[ "$*" = "-n -v" ] && exit 1
exit 0
SH
  bootstrap
  [ "$status" -eq 0 ]
  refute ran "sudo -v"
  [[ "$output" != *"sudo is required"* ]]
}

@test "with no way to run a command as root at all, it stops and says so" {
  stub_body sudo <<'SH'
case "$*" in "-n true" | "-n -k true" | "-v" | "-n -v") exit 1 ;; esac
exit 0
SH
  bootstrap
  [ "$status" -ne 0 ]
  [[ "$output" == *"sudo is required"* ]]
}

@test "a password still cached from a minute ago is kept alive like any other" {
  # The case the first version missed: `sudo -n true` is true on the strength
  # of the cache, the run was called passwordless, and nothing refreshed it.
  stub_body sudo <<'SH'
[ "$*" = "-n -k true" ] && exit 1
[ "$*" = "-n true" ] && exit 0
exit 0
SH
  bootstrap
  [ "$status" -eq 0 ]
  ran "sudo -n -v"
}

@test "the refresher does not outlive the run" {
  needs_a_password
  bootstrap
  [ "$status" -eq 0 ]
  before="$(grep -cx 'sudo -n -v' "$STUB_LOG")"
  /bin/sleep 0.3
  [ "$(grep -cx 'sudo -n -v' "$STUB_LOG")" -eq "$before" ]
}

@test "the refresher holds nothing open that the caller is waiting on" {
  # adb shell, and `| tee`, wait for every copy of the pipe to close. The
  # refresher's sleep outlives the script by up to a minute.
  needs_a_password
  out="$BATS_TEST_TMPDIR/piped"
  env PATH="$STEPS_BIN:$PATH" timeout 20 /bin/bash "$PROJECT/bootstrap.sh" </dev/null 2>&1 | cat >"$out"
  grep -q 'done ####' "$out"
}

@test "a refused password stops the run before anything is done" {
  stub_body sudo <<'SH'
[ "$*" = "-n -k true" ] && exit 1
[ "$*" = "-n true" ] && exit 1
[ "$*" = "-v" ] && exit 1
exit 0
SH
  bootstrap
  [ "$status" -eq 1 ]
  [[ "$output" == *"sudo is required"* ]]
  refute ran_like '^bash .*/provision/'
}

# --- free space ---------------------------------------------------------------

tight_disk() {
  stub df 0 "Filesystem 1048576-blocks Used Available Capacity Mounted on
/dev/x 8206 3910 3943 50% /home/arduino"
}

@test "a board with little room and everything still to download is warned" {
  tight_disk
  bootstrap
  [[ "$output" == *"only 3943 MB free"* ]]
}

# installed <what>... - what a finished install leaves, by the steps' own tests.
installed() {
  for what in "$@"; do
    case "$what" in
      sdk)
        mkdir -p "$HOME/zephyr-sdk-1.0.1/gnu/arm-zephyr-eabi/bin"
        : >"$HOME/zephyr-sdk-1.0.1/gnu/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc"
        chmod +x "$HOME/zephyr-sdk-1.0.1/gnu/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc"
        ;;
      old-sdk)
        mkdir -p "$HOME/zephyr-sdk-0.17.0/gnu/arm-zephyr-eabi/bin"
        : >"$HOME/zephyr-sdk-0.17.0/gnu/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc"
        chmod +x "$HOME/zephyr-sdk-0.17.0/gnu/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc"
        ;;
      workspace) mkdir -p "$HOME/zephyrproject/modules/hal/stm32" ;;
    esac
  done
}

@test "a second run is not warned about room for what is already installed" {
  # 3.9 GB free on a board that has just been set up is the workspace and the
  # SDK being there, not a shortage. It warned, on every later run.
  tight_disk
  installed sdk workspace
  bootstrap
  [[ "$output" != *"only 3943 MB free"* ]]
  [[ "$output" == *"already installed"* ]]
}

@test "a workspace with no SDK is not taken for a finished install" {
  tight_disk
  installed workspace
  bootstrap
  [[ "$output" == *"only 3943 MB free"* ]]
}

@test "an install interrupted part way is still warned" {
  # The directories exist as soon as each step starts. The compiler and the
  # modules, which are most of the download, come last.
  tight_disk
  mkdir -p "$HOME/zephyrproject/zephyr" "$HOME/zephyr-sdk-1.0.1"
  bootstrap
  [[ "$output" == *"only 3943 MB free"* ]]
}

# two_disks <home MB free> </opt MB free> - each on a partition of its own.
two_disks() {
  stub_body df <<SH
case "\$*" in
  *"$UNOQ_OPT_DIR"* | *zephyrproject/) echo "x"; echo "/dev/r 9800 5000 $2 54% /" ;;
  *) echo "x"; echo "/dev/h 3600 600 $1 17% /home/arduino" ;;
esac
SH
}

@test "a workspace that will not fit in home goes in /opt, linked from home" {
  # The 2 GB board: 2.9 GB free in a 3.6 GB home, 4.3 GB on a 9.8 GB root.
  two_disks 2910 4300
  bootstrap
  [ "$status" -eq 0 ]
  [[ "$output" == *"the Zephyr workspace goes in $UNOQ_OPT_DIR (4300 MB free)"* ]]
  ran_like "^sudo install -d -o $(id -un) -g $(id -gn) -m 0755 $UNOQ_OPT_DIR/zephyrproject\$"
  [ "$(readlink "$HOME/zephyrproject")" = "$UNOQ_OPT_DIR/zephyrproject" ]
}

@test "a ZEPHYR_WORKSPACE you set is never moved" {
  tight_disk
  ZEPHYR_WORKSPACE="$BATS_TEST_TMPDIR/mine" bootstrap
  [ ! -L "$HOME/zephyrproject" ]
  refute ran_like "^sudo install -d .*zephyrproject"
  [[ "$output" == *"only 3943 MB free"* ]]
}

@test "the workspace is not moved where that would not help" {
  # One filesystem for both; too little room in /opt; less room than home has.
  tight_disk
  bootstrap
  [ ! -L "$HOME/zephyrproject" ]
  for free in "2400 2400" "5900 3600"; do
    # shellcheck disable=SC2086 # two numbers, two arguments
    two_disks $free
    bootstrap
    [ ! -L "$HOME/zephyrproject" ]
    [[ "$output" == *"only ${free% *} MB free"*"need ~3 GB"* ]]
  done
}

@test "a workspace already in /opt is linked again, not downloaded twice" {
  mkdir -p "$UNOQ_OPT_DIR/zephyrproject/.west"
  two_disks 2100 1900
  bootstrap
  [ "$(readlink "$HOME/zephyrproject")" = "$UNOQ_OPT_DIR/zephyrproject" ]
}

@test "a run picked up after the link was made is not warned about home" {
  two_disks 2910 4300
  bootstrap
  bootstrap
  [ "$status" -eq 0 ]
  [[ "$output" == *"the workspace is on another partition"* ]]
  [[ "$output" != *"need ~3 GB"* ]]
}

# --- the shell it was started from ------------------------------------------

@test "a TMPDIR that does not exist, and a umask of 0000, are put right and said" {
  # adb shell '<command>' is not a login shell: Android's TMPDIR and umask
  # reach the run. Found on a 2 GB board, where uv's installer died in mktemp.
  # --skip-mcu: with TMPDIR back at /tmp, the build and flash logs would land
  # over a real run's.
  run env PATH="$STEPS_BIN:$PATH" TMPDIR=/data/local/tmp \
    /bin/bash -c 'umask 0000; exec /bin/bash "$0" --skip-mcu' "$PROJECT/bootstrap.sh" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"not a login shell"*"TMPDIR=/data/local/tmp"*"is now /tmp"* ]]
  [[ "$output" == *"umask 0000"*"is now 0002"* ]]
}

@test "a login shell's TMPDIR and umask are left as they are" {
  bootstrap --skip-mcu
  [[ "$output" != *"not a login shell"* ]]
}

@test "a home with no ~/.cache gets one, owned by you, before any step runs" {
  # A root step (sudo -E keeps HOME) made it root's on a board that had none.
  [ ! -e "$HOME/.cache" ]
  bootstrap --skip-mcu
  [ -d "$HOME/.cache" ]
  [ "$(stat -c %U "$HOME/.cache")" = "$(id -un)" ]
}

@test "a uv cache that is root's stops the run, and says how to take it back" {
  [ "$(id -u)" -ne 0 ] || skip "root can write anywhere"
  mkdir -p "$HOME/.cache/uv"
  chmod 555 "$HOME/.cache/uv"
  bootstrap --skip-mcu
  chmod 755 "$HOME/.cache/uv"
  [ "$status" -ne 0 ]
  [[ "$output" == *"sudo chown -R $(id -un): $HOME/.cache"* ]]
}

# --- the clock --------------------------------------------------------------

@test "a clock that is not synchronized gets timesyncd restarted, and says when it is" {
  stub_body timedatectl <<'SH'
[ -e "$FLAGS/synced" ] && { echo yes; exit 0; }
echo no
SH
  stub_body sudo <<'SH'
printf '%s\n' "sudo${*:+ $*}" >>"$STUB_LOG"
[ "$*" = "systemctl restart systemd-timesyncd" ] && : >"$FLAGS/synced"
exit 0
SH
  bootstrap --skip-mcu
  ran "sudo systemctl restart systemd-timesyncd"
  [[ "$output" == *"clock set from the network"* ]]
}

@test "a clock that stays wrong is a warning, not a stop" {
  # NTP can be blocked on a network whose HTTPS works, with a clock set by hand.
  stub timedatectl 0 no
  bootstrap --skip-mcu
  [ "$status" -eq 0 ]
  [[ "$output" == *"the clock is not synchronized"* ]]
}

@test "HTTPS refused for a certificate's dates is blamed on the clock, not the network" {
  stub_body curl <<'SH'
echo "curl: (60) SSL certificate problem: certificate is not yet valid" >&2
exit 60
SH
  bootstrap --skip-mcu
  [ "$status" -ne 0 ]
  [[ "$output" == *"HTTPS fails because the clock is wrong"* ]]
  [[ "$output" != *"no network access"* ]]
}

@test "an older SDK lying about does not count as the one that will be downloaded" {
  tight_disk
  installed old-sdk workspace
  bootstrap
  [[ "$output" == *"only 3943 MB free"* ]]
}

# --- a reboot, after packages change ---------------------------------------------

@test "a run that installed packages ends by saying a reboot finishes the job" {
  # needrestart is suspended while these steps run, so nothing restarts the
  # services that were running on libraries apt has just replaced.
  : >"$UNOQ_RUN_DIR/unoq-packages-changed"
  bootstrap
  [[ "$output" == *"sudo reboot"* ]]
}

@test "a run that changed no packages says nothing about rebooting" {
  bootstrap
  [[ "$output" != *"sudo reboot"* ]]
}

# --- what a run with no options sets up ------------------------------------------
#
# The demo, the web server and the USB link were options. They are what the
# course and the setup page assume, so a plain run now includes them, and
# leaving one out is what takes a flag.

ran_step() { ran_like "^sudo -E bash $PROJECT/$1\$"; }
line_of() { grep -nE "$1" "$STUB_LOG" | head -1 | cut -d: -f1; }

@test "with no options, the demo, the drive, the web server and the USB link are all set up" {
  bootstrap
  [ "$status" -eq 0 ]
  ran_step provision/65-cpu-bars.sh
  ran_step share/build-image.sh
  ran_step provision/75-learning-web.sh
  ran_step provision/95-usb-gadget.sh
}

@test "with no options, nothing that has to be asked for by name is run" {
  bootstrap
  [ "$status" -eq 0 ]
  refute ran_step provision/55-purge-arduino.sh
  refute ran_step provision/56-slim-root.sh
  refute ran_step provision/80-watchdog.sh
  refute ran_step provision/85-esp-permissions.sh
  refute ran_step provision/82-boot-counting.sh
  refute ran_step provision/84-rescue-entry.sh
  refute ran_step provision/86-root-slots.sh
  refute ran_step provision/66-temp-log.sh
  refute ran_step provision/67-buildlight.sh
  refute ran_step provision/68-ble-sensor.sh
}

@test "boot counting runs with --everything or by name, and not by default" {
  bootstrap --everything
  [ "$status" -eq 0 ]
  ran_step provision/82-boot-counting.sh
  refute ran_step provision/80-watchdog.sh
  refute ran_step provision/85-esp-permissions.sh
  : >"$STUB_LOG"
  bootstrap --with-boot-counting
  [ "$status" -eq 0 ]
  ran_step provision/82-boot-counting.sh
}

@test "the rescue entry runs by name, after boot counting, and is not in --everything" {
  # Never booted on a board yet: asked for by name only.
  mkdir -p "$HOME/.ssh"
  echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample someone@laptop" >"$HOME/.ssh/authorized_keys"
  bootstrap --everything
  [ "$status" -eq 0 ]
  refute ran_step provision/84-rescue-entry.sh
  : >"$STUB_LOG"
  bootstrap --with-rescue-entry
  [ "$status" -eq 0 ]
  ran_step provision/84-rescue-entry.sh
  refute ran_step provision/82-boot-counting.sh
  [[ "$output" == *"--with-rescue-entry"* ]]
}

@test "the root-slots tool runs by name only, before the clean-up, and is not in --everything or --with-recovery" {
  # It leads to a step that rewrites the partition table (#169): asked for by
  # name or not at all.
  mkdir -p "$HOME/.ssh"
  echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample someone@laptop" >"$HOME/.ssh/authorized_keys"
  bootstrap --everything
  [ "$status" -eq 0 ]
  refute ran_step provision/86-root-slots.sh
  : >"$STUB_LOG"
  bootstrap --with-recovery
  [ "$status" -eq 0 ]
  refute ran_step provision/86-root-slots.sh
  : >"$STUB_LOG"
  bootstrap --with-root-slots
  [ "$status" -eq 0 ]
  ran_step provision/86-root-slots.sh
  refute ran_step provision/84-rescue-entry.sh
  slots="$(line_of "^sudo -E bash $PROJECT/provision/86-root-slots\.sh\$")"
  clean="$(line_of "^sudo -E bash $PROJECT/provision/90-cleanup\.sh\$")"
  [ "$slots" -lt "$clean" ]
  [[ "$output" == *"--with-root-slots"* ]]
  [[ "$output" == *"nothing on the disk is changed"* ]]
}

@test "the slimming step runs by name only, after 15 and 55 and before the firmware, and is not in --everything" {
  # It takes away a desktop someone with a monitor may be using.
  bootstrap --everything
  [ "$status" -eq 0 ]
  refute ran_step provision/56-slim-root.sh
  : >"$STUB_LOG"
  bootstrap --with-slim --with-purge
  [ "$status" -eq 0 ]
  ran_step provision/56-slim-root.sh
  slim="$(line_of "^sudo -E bash $PROJECT/provision/56-slim-root\.sh\$")"
  dev="$(line_of "^sudo -E bash $PROJECT/provision/15-dev-tools\.sh\$")"
  purge="$(line_of "^sudo -E bash $PROJECT/provision/55-purge-arduino\.sh\$")"
  [ "$dev" -lt "$slim" ]
  [ "$purge" -lt "$slim" ]
  [ "$slim" -lt "$(line_of "^bash $PROJECT/mcu/zbuild\.sh ")" ]
  [[ "$output" == *"REMOVE THE BROWSER, THE DESKTOP, DOCKER"*"--with-slim"* ]]
}

@test "--with-recovery is boot counting and then the rescue entry, both before the clean-up and the USB link" {
  mkdir -p "$HOME/.ssh"
  echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample someone@laptop" >"$HOME/.ssh/authorized_keys"
  bootstrap --with-recovery
  [ "$status" -eq 0 ]
  counting="$(line_of "^sudo -E bash $PROJECT/provision/82-boot-counting\.sh\$")"
  rescue="$(line_of "^sudo -E bash $PROJECT/provision/84-rescue-entry\.sh\$")"
  clean="$(line_of "^sudo -E bash $PROJECT/provision/90-cleanup\.sh\$")"
  usb="$(line_of "^sudo -E bash $PROJECT/provision/95-usb-gadget\.sh\$")"
  [ -n "$counting" ] && [ -n "$rescue" ]
  [ "$counting" -lt "$rescue" ]
  [ "$rescue" -lt "$clean" ]
  [ "$clean" -lt "$usb" ]
  refute ran_step provision/80-watchdog.sh
  refute ran_step provision/85-esp-permissions.sh
}

@test "the rescue entry without an SSH key stops in the preflight, before anything runs" {
  # The rescue system takes no passwords; 84 would refuse near the end of the
  # run, ahead of the USB link.
  bootstrap --with-recovery
  [ "$status" -ne 0 ]
  [[ "$output" == *"authorized_keys"* ]]
  [[ "$output" == *"ssh-copy-id"* ]]
  refute ran_like "provision/10-optimize-board\.sh"
  refute ran_step provision/84-rescue-entry.sh
}

@test "--minimal leaves out all three, and the drive image with them" {
  bootstrap --minimal
  [ "$status" -eq 0 ]
  refute ran_step provision/65-cpu-bars.sh
  refute ran_step provision/75-learning-web.sh
  refute ran_step provision/95-usb-gadget.sh
  refute ran_step share/build-image.sh
  # and is still a whole board: firmware built, space given back
  ran_like 'mcu/zbuild\.sh'
  ran_step provision/90-cleanup.sh
}

@test "each --no- leaves out its own and only its own" {
  bootstrap --no-usb-gadget
  refute ran_step provision/95-usb-gadget.sh
  ran_step provision/65-cpu-bars.sh
  ran_step provision/75-learning-web.sh
  : >"$STUB_LOG"
  bootstrap --no-learning
  refute ran_step provision/75-learning-web.sh
  ran_step provision/95-usb-gadget.sh
  ran_step share/build-image.sh
  : >"$STUB_LOG"
  bootstrap --no-cpu-bars
  refute ran_step provision/65-cpu-bars.sh
  ran_step provision/95-usb-gadget.sh
}

@test "the old --with- options are still accepted, and mean what they meant" {
  bootstrap --with-cpu-bars --with-usb-gadget --with-learning
  [ "$status" -eq 0 ]
  ran_step provision/95-usb-gadget.sh
  bootstrap --everything
  [ "$status" -eq 0 ]
  ran_step provision/55-purge-arduino.sh
}

@test "an option given after --minimal puts that one thing back" {
  bootstrap --minimal --with-learning
  ran_step provision/75-learning-web.sh
  refute ran_step provision/95-usb-gadget.sh
}

@test "the notice names each default with the option that leaves it out" {
  bootstrap
  [[ "$output" == *"--no-cpu-bars"* ]]
  [[ "$output" == *"--no-learning"* ]]
  [[ "$output" == *"--no-usb-gadget"* ]]
  [[ "$output" == *"no password"* ]]
  [[ "$output" == *"adb stops working"* ]]
}

@test "the notice does not mention what a --minimal run will not do" {
  bootstrap --minimal
  [[ "$output" != *"port 8080"* ]]
  [[ "$output" != *"adb stops working"* ]]
}

@test "the USB link is still the last step, after the clean-up" {
  bootstrap
  usb="$(line_of "^sudo -E bash $PROJECT/provision/95-usb-gadget\.sh\$")"
  clean="$(line_of "^sudo -E bash $PROJECT/provision/90-cleanup\.sh\$")"
  web="$(line_of "^sudo -E bash $PROJECT/provision/75-learning-web\.sh\$")"
  [ "$web" -lt "$clean" ]
  [ "$clean" -lt "$usb" ]
}

# --- the demo, while the chip is written --------------------------------------------

# demo_in <state> - what systemd says the demo's ActiveState is.
demo_in() {
  echo "$1" >"$BATS_TEST_TMPDIR/demo-state"
  stub_body systemctl <<SH
[ "\$1" = show ] && { cat "$BATS_TEST_TMPDIR/demo-state"; exit 0; }
exit 0
SH
}
demo_running() { demo_in active; }

@test "a running demo is stopped before the flash, so it spends none of its retries on it" {
  demo_running
  bootstrap
  [ "$status" -eq 0 ]
  stop="$(line_of '^sudo systemctl stop unoq-cpu-bars.service$')"
  flash="$(line_of 'mcu/flash-all\.sh')"
  [ -n "$stop" ] && [ -n "$flash" ]
  [ "$stop" -lt "$flash" ]
}

@test "a demo caught between two retries is stopped as well" {
  # activating (auto-restart): where the unit sits for RestartSec between
  # attempts. Not "active", and still about to try again, all through the flash.
  demo_in activating
  bootstrap
  ran "sudo systemctl stop unoq-cpu-bars.service"
}

@test "a demo that was not running is not stopped" {
  demo_in inactive
  bootstrap
  refute ran_like '^sudo systemctl stop unoq-cpu-bars'
}

@test "left out of this run but installed by an earlier one, the demo is started again" {
  # --no-cpu-bars skips the step that would have started it. Leaving a
  # service this run did not install stopped would be a change nobody asked for.
  demo_running
  bootstrap --no-cpu-bars
  [ "$status" -eq 0 ]
  ran "sudo systemctl start unoq-cpu-bars.service"
  # ...with its count of recent starts cleared first. Stopped on its last
  # permitted attempt, it would otherwise be refused the start.
  reset="$(line_of '^sudo systemctl reset-failed unoq-cpu-bars.service$')"
  start="$(line_of '^sudo systemctl start unoq-cpu-bars.service$')"
  [ -n "$reset" ] && [ "$reset" -lt "$start" ]
}

@test "in the usual run it is not started twice: the demo step does that" {
  demo_running
  bootstrap
  refute ran "sudo systemctl start unoq-cpu-bars.service"
  ran_step provision/65-cpu-bars.sh
}

@test "a demo that has already given up is not 'stopped': it is failed, and stays for step 65" {
  demo_in failed
  bootstrap
  refute ran_like '^sudo systemctl stop unoq-cpu-bars'
}

@test "with --skip-mcu nothing is flashed and the demo is left alone" {
  demo_running
  bootstrap --skip-mcu
  refute ran_like '^sudo systemctl stop unoq-cpu-bars'
}

# --- the temperature logger ---------------------------------------------------

# The logger and the demo both hold /dev/ttyHS1, so a run sets up one of them.

# units_are <cpu-bars ActiveState> <temp-log ActiveState> <temp-log UnitFileState>
units_are() {
  stub_body systemctl <<SH
[ "\$1" = show ] || exit 0
case "\$2:\$4" in
  unoq-cpu-bars.service:ActiveState) echo $1 ;;
  unoq-temp-log.service:ActiveState) echo $2 ;;
  unoq-temp-log.service:UnitFileState) echo $3 ;;
esac
exit 0
SH
}

@test "--with-temp-log sets up the logger instead of the demo, and says so first" {
  bootstrap --with-temp-log
  [ "$status" -eq 0 ]
  ran_step provision/66-temp-log.sh
  refute ran_step provision/65-cpu-bars.sh
  [[ "$output" == *"INSTEAD OF the CPU-bars demo"* ]]
  [[ "$output" != *"run the CPU-bars demo from boot"* ]]
  # ...and ends by saying how to go back.
  [[ "$output" == *"sudo systemctl disable --now unoq-temp-log && sudo bash provision/65-cpu-bars.sh"* ]]
}

@test "--with-temp-log wins over --with-cpu-bars, in either order" {
  bootstrap --with-temp-log --with-cpu-bars
  refute ran_step provision/65-cpu-bars.sh
  ran_step provision/66-temp-log.sh
}

@test "the logger is set up after the web server, whose page it checks for" {
  bootstrap --with-temp-log
  web="$(line_of "^sudo -E bash $PROJECT/provision/75-learning-web\.sh\$")"
  log="$(line_of "^sudo -E bash $PROJECT/provision/66-temp-log\.sh\$")"
  [ -n "$web" ] && [ -n "$log" ]
  [ "$web" -lt "$log" ]
}

@test "without it, the end of the run says how to get the logger" {
  bootstrap
  [[ "$output" == *"sudo bash provision/66-temp-log.sh"* ]]
}

@test "a board that already logs keeps logging on a plain re-run" {
  # Re-running is the recovery path. Handing the port back to the demo is a
  # choice, and 66 says how to make it.
  units_are inactive active enabled
  bootstrap
  [ "$status" -eq 0 ]
  ran_step provision/66-temp-log.sh
  refute ran_step provision/65-cpu-bars.sh
  [[ "$output" == *"keep the temperature logger this board already runs"* ]]
}

@test "a logger that is running is stopped before the flash, and left for step 66" {
  units_are inactive active enabled
  bootstrap
  stop="$(line_of '^sudo systemctl stop unoq-temp-log.service$')"
  flash="$(line_of 'mcu/flash-all\.sh')"
  [ -n "$stop" ] && [ "$stop" -lt "$flash" ]
  refute ran "sudo systemctl start unoq-temp-log.service"
}

@test "the demo stopped for the flash is not started again on a run that installs the logger" {
  units_are active inactive disabled
  bootstrap --with-temp-log
  ran "sudo systemctl stop unoq-cpu-bars.service"
  refute ran "sudo systemctl start unoq-cpu-bars.service"
  ran_step provision/66-temp-log.sh
}

@test "a logger started by hand, on a run without it, is started again after the flash" {
  units_are inactive active disabled
  bootstrap --no-cpu-bars
  ran "sudo systemctl stop unoq-temp-log.service"
  reset="$(line_of '^sudo systemctl reset-failed unoq-temp-log.service$')"
  start="$(line_of '^sudo systemctl start unoq-temp-log.service$')"
  [ -n "$reset" ] && [ -n "$start" ] && [ "$reset" -lt "$start" ]
  refute ran_step provision/66-temp-log.sh
}

# --- the build light ----------------------------------------------------------

# The third program that holds /dev/ttyHS1, so a run sets up one of the three.

# port_units <unit>=<ActiveState>/<UnitFileState> ... - what systemctl shows.
# A unit not named is inactive and not installed.
port_units() {
  local body="" pair unit states
  for pair in "$@"; do
    unit="${pair%%=*}"
    states="${pair#*=}"
    body="$body  $unit:ActiveState) echo ${states%/*} ;;
  $unit:UnitFileState) echo ${states#*/} ;;
"
  done
  stub_body systemctl <<SH
[ "\$1" = show ] || exit 0
case "\$2:\$4" in
$body
esac
exit 0
SH
}

@test "--with-buildlight sets up the light instead of the demo, and says so first" {
  bootstrap --with-buildlight
  [ "$status" -eq 0 ]
  ran_step provision/67-buildlight.sh
  refute ran_step provision/65-cpu-bars.sh
  refute ran_step provision/66-temp-log.sh
  [[ "$output" == *"show a GitHub Actions workflow on the LED matrix INSTEAD OF the CPU-bars demo"* ]]
  [[ "$output" != *"run the CPU-bars demo from boot"* ]]
  # ...and ends by saying where the settings are, and how to go back.
  [[ "$output" == *"sudoedit /etc/unoq/buildlight.env"* ]]
  [[ "$output" == *"sudo systemctl disable --now unoq-buildlight && sudo bash provision/65-cpu-bars.sh"* ]]
  [[ "$output" != *"A build light for CI:"* ]]
}

@test "the light is set up where the demo would have been" {
  bootstrap --with-buildlight
  light="$(line_of "^sudo -E bash $PROJECT/provision/67-buildlight\.sh\$")"
  image="$(line_of "^sudo -E bash $PROJECT/share/build-image\.sh\$")"
  [ -n "$light" ] && [ -n "$image" ]
  [ "$light" -lt "$image" ]
}

@test "--with-buildlight and --with-temp-log together are refused before anything runs" {
  bootstrap --with-buildlight --with-temp-log
  [ "$status" -eq 2 ]
  [[ "$output" == *"both want the serial port"* ]]
  refute ran_like '^sudo'
  refute ran_like 'zbuild'
}

@test "without it, the end of the run says how to get the light" {
  bootstrap
  [[ "$output" == *"sudo bash provision/67-buildlight.sh"* ]]
}

@test "a board with the light keeps it on a plain re-run" {
  port_units unoq-buildlight.service=active/enabled
  bootstrap
  [ "$status" -eq 0 ]
  ran_step provision/67-buildlight.sh
  refute ran_step provision/65-cpu-bars.sh
  refute ran_step provision/66-temp-log.sh
  [[ "$output" == *"keep the build light this board already runs"* ]]
}

@test "asked for by name, the logger replaces a light the board runs" {
  port_units unoq-buildlight.service=active/enabled
  bootstrap --with-temp-log
  [ "$status" -eq 0 ]
  ran_step provision/66-temp-log.sh
  refute ran_step provision/67-buildlight.sh
  # Stopped for the flash and left stopped: 66 disables it.
  ran "sudo systemctl stop unoq-buildlight.service"
  refute ran "sudo systemctl start unoq-buildlight.service"
}

@test "asked for by name, the light replaces a logger the board runs" {
  port_units unoq-temp-log.service=active/enabled
  bootstrap --with-buildlight
  [ "$status" -eq 0 ]
  ran_step provision/67-buildlight.sh
  refute ran_step provision/66-temp-log.sh
  [[ "$output" != *"keep the temperature logger"* ]]
  ran "sudo systemctl stop unoq-temp-log.service"
  refute ran "sudo systemctl start unoq-temp-log.service"
}

@test "a light that is running is stopped before the flash, and left for step 67" {
  port_units unoq-buildlight.service=active/enabled
  bootstrap
  stop="$(line_of '^sudo systemctl stop unoq-buildlight.service$')"
  flash="$(line_of 'mcu/flash-all\.sh')"
  [ -n "$stop" ] && [ "$stop" -lt "$flash" ]
  refute ran "sudo systemctl start unoq-buildlight.service"
}

@test "the demo stopped for the flash is not started again on a run that installs the light" {
  port_units unoq-cpu-bars.service=active/enabled
  bootstrap --with-buildlight
  ran "sudo systemctl stop unoq-cpu-bars.service"
  refute ran "sudo systemctl start unoq-cpu-bars.service"
  ran_step provision/67-buildlight.sh
}

@test "a light started by hand, on a run without it, is started again after the flash" {
  port_units unoq-buildlight.service=active/disabled
  bootstrap --no-cpu-bars
  ran "sudo systemctl stop unoq-buildlight.service"
  reset="$(line_of '^sudo systemctl reset-failed unoq-buildlight.service$')"
  start="$(line_of '^sudo systemctl start unoq-buildlight.service$')"
  [ -n "$reset" ] && [ -n "$start" ] && [ "$reset" -lt "$start" ]
  refute ran_step provision/67-buildlight.sh
}

# --- the Bluetooth sensor -------------------------------------------------------

# The fourth program that holds /dev/ttyHS1, under the same rules as the other
# two that replace the demo.

@test "--with-ble-sensor sets up the sensor instead of the demo, and says so first" {
  bootstrap --with-ble-sensor
  [ "$status" -eq 0 ]
  ran_step provision/68-ble-sensor.sh
  refute ran_step provision/65-cpu-bars.sh
  refute ran_step provision/66-temp-log.sh
  refute ran_step provision/67-buildlight.sh
  [[ "$output" == *"switch Bluetooth back on and serve the BME680's readings over it, to anything in range, INSTEAD OF the CPU-bars demo"* ]]
  [[ "$output" != *"run the CPU-bars demo from boot"* ]]
  # ...and ends by saying where to watch it, and how to go back.
  [[ "$output" == *"journalctl -u unoq-ble-sensor -f"* ]]
  [[ "$output" == *"sudo systemctl disable --now unoq-ble-sensor && sudo bash provision/65-cpu-bars.sh"* ]]
  [[ "$output" != *"A Bluetooth sensor:"* ]]
}

@test "the sensor is set up where the demo would have been" {
  bootstrap --with-ble-sensor
  sensor="$(line_of "^sudo -E bash $PROJECT/provision/68-ble-sensor\.sh\$")"
  image="$(line_of "^sudo -E bash $PROJECT/share/build-image\.sh\$")"
  [ -n "$sensor" ] && [ -n "$image" ]
  [ "$sensor" -lt "$image" ]
}

@test "--with-ble-sensor with either other port owner is refused before anything runs" {
  local other
  for other in --with-temp-log --with-buildlight; do
    : >"$STUB_LOG"
    bootstrap --with-ble-sensor "$other"
    [ "$status" -eq 2 ]
    [[ "$output" == *"--with-ble-sensor and $other both want the serial port"* ]]
    refute ran_like '^sudo'
    refute ran_like 'zbuild'
  done
}

@test "without it, the end of the run says how to get the sensor" {
  bootstrap
  [[ "$output" == *"sudo bash provision/68-ble-sensor.sh"* ]]
}

@test "a board with the sensor keeps it on a plain re-run" {
  port_units unoq-ble-sensor.service=active/enabled
  bootstrap
  [ "$status" -eq 0 ]
  ran_step provision/68-ble-sensor.sh
  refute ran_step provision/65-cpu-bars.sh
  refute ran_step provision/66-temp-log.sh
  refute ran_step provision/67-buildlight.sh
  [[ "$output" == *"keep the Bluetooth sensor this board already runs"* ]]
}

@test "asked for by name, the logger replaces a sensor the board runs" {
  port_units unoq-ble-sensor.service=active/enabled
  bootstrap --with-temp-log
  [ "$status" -eq 0 ]
  ran_step provision/66-temp-log.sh
  refute ran_step provision/68-ble-sensor.sh
  # Stopped for the flash and left stopped: 66 disables it.
  ran "sudo systemctl stop unoq-ble-sensor.service"
  refute ran "sudo systemctl start unoq-ble-sensor.service"
}

@test "asked for by name, the sensor replaces a light the board runs" {
  port_units unoq-buildlight.service=active/enabled
  bootstrap --with-ble-sensor
  [ "$status" -eq 0 ]
  ran_step provision/68-ble-sensor.sh
  refute ran_step provision/67-buildlight.sh
  [[ "$output" != *"keep the build light"* ]]
  ran "sudo systemctl stop unoq-buildlight.service"
  refute ran "sudo systemctl start unoq-buildlight.service"
}

@test "a sensor that is running is stopped before the flash, and left for step 68" {
  port_units unoq-ble-sensor.service=active/enabled
  bootstrap
  stop="$(line_of '^sudo systemctl stop unoq-ble-sensor.service$')"
  flash="$(line_of 'mcu/flash-all\.sh')"
  [ -n "$stop" ] && [ "$stop" -lt "$flash" ]
  refute ran "sudo systemctl start unoq-ble-sensor.service"
}

@test "the demo stopped for the flash is not started again on a run that installs the sensor" {
  port_units unoq-cpu-bars.service=active/enabled
  bootstrap --with-ble-sensor
  ran "sudo systemctl stop unoq-cpu-bars.service"
  refute ran "sudo systemctl start unoq-cpu-bars.service"
  ran_step provision/68-ble-sensor.sh
}

@test "a sensor started by hand, on a run without it, is started again after the flash" {
  port_units unoq-ble-sensor.service=active/disabled
  bootstrap --no-cpu-bars
  ran "sudo systemctl stop unoq-ble-sensor.service"
  reset="$(line_of '^sudo systemctl reset-failed unoq-ble-sensor.service$')"
  start="$(line_of '^sudo systemctl start unoq-ble-sensor.service$')"
  [ -n "$reset" ] && [ -n "$start" ] && [ "$reset" -lt "$start" ]
  refute ran_step provision/68-ble-sensor.sh
}
