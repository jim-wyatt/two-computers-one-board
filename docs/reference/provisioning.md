<!--
Copyright (c) 2026 Jim Wyatt
SPDX-License-Identifier: MIT
-->
# Provisioning

What `bootstrap.sh` runs, step by step. You rarely need to run these by hand;
they are separate, numbered and individually runnable so you can see exactly
what changes, and so a single step can be repeated.

If you just want a working board, [Set up a board](../setup.md) is the page.
The reasoning behind the design is in
[From factory to this](../learn/from-factory-to-this.md).

## The rules every step follows

- **Idempotent.** That is a stronger claim than "safe to re-run": a second run
  touches nothing. It does not reinstall, does not rewrite a file whose content
  already matches, and does not restart a service that is already correct.
- **Four words of output.** `changed`, `ok`, `warn`, `FAILED`. A second run of a
  healthy board is a wall of `ok`, and that is the signal.
- **Every change says how to undo it.** Each one has a `REVERT:` line in the
  comment above it. Read the script before you run it; that is what they are
  written for.
- **The account and the path are worked out, not assumed.** The owning user,
  their home directory and the checkout location are found when a step runs and
  written into the units it installs. Everything has only ever been *run* as
  `arduino` from `~/two-computers-one-board`, so treat anything else as
  untested.
- **Root runs its own copies, not the checkout.** A step that installs a
  service that runs as root first copies the scripts root runs into
  `/usr/local/lib/unoq/`, and points the unit there. See
  [What root runs](#what-root-runs).

## The steps, in the order bootstrap runs them

The number at the front of each file is its place in the run: `bootstrap.sh`
runs them in number order, and prints the number in the banner above each
one's output. One sequence covers both directories.

Steps under `provision/user/` run as you and must **not** be run with `sudo`:
they install into your home directory. The others need root.

| Step | Run as | Does |
|---|---|---|
| `10-optimize-board.sh` | root | Switches off the X11 desktop (~218 MB of memory; nothing is uninstalled) and deletes the ~2 GB of Arduino container images. Disables ModemManager, fwupd and unattended apt; if a daily apt run is already under way, stops it while it only downloads and waits for it, up to 15 minutes, if it is installing. Pins Arduino's `alsa-ucm-conf` above Debian backports, whose build breaks the board's audio, then runs the one `apt-get upgrade` a restored board needs. Adds the `i2c`, `spi` and `gpiod` group memberships and a spidev udev rule. Sets the CPU governor to `ondemand` (`UNOQ_CPU_GOVERNOR`), now and at every boot, through a tmpfiles.d rule. Disables Bluetooth and udisks2. |
| `15-dev-tools.sh` | root | Installs a host C compiler, `wget` and `clangd`. Disables the Arduino services and Docker (~210 MB), and checks `/dev/ttyHS1` has been released. |
| `user/20-host-tools.sh` | you | `uv`, then `cmake`, `ninja` and `west` as uv tools, in `~/.local/bin`. |
| `user/25-zephyr-sdk.sh` | you | The Zephyr SDK, `arm-zephyr-eabi` toolchain only. ~0.8 GB. |
| `user/30-zephyr-workspace.sh` | you | `west init` and `west update`, with a module filter, without git history, and with only the Python packages the build and tests import. ~2 GB. The long download. The workspace is `~/zephyrproject`, which `bootstrap.sh` makes a link to `/opt/zephyrproject` when home has less than 6 GB free, `/opt` is on another partition with more (3.5 GB at least), and neither a workspace nor `ZEPHYR_WORKSPACE` says otherwise. |
| `user/35-python-venv.sh` | you | The project's `.venv`: the hardware libraries, the `unoq` package installed editable, and the development tools. |
| `user/40-shell-env.sh` | you | Adds `env.sh` to `~/.bashrc`, and installs the git pre-commit hook. |
| `45-mcu-link.sh` | root | Installs `tio`, refreshes [root's copies of the scripts](#what-root-runs), and installs `unoq-link.service`, which sets BOOT0 and the serial-link enable at every boot. **Without this the board looks dead after a reboot.** Runs after the venv exists, because it uses it to verify the lines. |
| `50-status-leds.sh` | root | Refreshes [root's copies of the scripts](#what-root-runs) and installs `unoq-leds.service`, restarting it if the unit or a script changed. Not optional: the LEDs are the board's only output when the network is down. On a kernel older than 7.0, which names them differently, it installs the service all the same and says [which kernel to install](../setup.md#a-board-with-an-older-image). |

Then, as stage `60`, the firmware is built with `mcu/zbuild.sh` and written
with `mcu/flash-all.sh`: bootloader and application together, because a signed
application flashed by itself has no bootloader in front of it.
`--skip-mcu` leaves both out.

### The rest of the run: what is on by default, and what is asked for

| Step | Runs | Does |
|---|---|---|
| `55-purge-arduino.sh` | `--with-purge` | Removes the remaining Arduino packages. Backs up the stock MCU firmware first, and checks `/opt/openocd` survives before and after. |
| `56-slim-root.sh` | `--with-slim` | Removes the browser, the desktop, Docker and the GPU compute tools with `apt-get purge --autoremove`: 346 packages and about 1.6 GB of the root on the board it was measured on (issue #219). Only packages that are installed are asked for, so a re-run finds nothing to do. `apt-get -s` is asked first what would go, autoremoved dependencies included; if that includes anything on the step's `PROTECTED` list (BlueZ, NetworkManager, `wpasupplicant`, PipeWire, WirePlumber, SSH, `dropbear-bin`, git, systemd, udev, `firmware-*`, `clangd-*`, Python, `alsa-ucm-conf`, and what this project's steps install), or would install anything, it refuses and nothing is removed. Otherwise the list is written to `~/uno-q-backup/slim-removed-packages.txt` (`UNOQ_BACKUP`) first, and added to rather than replaced on a later run. Costs: no graphical session with a monitor, App Lab would need Docker back, and the diagram check needs `chromium` installed again. Not part of `--everything`. Undo: `xargs sudo apt-get install -y < ~/uno-q-backup/slim-removed-packages.txt`, then `10-optimize-board.sh` again to switch the desktop and Docker off as before. |
| `65-cpu-bars.sh` | on; `--no-cpu-bars` | Installs `unoq-cpu-bars.service`. Optional because it holds the serial port: see [mpu.md](mpu.md#at-every-boot). |
| `66-temp-log.sh` | `--with-temp-log`, and on a re-run of a board that has it | Installs `unoq-temp-log.service`, which keeps the MCU's temperature log in `/var/lib/unoq/templog` (a directory it makes for you), **instead of the CPU-bars demo**: both hold the serial port, so it disables `unoq-cpu-bars` and the units conflict. Costs: about 4 MB of disk a day, never trimmed. `bootstrap.sh` runs it after `75`, whose server shows its graph at `/data/`. See [mpu.md](mpu.md#temperature-log), which also has the way back to the demo. |
| `67-buildlight.sh` | `--with-buildlight`, and on a re-run of a board that has it | Installs `unoq-buildlight.service`, which polls GitHub Actions for one workflow's latest run and shows it on the LED matrix, **instead of the CPU-bars demo**: it disables `unoq-cpu-bars`, and `unoq-temp-log` if the board runs that, and the units conflict. Writes `/etc/unoq/buildlight.env` once, mode `0640` root and your group, with every setting commented and the repository set to this one; a re-run keeps your edits and only puts the mode back. Not with `--with-temp-log`. Costs: one HTTPS request a minute to `api.github.com`. See [mpu.md](mpu.md#build-light), which also has the way back to the demo. |
| `68-ble-sensor.sh` | `--with-ble-sensor`, and on a re-run of a board that has it | Installs `unoq-ble-sensor.service`, which reads a BME680 on the header's I2C through the MCU (`app env`) and serves temperature, humidity and pressure over Bluetooth LE as the Environmental Sensing service, **instead of the CPU-bars demo**: it disables `unoq-cpu-bars`, `unoq-temp-log` and `unoq-buildlight`, whichever is enabled, and the units conflict. **Enables `bluetooth.service`**, the one exception to what `10-optimize-board.sh` switches off: while `unoq-ble-sensor` is enabled, `10` leaves Bluetooth on (`blueman-mechanism` stays off). Refuses without the `[ble]` extra's `jeepney` in the venv (`35` installs it) or without BlueZ, and warns if the radio is blocked with `rfkill`. Not with `--with-temp-log` or `--with-buildlight`. Costs: Bluetooth's daemon, about 5 MB, and readings anyone in range can see. The MCU half has read a real BME680 (2026-11-12); the Bluetooth half has not been tried yet. See [mpu.md](mpu.md#bluetooth-sensor), which also has the way back. |
| `share/build-image.sh` (stage `70`) | on, unless both of the next two are off | Renders this documentation and builds the FAT32 image both of them hand out. `bootstrap.sh` runs it for you; run by hand, it has to come first. |
| `75-learning-web.sh` | on; `--no-learning` | Serves the course, and the installers if you fetched them, on port 8080. No authentication, on every interface. Adds a read-only mount to `/etc/fstab`. |
| `80-watchdog.sh` | `--with-watchdog` | Arms the hardware watchdog through a `systemd` drop-in (`RuntimeWatchdogSec=30s`) and re-executes `systemd` to read it. Costs: the board resets itself if `systemd` stalls for 30 seconds, though a clean firmware build with swap 80% full did not cause that on the one board it was tried on. Both timeouts are set to the same value, because this watchdog cannot count past 32 seconds and `systemd`'s ten-minute default for shutdown is refused. Not part of `--everything`. |
| `82-boot-counting.sh` | `--with-boot-counting` | Boots every **new** kernel on trial, through systemd-boot's boot counting. It writes `3` to `/etc/kernel/tries`, so `kernel-install` names the next kernel's entry `…+3.conf`, and installs `unoq-boot-health.service`, which `systemd-bless-boot` waits for. That unit passes once `sshd` is up a minute after the boot has finished, which with the USB link's own two-minute wait is a little over three minutes in. The entry is then marked good. It judges by SSH, so SSH has to be on: a stock board has it off until stage `95`. It deliberately does not hang off `boot-complete.target`, where `qbootctl.service` waits before marking the Qualcomm boot slot good: a failed check must not touch the firmware's A/B slots. An entry that fails three boots running is set aside, and the previous kernel boots by itself. The kernel the board runs now is not touched. Costs: none until a kernel is installed, and then a fallback only while the previous kernel is still installed. It needs U-Boot to let systemd-boot rename a file on the EFI partition, which a counted boot on the board showed it does: the try was counted, the check passed and the entry was marked good. [Troubleshooting](troubleshooting.md#a-new-kernel-that-did-not-come-up) has that one-reboot test. Part of `--everything`. |
| `84-rescue-entry.sh` | `--with-rescue-entry`, or `--with-recovery` (with `82`) | Adds a third boot entry, `<machine-id>-rescue.conf`, for a rescue system: SSH over the USB cable at `169.254.77.1` from an initramfs that mounts no root filesystem (issue #168). It builds that initramfs with `mkinitramfs -d /etc/unoq-rescue/initramfs`, a configuration directory of its own, so the board's ordinary initrd is built exactly as before; it installs `dropbear-bin` rather than `dropbear-initramfs`, whose scripts would go into every initrd. The host key is made per board; the keys allowed in are a copy of your `~/.ssh/authorized_keys`, and it refuses without one, since the rescue system takes no passwords. The running kernel is copied beside the rescue initrd on the EFI partition, so removing a kernel package cannot strand it. The entry's `sort-key` puts it below every kernel entry while any is good, so it is reached only on purpose or when every kernel entry has run out of tries; the script header cites systemd-boot's sorting code. It never writes `loader.conf` or another entry. Costs: about 40 MB on the EFI partition. Booted once on a UNO Q on 2026-11-01, through the counted one-shot test in [Troubleshooting](troubleshooting.md#booting-the-rescue-entry-once): SSH answered over the cable and the board came back on its kernel by itself. Not part of `--everything`. |
| `86-root-slots.sh` | `--with-root-slots` | Phase 1 of two root filesystems (issue #169). Installs [root's copy](#what-root-runs) of `recovery/unoq-root.sh` and nothing else: no unit, nothing on the disk or the EFI partition. `sudo /usr/local/lib/unoq/recovery/unoq-root.sh plan` is a dry run that reads the partition table, the root filesystem's minimum size and the EFI partition's free space, and prints this board's layout, the proposed one (`rootfs` shrunk to 10 GiB, `rootfs-b` after it) and the exact `sfdisk` script; it refuses if the root would leave under 1 GiB of a slot. `status` says which root is running. The split itself is a separate step, by hand, from the rescue shell, and not in this release: [Troubleshooting](troubleshooting.md#two-roots-planned). Costs: none. Not part of `--everything`. Undo: `sudo rm -r /usr/local/lib/unoq/recovery`, which the next step that installs root's scripts puts back, inert. |
| `85-esp-permissions.sh` | `--with-esp-lockdown` | Puts `fmask=0177,dmask=0077` at the end of the options on the `/boot/efi` line of `/etc/fstab` — last, because FAT reads them in order and a `umask=` after them would win — so the EFI partition is readable by root only, then remounts it and reads the result back. Costs: it edits the entry the board boots from (verified before it is installed, backed up to `/etc/fstab.unoq-esp.bak`), and anything that read `/boot/efi` without root no longer can. Run on one board, through a reboot: FAT ignored the new masks on a plain remount, so the step unmounted and mounted again, as it is written to. Not part of `--everything`. |
| `90-cleanup.sh` | always | Gives back what the run downloaded in order to install: apt's `.deb` files, and `uv`'s and `pip`'s download caches. Never the workspace, the SDK or a build directory. Prints free space before and after. `UNOQ_KEEP_CACHES=1` skips it. |
| `95-usb-gadget.sh` | on; `--no-usb-gadget` | Network and the fileshare drive over USB. Refreshes [root's copies of the scripts](#what-root-runs), installs the four USB units, switches `sshd` on, then [hands the USB port over from `adbd`](usb.md#adb-is-disabled-and-ssh-is-switched-on). Always run last, because it takes the USB host port, and `adb shell`, down with it: see [usb.md](usb.md). |

Any of them can be added later, either by re-running `bootstrap.sh` with the
flag or by running the step directly:

```bash
sudo bash ~/two-computers-one-board/provision/65-cpu-bars.sh
```

A few steps read environment variables that change what they do. They are
listed in [What you can change](configuration.md#provisioning-switches).

## What root runs

Six of the ten units run as root: `unoq-link`, `unoq-leds`, `unoq-usb-gadget`,
`unoq-usb-bind`, `unoq-usb-confirm` and `unoq-uplink-fallback`. They used to
execute scripts in the checkout, which is in a home directory. Anything that
could write there could then change what root did at the next boot or cable
plug, with no password asked, and so could a `git pull`.

They now run root-owned copies:

```
/usr/local/lib/unoq/
├── env              the owner's home directory and the checkout, written down
├── mcu/link-up.sh
├── recovery/*.sh    every script in recovery/: unoq-root.sh, run by hand
├── status/leds.sh
└── usb/*.sh         every script in usb/
```

The layout is the repository's, so the scripts still find each other by
relative path. Files are mode `0755`, directories `0755`, all owned by root.
`env` is `0644` and is not a settings file: it is rewritten by the next step.

**Which units point where.** `ExecStart` and every other `Exec` line of a unit
that runs as root name `/usr/local/lib/unoq/…`. The two units that have
`User=` (`unoq-cpu-bars`, `unoq-temp-log`, `unoq-buildlight` and `unoq-learn`) run as you from the Python
environment, and still name the checkout. `Documentation=` lines name the
checkout in every unit.

**What installs the copies.** Steps `45`, `50`, `86` and `95` each copy the *whole*
set before they install a unit, and each removes anything in the directory
that is not in the set. A step refuses to install a unit that names a script
which is not there.

**What a re-run prints.** Nothing changed:

```
  ok      13 of root's scripts in /usr/local/lib/unoq already match the checkout
```

A script edited in the checkout since the last run:

```
  changed  updated /usr/local/lib/unoq/usb/usb-dhcp.sh
```

That line is the moment the change reaches a root service. Until a step is
run, the board goes on running the old copy.

**Which copy you run yourself.** For commands that only read
(`usb/status.sh`, `status/leds.sh explain`, `net/wifi.sh status`), run the one
in the checkout, as before. `usb/status.sh` has a section named *what root
runs* that compares the two sets and names any script that differs. For
commands that need `sudo`, either copy works; the one under
`/usr/local/lib/unoq/` is the one the services run.

**A board set up before this.** Its units still name the checkout. Re-running
a step rewrites the units that step installs, and reloads `systemd`. Each step
ends with a `warn` naming any root unit that still runs from the home
directory, until none does. A plain `./bootstrap.sh` covers `unoq-link` and
`unoq-leds`; the four USB units are rewritten by `95-usb-gadget.sh`, which
`bootstrap.sh` runs unless it is given `--no-usb-gadget` or `--minimal`.

**To undo.** Remove the units (each step's `REVERT:` line), then
`sudo rm -r /usr/local/lib/unoq`.

`UNOQ_RUNTIME_DIR` moves the directory; it exists for the tests. See
[What you can change](configuration.md#not-for-changing).

## What is deliberately left alone

> [!WARNING]
> The Qualcomm platform services — `rmtfs`, `tqftpserv`, `qbootctl` — are
> marked do-not-touch. Disabling them can leave the board unbootable.
> `zramswap` also stays: it provides the compressed swap described in
> [mpu.md](mpu.md#swap-in-use-is-not-a-problem-here).

## The same thing by hand

The user-level steps, written out, for when you want to see what the scripts
are doing or reproduce them somewhere else. The scripts are the source of
truth; if this and they disagree, they are right.

```bash
# Versions come from the two lock files; -c pins what is installed and -b
# what builds it. P is this checkout.
P=~/two-computers-one-board
ZL=$P/mcu/requirements-zephyr-lock.txt
PL=$P/python/requirements-lock.txt

# 1. uv, then the host tools
curl -LsSf https://astral.sh/uv/install.sh | sh
for t in cmake ninja west; do uv tool install -c $ZL -b $ZL $t; done

# 2. The Zephyr SDK (arm-zephyr-eabi only), into ~/zephyr-sdk-<version>.
#    Unpack the "minimal" archive from the sdk-ng releases page, then, with
#    cmake and wget on PATH:
./setup.sh -t arm-zephyr-eabi -c

# 3. The Zephyr workspace. The version and the module filter are the ones in
#    provision/user/30-zephyr-workspace.sh and west-project-filter.
mkdir -p ~/zephyrproject && cd ~/zephyrproject
uv venv --python 3.13 .venv
uv pip install --python .venv/bin/python -c $ZL -b $ZL west imgtool
.venv/bin/west init -m https://github.com/zephyrproject-rtos/zephyr --mr <version> --clone-opt=--depth=1 .
.venv/bin/west config manifest.project-filter -- "<the line in west-project-filter>"
.venv/bin/west update --narrow -o=--depth=1
.venv/bin/west zephyr-export
uv pip install --python .venv/bin/python -c $ZL -b $ZL natsort \
  -r zephyr/scripts/requirements-base.txt -r zephyr/scripts/requirements-build-test.txt

# 4. The Linux-side Python
cd $P && uv venv .venv
uv pip install --python .venv/bin/python -c $PL -b $PL gpiod smbus2 pyserial spidev smpclient
uv pip install --python .venv/bin/python -c $PL -b $PL -e 'python[docs]'

# 5. The shell shortcuts
echo 'source ~/two-computers-one-board/env.sh' >> ~/.bashrc
```

The module filter keeps the workspace at ~2 GB by skipping vendor HALs for
hardware this board does not have.

> [!WARNING]
> Never `rm -rf` a module directory without filtering it out first. west would
> then be managing a project whose checkout has vanished. Change the filter,
> then delete.
