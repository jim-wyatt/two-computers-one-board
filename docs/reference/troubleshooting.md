<!--
Copyright (c) 2026 Jim Wyatt
SPDX-License-Identifier: MIT
-->
# Troubleshooting

Symptom → cause. Most of these cost real time to diagnose the first time.

## What a healthy boot looks like

Read this before chasing anything in the logs. A boot with **zero failed units
and every service working** still prints a dozen alarming lines at priority
`err` and `warning`. None of them is a fault.

### The test

A line that is there on **every boot** is scenery. Compare this boot with the
previous one:

```bash
sudo journalctl -b -p err -o cat | sort | uniq -c      # this boot
sudo journalctl -b -1 -p err -o cat | sort | uniq -c   # the previous one
```

A line that is new is the one worth reading. The count is a weaker signal than
it sounds: on the board this was last checked on (10 October 2026, kernel
7.0.0) one boot had 13 lines at `err` and the next had 17, and the whole
difference was the `tmux-spawn` line below, which is printed once for every
terminal pane you open.

The health check itself is short:

```bash
systemctl --failed                         # must list nothing
systemctl list-units 'unoq-*' --all        # none of them "failed"
```

### Lines every healthy boot prints

At priority `err`:

```
pm4125_codec 1c40000.spmi:pmic@0:audio-codec@f000: missing qcom,mbhc-buttons-vthreshold-microvolt entry
va_macro a730000.codec: qcom,dmic-sample-rate dt entry missing
qcom-soundwire a610000.soundwire: din-ports (0) mismatch with controller (1)
qcom-soundwire a610000.soundwire: dout-ports (5) mismatch with controller (6)
qcom-soundwire a740000.soundwire: din-ports (3) mismatch with controller (4)
MultiMedia1: ASoC: no backend DAIs enabled for MultiMedia1, possibly missing ALSA mixer-based routing or UCM profile
qcom_q6v5_pas ab00000.remoteproc: timeout waiting for ssctl service
/usr/lib/udev/rules.d/90-alsa-restore.rules:18 GOTO="alsa_restore_std" has no matching label, ignoring.
CPUidle PSCI: failed to create CPU PM domains ret=-517
CPUidle PSCI: CPU 0 failed to PSCI idle
CPUidle PSCI: Failed to create psci-cpuidle device
Bluetooth: hci0: Frame reassembly failed (-84)
Failed to start tmux-spawn-….scope - tmux child pane … launched by process …
```

And at `warning`, the two that look worst:

```
! Random seed file '/boot/efi/loader/random-seed' is world accessible, which is a security hole! !
File /var/log/journal/…/system.journal corrupted or uncleanly shut down, renaming and replacing.
```

| Lines | What it is |
|---|---|
| `pm4125_codec`, `va_macro`, `qcom-soundwire`, `MultiMedia1: ASoC` | The vendor devicetree describing audio hardware this board does not expose. Not this project's. |
| `90-alsa-restore.rules … no matching label` | A Debian packaging wart in the ALSA udev rules. |
| `CPUidle PSCI: …` | Real, and not harmless in the long run: the CPU cores have no idle states on kernel 7.0 (`/sys/devices/system/cpu/cpuidle/current_driver` reads `none`). **Fixed on Arduino's 7.2.11**, where the first two lines still appear, the third does not, and `current_driver` reads `psci_idle`. It breaks nothing you will notice. The cause is a kernel bug. In 7.0, `cpuidle-psci` creates its device as a *faux* device, which gets one probe attempt and is thrown away on `-EPROBE_DEFER` instead of being retried. Its probe runs at 0.26 s, before the CPU power domains exist, and the domains come up at 0.30 s, too late. Nothing on the board can fix it: there is no device left to re-bind, and `CONFIG_ARM_PSCI_CPUIDLE` is built in and can't be a module. The cmdline flags `clk_ignore_unused pd_ignore_unused deferred_probe_timeout=30` are not the cause: all of this happens in the first third of a second, and a faux device never goes on the deferred list. Upstream fixed it in v7.3-rc2 with [cpuidle: psci: Fix support for probe deferral by dropping the faux device](https://github.com/torvalds/linux/commit/0606f2114e2dc88fe293858fd991cda2688b8c3a), so the fix is a newer board kernel: `sudo apt install linux-image-arduino`, after turning on [boot counting](#a-new-kernel-that-did-not-come-up). The history is in [issue #39](https://github.com/jim-wyatt/two-computers-one-board/issues/39). |
| `Random seed file … world accessible` | Real, and small. `/boot/efi` is FAT, which has no permission bits, so every file on it reads as `755` whatever you `chmod`. `./bootstrap.sh --with-esp-lockdown` fixes it with mount options; see [provisioning](provisioning.md). |
| `system.journal corrupted or uncleanly shut down` | The board lost power without being shut down, which is how most people turn it off. It reads like data loss and is the journal starting a new file. |
| `tmux-spawn-….scope` | From your login session, not the board: a cgroup delegation problem in `systemd --user`. One line per terminal pane. Harmless to the services. |
| `qcom_q6v5_pas … ssctl`, `Bluetooth: hci0: Frame reassembly failed` | Seen on consecutive healthy boots. Nobody has explained them. |

The last row is listed because those lines pass the test above, not because
anyone knows what they mean.

### Two minutes of userspace is deliberate

`systemd-analyze` reports a little over two minutes of userspace time. That is
not a slow boot. `unoq-usb-confirm.service` waits 120 seconds on purpose before
it declares the boot healthy and clears the bind guard's counter, and the boot
is not "finished" until it has:

```bash
systemd-analyze blame | head -3
```

```
2min 116ms unoq-usb-confirm.service
   19.934s unoq-usb-gadget.service
    6.661s dev-mmcblk0p68.device
```

Everything else is up long before that. See
[From power to prompt](../learn/from-power-to-prompt.md).

### What each unit logs when it is working

```bash
sudo journalctl -b -u unoq-usb-gadget -o cat      # or any other unit
```

Taken from a healthy boot with the USB-C port in **host** mode and the board on
wifi. With the port plugged into a computer the USB lines differ: there will be
a bind attempt, and a lease.

```
unoq-link             UNO Q link up: BOOT0(line 37)=0  UART-enable(line 70)=1  on /dev/gpiochip1
unoq-usb-gadget       gadget built (c.1 = ncm.usb0 + mass_storage)
                      built only, not binding (--build)
                      created br-usb
                      no gadget interfaces yet - the bridge is up and waiting
                      asking for 192.168.137.210 again (last address on this link)
unoq-usb-confirm      already confirmed
unoq-uplink-fallback  wifi is already on - nothing to do
unoq-learn            serving /srv/unoq-share on port 8080
```

Three things here read like problems and are not.

**`built only, not binding` and `no gadget interfaces yet` look like a failure
to start.** They are the gadget being prepared and then waiting. Nothing can
bind until the port is plugged into a computer; see [usb.md](usb.md).

**`unoq-uplink-fallback` logging at all looks like a fallback fired.** The
opposite: it checked, and there was nothing for it to do.

**`bind attempt 1/3`, when the port is plugged into a computer, looks like a
retry.** It is the first and only attempt. The counter belongs to the bind
guard, and `unoq-usb-confirm` clearing it two minutes later is the success
signal.

`unoq-usb-bind`, `unoq-usb-confirm` and `unoq-uplink-fallback` show as
`inactive (dead)` once they have run. They are one-shot jobs, and that is what
finished looks like.

## Setting up

What stopped `./bootstrap.sh`, or the steps before it, on a 2 GB board that had
been used before and carried the October 2025 factory image. The script now
handles most of these itself. They are here for a checkout older than that, and
for when it cannot.

**`No network with SSID '...' found`** from `nmcli device wifi connect`, and
the network is hidden. Adding `hidden yes` gave the same message. Save a
profile, then bring it up; the second command asks for the password:

```bash
sudo nmcli connection add type wifi ifname wlan0 con-name home ssid "your network name" \
  802-11-wireless.hidden yes wifi-sec.key-mgmt wpa-psk
nmcli --ask connection up home
```

The board joins it by itself from then on. `wpa-psk` is
what was tried, and is right for WPA2. A network that is WPA3 only should want
`sae` in its place.

**`SSL certificate problem: certificate is not yet valid`**, or `HTTPS fails
because the clock is wrong` from `bootstrap.sh`. The board has been off the
network and its clock is behind. That one was ten months behind, and
`systemd-timesyncd` was running without having had an answer. A restart was
enough:

```bash
sudo systemctl restart systemd-timesyncd
timedatectl                                 # "System clock synchronized: yes"
```

`bootstrap.sh` does this itself and waits up to a minute. If it warns that `the
clock is not synchronized` and carries on, the network may be blocking NTP; with
the right time set by hand, the setup works all the same.

**`Could not get lock /var/lib/apt/lists/lock`** and then `FAILED  apt-get
upgrade` in stage `10`. The board's daily update job was already running: its
timer had been overdue for months, and fired when the clock was put right. Stage
`10` switches the timer off, but that does not stop a run already under way. It
now stops the one that only downloads (`apt-daily`), and waits up to 15 minutes
for the one that installs (`apt-daily-upgrade`). On an older checkout, wait
until this says `inactive`, then run `./bootstrap.sh` again:

```bash
systemctl show -p ActiveState --value apt-daily.service
```

Not `systemctl is-active`: while the job runs its state is `activating`, and
`is-active` counts that as a no.

**`uv ... install failed - check network access`** in stage `20`, and the
network is fine. Look at `echo $TMPDIR`. If it is `/data/local/tmp`, the setup
was started with `adb shell '<command>'`, which is not a login shell and keeps
Android's settings: a temporary directory that does not exist here, and a
`umask` of `0000`, which makes every file it creates writable by anyone. Typing
`adb shell` and working at the prompt avoids both, because the image corrects
them at login. For a command from a script, ask for a login shell:

```bash
adb shell 'bash -lc "cd ~/two-computers-one-board && ./bootstrap.sh"'
```

`bootstrap.sh` now corrects both for its own run, and warns that it did. It does
not go back over files made before it: `find ~ -xdev -perm -0002 ! -type l`
lists any that are writable by anyone, a checkout cloned that way among them.

**`failed to create directory ... .cache/uv: Permission denied`** in stage `20`.
`~/.cache` belongs to root: a step running as root created it, on a board that
had none. `sudo chown -R "$(id -un)": ~/.cache`, and run it again. The script now
makes the directory first, as you.

**`names the LEDs the old way`** from stage `50`, and LED 1 and LED 2 are dark.
The board runs a kernel from before 7.0, which calls the LEDs `red:user`,
`green:wlan` and so on. [A board with an older
image](../setup.md#a-board-with-an-older-image) has the commands that move it to
Arduino's current one.

## The board looks dead

**Firmware flashed and "Verified OK", but nothing runs.**
BOOT0 (`gpiochip1` line 37) is high or floating, so the STM32 booted its ROM
bootloader instead of your image. Confirm by reading the PC — anything around
`0x0bf9xxxx` is ROM, not flash:

```bash
/opt/openocd/bin/openocd -s /opt/openocd -f /opt/openocd/openocd_gpiod.cfg \
  -c init -c "reset run" -c "sleep 1000" -c halt -c "reg pc" -c shutdown
```

Fix: `~/two-computers-one-board/mcu/link-up.sh`, then re-flash. Check `unoq-link.service` is
enabled so it survives reboots.

**`/dev/ttyHS1` reads zero bytes, but the MCU seems fine.**
The UART link-enable (`gpiochip1` line 70) is not driven high. The MCU
transmits happily into a disconnected path. Same fix: `link-up.sh`.

To prove the MCU is actually alive and transmitting, check `LPUART1` — `CR1`
should show UE/TE/RE set (`0x2d`) and `ISR` should show TC/TXE:

```
mdw 0x46002400 1    # CR1
mdw 0x4600241c 1    # ISR
```

**The link was fine until I inspected it.**
You ran `gpioget` on line 37 or 70. It requests the line as an input, which drops
the drive — reading these pins breaks them. The values it returns (`37=active`,
`70=inactive`) look like a diagnosis but are just the floating state you created.
Fix: `link-up.sh`. Check them non-destructively instead:

```bash
gpioinfo -c gpiochip1 37 70      # both must say `output`
```

See [hardware.md](hardware.md#the-two-gpios-nobody-documents).

**`Device or resource busy` on `/dev/ttyHS1`, or `PortBusy` from Python.**
Something else holds it — the `unoq-cpu-bars` service, `tio`, `mcucon`, a stale
Python handle, or (if it were re-enabled) `arduino-router`. The usual answer is
`sudo systemctl stop unoq-cpu-bars`; the full entry, with the message text, is
[under LED matrix](#the-serial-port-is-busy). If nothing appears to hold it,
see [the note on `tio`](#tio-can-leave-the-port-unusable-after-it-exits).

**LED 3 is yellow.**
The MCU is running a firmware image that has not been confirmed, so the next
reset puts the previous one back. That is what an update over serial looks like
until you confirm it. To keep the image:

```bash
sudo systemctl stop unoq-cpu-bars
hpy -c "from unoq import fota; fota.confirm(); print(fota.images())"
sudo systemctl start unoq-cpu-bars
```

To reject it, reset the MCU without confirming. See
[mcu.md](mcu.md#update-over-serial-no-swd).

**LED 3 and LED 4 are dark, and so is the matrix.**
The microcontroller is not running this project's firmware: nothing is driving
its two LEDs. Within about two and a half minutes LED 2 starts blinking red
as well, because the demo gives up trying to reach it and
`systemctl --failed` lists `unoq-cpu-bars.service`. Put the firmware back,
then start the demo again:

```bash
~/two-computers-one-board/mcu/zbuild.sh && ~/two-computers-one-board/mcu/flash-all.sh
sudo systemctl reset-failed unoq-cpu-bars && sudo systemctl start unoq-cpu-bars
```

The one known cause that is not something you did: Arduino's
`arduino-burn-bootloader.service`, which writes the stock bootloader over the
chip at boot. Setup disables it; `systemctl is-enabled arduino-burn-bootloader`
should say `disabled`.

**LED 3 is red.**
A part of the firmware failed to start. At present that means the LED matrix:
the MCU's boot output says `LED matrix unavailable`. See
[LED matrix](#led-matrix).

**LED 4 is red.**
The MCU has not received one of the firmware's `app` commands for four seconds.
On a board without `unoq-cpu-bars` that is the normal state: nothing is talking
to it. On a board with the service, check it is running:

```bash
systemctl status unoq-cpu-bars
journalctl -u unoq-cpu-bars -n 20 --no-pager
```

If the service is running and LED 4 is still red, the serial link is not
carrying data. Run `~/two-computers-one-board/mcu/link-up.sh` and see the
entries above.

**LED 2 is red.**
Something needs a person: a systemd unit has failed, or the USB bind guard has
reached its limit.

```bash
systemctl --failed
~/two-computers-one-board/usb/bind-guard.sh status
```

Fix the unit and `sudo systemctl reset-failed <unit>`, or see
[the bind guard](usb.md#the-bind-guard). The LED follows within about five
seconds. What all four LEDs mean: `~/two-computers-one-board/status/leds.sh
explain`.

## Serial output is wrong or missing

**A stock Zephyr sample prints nothing.**
Upstream defaults `zephyr,console` to `usart1`, which is the *Arduino header
pins*, not the MPU link. Override to `lpuart1` — see
[`mcu/app/boards/arduino_uno_q.overlay`](../../mcu/app/boards/arduino_uno_q.overlay).

**Shell prompt fights with application output.**
Do not `printk` on a timer when the shell is enabled. Expose a shell command
instead and let the MPU poll it.

## Build and flash

**`nothing built yet: … zephyr.signed.hex is missing - run zbuild first`.**
`zflash` (`mcu/flash.sh`) with no image named flashes this project's own build,
and there is not one yet. Run `zbuild`, then `zflash` again.

**`openocd missing at /opt/openocd/bin/openocd`.** `flash.sh` looks for OpenOCD
under `/opt/openocd`, and it is not there. Check with `ls /opt/openocd/bin/`. To
build it again, see [Rebuilding OpenOCD](development.md#rebuilding-openocd). If
you have a copy somewhere else, name it: `OCD_ROOT=/path/to/openocd zflash`.

**`MISSING: <tool> - run tools/install-dev-tools.sh`** from `tools/check.sh`. A
quality gate's tool is not installed, and a missing tool is a failure, not a
skip. Run the command it names:
`~/two-computers-one-board/tools/install-dev-tools.sh` (no `sudo`, no `apt`).

**`west flash` fails with `stm32cubeprogrammer not found`.**
That is the board's default runner and it is not installed. Use `-r openocd`,
or `zflash`.

**`west flash -r openocd` crashes in `samefile()`.**
Zephyr's runner resolves board support in-tree and `uno_q` ships no `support/`
directory (`runners/openocd.py:92`). Restore it:

```bash
cp -r ~/two-computers-one-board/mcu/board-support/support ~/zephyrproject/zephyr/boards/arduino/uno_q/
```

Needed again after a Zephyr version bump.

**Two errors on every flash:**
`Translation from khz to adapter speed not implemented` and
`Execution of event reset-init failed`. Harmless — the bitbang adapter has no
configurable speed. Programming and verify still succeed.

**Board stops booting after flashing.**
You probably flashed the unsigned `zephyr.hex` over the MCUboot chain. It links
into slot0 with no image header, so the bootloader refuses it. Recover with
`~/two-computers-one-board/mcu/flash-all.sh`.

**`native_sim` fails with a `CONFIG_64BIT` error.**
Use `native_sim/native/64` — the plain target is 32-bit and this is aarch64.

**`Error finding board: arduino_uno_q` / `No module named 'jsonschema'`.**
Something configured `mcu/app` with a bare `cmake` instead of `west`, so
`list_boards.py` ran under `/usr/bin/python`. Zephyr's script dependencies live
only in `~/zephyrproject/.venv`, which is the interpreter `west` uses.

Usually the culprit is the **CMake Tools extension**: it prompts on open, writes
`cmake.sourceDirectory` into `.vscode/settings.json` itself, and then configures
into a stray `two-computers-one-board/build/` on every window open. It is listed under
`unwantedRecommendations` — uninstall it, and delete both the setting and the
directory. Build with the **MCU: build** task (`zbuild.sh`); `clangd` needs
nothing from CMake Tools, only the `compile_commands.json` that build symlinks.

## SMP / MCUmgr

**`mcumgr: command not found` in the shell.**
Expected. SMP-over-shell registers no command; the shell sniffs SMP frames out
of the byte stream.

**SMP times out right after using the shell.**
The UART needs a settle delay between handles. `unoq` does this for you; raw
scripts must close, sleep, then open.

**MCUmgr features silently missing.**
`CONFIG_MCUMGR_TRANSPORT_SHELL` disables itself without `CONFIG_BASE64` and
`CONFIG_CRC`. Kconfig warns but the build succeeds — check the generated
`.config`, not just the build log.

## LED matrix

**The panel stays dark.**
It starts lazily — nothing is lit until the first `app bars` or `app matrix px`.
After that, check `sweeps` in `app status` is climbing by ~962/s: a count stuck
at zero means the refresh timer never started, and the boot log says `LED matrix
unavailable` if `gpiof` or `timers17` were missing from the devicetree.

**The bars hang from the top instead of standing on the bottom.**
The panel's orientation depends on how the board is mounted and the firmware
cannot know it. `app matrix flip` rotates 180° and stores that in NVS.

**`app bars` says `usage` or `outside 0..100`.**
One to seven values, each 0..100. `unoq.MCU.bars()` clamps percentages for you
but raises on the wrong *number* of bars — see [mpu.md](mpu.md#cpu-bars-on-the-led-matrix).

**Something else on PF0..PF10 misbehaves.**
Those eleven pins are the matrix. The refresh ISR retakes them every 10 µs, so
any other user of them will lose. PF11–PF15 are untouched.

### The serial port is busy

**`/dev/ttyHS1` is "device busy" — `mcucon`, `tio` and `unoq.MCU` all fail.**
The boot service is probably running and holding the port open.
`sudo systemctl stop unoq-cpu-bars`, and start it again when you have finished.
Flashing over SWD is unaffected.

Since [#55] `unoq.MCU` and `mcucon` report this properly. `unoq.MCU` raises `PortBusy` (and `mcucon` prints it),
which names the process holding the port and the command to stop it, instead of
surfacing a bare `errno 16`:

```
unoq.mcu.PortBusy: /dev/ttyHS1 is flagged exclusive. Open right now: unoq-cpu-bars (pid 812).
  Stop it first - for the demo that is:  systemctl stop unoq-cpu-bars
```

The other form of the message begins the same way and continues `but no process
this user can see has it open`. That is the case in the note below, and the
message ends with the fix: `systemctl restart unoq-cpu-bars`.

> ### `tio` can leave the port unusable after it exits
>
> This is the confusing one, and it looks like a hardware fault.
>
> There are **two different locks** on a serial port and they do not see each
> other. `flock` — which is what pyserial's `exclusive=True` takes — is
> *advisory*: it stops another pyserial caller and nothing else. `TIOCEXCL` —
> which is what `tio` and `screen` set — is enforced by the kernel, and any
> later `open()` fails with `EBUSY`.
>
> **`TIOCEXCL` is per-tty state, cleared only when the *last* file descriptor
> closes.** `unoq-cpu-bars.service` holds the port open permanently. So a `tio`
> that is killed rather than quit cleanly can leave the flag set with nothing
> to show for it:
>
> ```console
> $ sudo lsof /dev/ttyHS1
> unoq-cpu- 255481 arduino 3uW CHR 237,1 0t0 149 /dev/ttyHS1
> $ hpy -c "import os; os.open('/dev/ttyHS1', os.O_RDWR)"
> OSError: [Errno 16] Device or resource busy
> ```
>
> The only process listed is the one that has always had it open and is not the
> cause. Nothing in `lsof` explains the `EBUSY`, because the flag outlives the
> process that set it.
>
> ```bash
> sudo systemctl restart unoq-cpu-bars   # closes every fd, clearing the flag
> ```
>
> `unoq.MCU` now takes both locks itself (`open_port()` in
> `python/unoq/mcu.py`), which mostly closes this off: `tio` can
> no longer open the port while the service is running, so it cannot flag it.
> `tio` **waits silently** rather than reporting the refusal — it retries by
> default, so it looks like a hang. That is the port being held, not a fault.

[#55]: https://github.com/jim-wyatt/two-computers-one-board/issues/55

**The panel is stuck showing an old frame.**
Something killed the daemon with SIGTERM instead of SIGINT, so the cleanup that
blanks it never ran. `app matrix off`, or `hpy -c "from unoq import MCU;
MCU().matrix_off()"`. The systemd unit sets `KillSignal=SIGINT` to avoid this.

**You edited a script and the board still does what it did before.**
The services that run as root do not run the scripts in the checkout. They run
root-owned copies in `/usr/local/lib/unoq/`, and those change only when a
provisioning step is run. `usb/status.sh` says whether the two differ, under
*what root runs*. To refresh every copy:

```bash
sudo bash ~/two-computers-one-board/provision/50-status-leds.sh
```

When each script then takes effect is listed in
[Trying a script change on the board](development.md#trying-a-script-change-on-the-board).

**A provisioning step warns that units "still run as root from the checkout".**
The board was set up before root had its own copies, and the step that
installed those units has not been run since. Run the step the warning names.
A run with `--no-usb-gadget` or `--minimal` does not run `95-usb-gadget.sh`,
so the four USB units need that step, or a plain `./bootstrap.sh`.

**A service fails with `status=203/EXEC` after you move the checkout.**
A virtualenv is **not relocatable**. Its console scripts carry an absolute
shebang, so after `mv ~/old-name ~/new-name` the file at the new path still
begins `#!/home/you/old-name/.venv/bin/python`. systemd reports

```
Failed at step EXEC spawning .../.venv/bin/unoq-cpu-bars: No such file or directory
status=203/EXEC
```

which names the *script*, not the interpreter that is actually missing. **Delete** the venv and
rebuild it — do not try to repair it in place:

```bash
rm -rf ~/two-computers-one-board/.venv
bash  ~/two-computers-one-board/provision/user/35-python-venv.sh
bash  ~/two-computers-one-board/tools/install-dev-tools.sh    # dev extras
sudo systemctl restart unoq-cpu-bars unoq-learn
```

The `rm -rf` is not belt-and-braces. Re-running the install over a moved venv
fixes only the packages it reinstalls: `uv` sees everything else as already
present and never rewrites those shebangs. That leaves a venv where `python`
works and `mypy`, `clang-format` and `zensical` all fail with

```
cannot execute: required file not found
```

which is `execve` reporting the *interpreter* is missing, not the script.

Re-running the provisioning scripts rewrites the units for the new path;
`install_unit` now refuses to install a unit whose interpreter is missing, so
this is caught at provisioning time rather than at the next boot.

**`unoq-cpu-bars: command not found`.**
The program is installed into the project's Python environment, at
`~/two-computers-one-board/.venv/bin/unoq-cpu-bars`, and that directory is not
on `PATH`. Type the full path, or use `hpy -m unoq.cpubars`. Stop the service
first if it is running: it holds the serial port.

## USB and network

The USB link has its own list, with the one command that prints the whole
picture: [usb.md](usb.md#troubleshooting). The entries here are the messages
you meet before you get that far.

**`<hostname>.local` does not resolve.**
First check the name: run `hostname` on the board, and use that with `.local`
on the end. A board that has been set up before may have been given a name of its
own, and then `uno-q.local` finds nothing. The name is published by `avahi-daemon` on the board:

```bash
systemctl is-active avahi-daemon
```

`provision/95-usb-gadget.sh` installs and enables it. If it is active, your
computer may have this kind of lookup (mDNS) turned off, as some managed or
hardened Windows machines do. In PowerShell, a `0` here means a policy has done
that:

```powershell
Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' | Select-Object EnableMDNS
```

The link itself still works, so connect by number instead:
`~/two-computers-one-board/usb/status.sh` prints the board's address on the USB
link, and `ip -br addr` prints all of them.

**`no network access - the SDK, Zephyr and PyPI all need to be reachable`**
from `bootstrap.sh`. Its first check fetches `https://github.com` and gives up
after 20 seconds. Nothing has been changed yet. Get the board online, confirm
with `curl -I https://github.com`, and run `./bootstrap.sh` again. If curl
complains about a certificate instead, it is [the clock](#setting-up).

**`the gadget is not bound to a UDC - nothing would be left`** from
`net/wifi.sh off` or `check`. The board is not a USB device to anything right
now, so turning wifi off would leave no way in. The script has refused, and
wifi is still on. Plug the USB-C port into a computer, then look at
`~/two-computers-one-board/usb/status.sh`.

**`no computer on br-usb: no gateway, and no IPv4 or IPv6 neighbor either`**
from the same command. The gadget is bound, and nothing on the other end of the
cable has answered. Check the cable carries data, and that the computer shows a
new network adapter. If the computer is meant to share its internet connection,
turn that on there.

**`REFUSING to bind: 3 consecutive boots never confirmed`** in the journal.
The bind guard has stopped the USB gadget binding, because the board kept
rebooting soon after doing so. Wifi has been turned back on so that you can
reach it. Cause, how to look, and the two commands that clear it:
[the bind guard](usb.md#the-bind-guard).

**`/srv/unoq-share has no content`** from `provision/75-learning-web.sh` or
`./bootstrap.sh`. The web server serves the drive image, and
the image has not been built. Build it, then run the step again:

```bash
sudo bash ~/two-computers-one-board/share/fetch-vscode.sh     # ~1.8 GB, needs internet
sudo bash ~/two-computers-one-board/share/build-image.sh
sudo bash ~/two-computers-one-board/provision/75-learning-web.sh
```

## Toolchain

**`apt install openocd` does not work.**
Debian ships 0.12.0 (2023), predating libgpiod v2. Rebuild from upstream master:
`sudo bash ~/two-computers-one-board/tools/build-openocd.sh`.

**Packages look outdated but must not be upgraded.**
`cbor2` (<6 by `smp`), `pydantic-core` (pinned exactly by `pydantic`), and
Zephyr's own venv pins. See
[Working on this project](development.md#maintenance).

**An extension "update" will not install.**
`--install-extension <id> --force` does not bump versions — name the version
explicitly. If that reports *"not found"*, that version has no build for this
board (**linux-arm64**); publishers routinely ship x64 and Windows first.

Do **not** read "not found" as "already current" — a newer arm64 build may
exist *below* the version you tried. `check-versions.sh` reports the newest
arm64-installable version, which is the one to name. To see every build:

```bash
~/two-computers-one-board/tools/check-versions.sh          # arm64-correct
```

Use `…/server/bin/code-server` to install; the `remote-cli/code` binary needs a
live VS Code session and is not on `PATH`.

## Recovery

Back to stock Arduino firmware:

```bash
~/two-computers-one-board/mcu/restore-arduino-firmware.sh
```

Works even though `~/.arduino15` is gone, provided you copied the stock image
off the board first. It is Arduino's build, so this repository does not ship it
— see [third-party.md](../third-party.md). Point `STOCK_FW` at your copy.

**`no stock MCU firmware found`** from `provision/55-purge-arduino.sh` or
`./bootstrap.sh --with-purge`. The purge deletes the only copy of Arduino's
firmware image on the board, so it refuses to run until one has been saved.
Nothing has been removed. The message prints what to do; in short:

```bash
find ~/.arduino15 -name '*stm32u585xx*.hex'
mkdir -p ~/uno-q-backup && cp <that file> ~/uno-q-backup/
```

then run the purge again. If the image is already gone and you accept that,
`sudo UNOQ_ALLOW_NO_STOCK_FW=1 bash ~/two-computers-one-board/provision/55-purge-arduino.sh`
(the variable goes after `sudo`, or it does not reach the script).
`bootstrap.sh` prints a shorter warning with the same first words during its
preflight, and carries on with everything else, but it does not flash the
microcontroller. To flash anyway, run `mcu/flash-all.sh` yourself, or run
`UNOQ_ALLOW_NO_STOCK_FW=1 ./bootstrap.sh`.

**No network reaches the board at all.**
If the USB gadget will not bind and wifi is off, the MPU's serial console,
`/dev/ttyMSM0`, still offers a login and shows kernel messages from the first
boot line. Which pads it comes out on is not yet verified — see
[hardware.md](hardware.md#the-third-uart-the-mpus-own-console).

### A new kernel that did not come up

With `--with-boot-counting` ([provisioning.md](provisioning.md)), a newly installed kernel's boot entry has a try counter, and `bootctl list` shows it:

```
id: f182…-7.0.1+2-1.conf      two tries left, one used
id: f182…-7.0.1+0-3.conf      bad: three boots and never marked good
```

An entry at `+0` is sorted below every good one, so the board boots the previous kernel without anyone touching it. That is the safety net working, not a fault. LED 2 shows both: a slow yellow blink while a counted boot waits to be marked good, and a slow blue blink once an entry has been set aside at `+0` ([hardware.md](hardware.md#what-this-project-shows-on-them)). The mark comes a little over three minutes into the boot, not at once: the check waits for the boot to finish, which takes [two minutes by design](#two-minutes-of-userspace-is-deliberate), and then a minute more. To find out why the new kernel failed, look at its boot. `journalctl --list-boots` lists them, and in a failed one `systemctl status unoq-boot-health` says whether the boot never finished or `sshd` never came up. Once the cause is fixed, reinstall the kernel package, which writes a fresh entry with a full counter. To keep the old kernel for good, remove the new one.

**Testing it with one reboot.** Boot counting needs U-Boot to let systemd-boot rename a file on the EFI partition. On the UNO Q it does: this test passed, and the boot it counted logged `Marked boot as 'good'. (Boot attempt counter is at 1.)`. To check it again, after a U-Boot update say, boot the kernel the board already runs through a second, counted entry, so the worst case is an ordinary boot. `bootctl set-oneshot` cannot pick it, because Linux cannot write U-Boot's EFI variables (`bootctl status` lists none), so the test points `loader.conf`'s `default` at it for a while:

```bash
sudo bash ~/two-computers-one-board/provision/82-boot-counting.sh   # if it is not installed yet
cd /boot/efi/loader
E="$(ls entries/*-"$(uname -r)".conf)"                               # the running kernel's entry
sudo sh -c "sed 's/^title .*/title counting test/' '$E' > entries/unoq-test+1.conf"
sudo cp loader.conf loader.conf.unoq-test.bak
sudo sed -i 's/^default .*/default unoq-test*/' loader.conf
sudo reboot
```

A few minutes after the board is back, past the health check:

| `ls /boot/efi/loader/entries` shows | Means |
|---|---|
| `unoq-test.conf` | It all works: the try was counted, the health check passed, and the entry was marked good. |
| `unoq-test+0-1.conf` | The count works, but the entry was not marked good. `systemctl status unoq-boot-health systemd-bless-boot` |
| `unoq-test+1.conf`, unchanged | Nothing was renamed: either it did not boot this entry (`bootctl status`, *Current Entry*), or U-Boot cannot write the partition, and boot counting cannot work on this board. |

`journalctl -b -u unoq-boot-health -u systemd-bless-boot` shows the check passing and the entry being marked. Afterwards, put the default back and remove the test entry:

```bash
cd /boot/efi/loader
sudo mv loader.conf.unoq-test.bak loader.conf
sudo rm entries/unoq-test*.conf
sudo reboot                                                         # back to the ordinary entry
```

### Booting the rescue entry once

With `--with-rescue-entry` ([provisioning.md](provisioning.md)), the EFI partition has a third entry, `<machine-id>-rescue.conf`: a rescue system that brings up the USB cable as a network link at `169.254.77.1`, starts an SSH server, and mounts no root filesystem at all. It sorts below every kernel entry, so the board only reaches it when every kernel entry has run out of tries, or when you point it there. Until it has been booted once, nobody knows that it works: that is this test.

**The risk.** This boots the board into a system that has never run on it. The test is built so that whatever happens, a power cycle brings the board back on its ordinary kernel: the entry is a counted copy with one try, and systemd-boot spends the try *before* it starts the kernel. So:

- if the rescue system comes up, you get a shell over the cable, and `reboot -f` brings the board back;
- if it comes up but nobody logs in within ten minutes (no USB link, say), it reboots itself (`unoq.rescue_timeout=600`), and if it panics it reboots after ten seconds (`panic=10`);
- if it hangs before either of those can act, nothing restarts it: **unplug the board and plug it in again.** That is the one case that needs a hand on the board. Plan the test for when one is free.

The rescue boot also never runs `qbootctl`, so the Qualcomm slot is not marked good for that one boot. It was marked good by the boot before, and the next ordinary boot marks it again; how many unmarked boots the firmware tolerates is not known ([hardware.md](hardware.md#the-qualcomm-boot-chain-look-do-not-touch)), so do not repeat the test in a loop.

**Before you start**, check that your computer can talk link-local on the cable. Windows and macOS give the adapter a `169.254.x.y` address by themselves about a minute after no DHCP server answers. On Linux with NetworkManager, set that connection's IPv4 method to *Link-Local Only*, or add an address by hand: `sudo ip addr add 169.254.77.2/16 dev <the adapter>`. Log in with the key that logs you in to the board now: the rescue system has a copy of your `~/.ssh/authorized_keys` and takes no passwords.

**The test.** `bootctl set-oneshot` cannot be used, because Linux cannot write U-Boot's EFI variables. Nor can `loader.conf`'s `default` be pointed at the test entry: this systemd-boot leaves the try counter out of an entry's id, so a `default` that names `…-rescue-test+1.conf` matches nothing and the kernel boots, and one that names `…-rescue-test.conf` goes on matching the entry after its try is spent, booting the rescue system every time. The one-shot is made by **order** instead, with `loader.conf` left as it is:

```bash
sudo bash ~/two-computers-one-board/provision/84-rescue-entry.sh   # if it is not installed yet
cd /boot/efi/loader
M="$(cat /etc/machine-id)"
sudo sh -c "sed -e 's/^title .*/title rescue test/' \
  -e 's/^sort-key .*/sort-key   aa-unoq-rescue-test/' \
  -e 's/^options .*/& panic=10 unoq.rescue_timeout=600/' \
  entries/$M-rescue.conf > entries/$M-rescue-test+1.conf"
sudo bootctl list | grep -B1 -A3 'rescue test'   # it should say (default), tries: 1 left
sudo reboot
```

The stock `default <machine-id>-*` picks the **first** entry in systemd-boot's order that matches it. With one try left and a sort key before the kernel's `debian`, the test entry is that first entry. systemd-boot spends the try before it starts the kernel, renaming the file to `…-rescue-test+0-1.conf`, and an entry with no tries left sorts after every other (`boot_entry_compare` in systemd's `src/boot/boot.c`). So on the boot after, the kernel is first again, whatever happened in between. Nothing names the test entry, so nothing can keep choosing it.

Until the spent entry is removed, LED 2 blinks slow blue ([A new kernel that did not come up](#a-new-kernel-that-did-not-come-up)), which is what it is for.

Then, from the computer, with the cable in the board's USB-C port:

```bash
ssh root@169.254.77.1
```

`ssh` warns that the host key is not the one it knows for that address, or asks about a new one: the rescue system has its own key, made when the entry was installed, and the step printed its fingerprint (`rescue host key fingerprint`) for you to compare. Inside:

```bash
dmesg | grep unoq-rescue     # what the rescue system did, in order
cat /proc/cmdline            # unoq.rescue=1, and no root=
reboot -f                    # back to the ordinary kernel
```

A few minutes later, back on the board as usual:

| What you see | Means |
|---|---|
| `ssh root@169.254.77.1` gave a shell, and `bootctl status` now shows the kernel as *Current Entry* | It works: the rescue entry boots, the cable comes up, SSH answers, and the board comes back by itself. |
| No SSH, and the board came back on its own about ten minutes later | The rescue system booted, but the cable never worked. The likeliest causes are the unknowns it was built with: the USB controller not coming up as a device without the running system's help, or the Type-C controller's driver not loading early enough. Only the MPU's serial console (`/dev/ttyMSM0`) would show its messages. |
| No SSH, and the board did not come back | A hang before the rescue system could time out. Power-cycle it; it boots the ordinary kernel. |

`sudo ls /boot/efi/loader/entries` shows the test entry as `…-rescue-test+0-1.conf` in every case where the rescue system was started. Remove it, which also ends LED 2's slow blue:

```bash
sudo rm /boot/efi/loader/entries/*-rescue-test*.conf
```

Tried on 2026-11-01: SSH answered 5.5 s after power-on, from a Windows host, and the board came back on its kernel by itself.

Why the board has this entry at all, and how it fits with boot counting, MCUboot and the bind guard, is the course chapter [Trial, confirm, roll back](../learn/trial-confirm-roll-back.md).

If you need to do that from inside the rescue system itself, the EFI partition is `mmcblk0p67`: `mkdir -p /mnt && mount -t vfat /dev/mmcblk0p67 /mnt`, then the same two commands in `/mnt/loader`, then `umount /mnt`.

### Two roots (planned)

Issue #169 plans a second root filesystem, `rootfs-b`, so that an upgrade can be tried in one root while the other stays as it was, and the board falls back to it by itself. **The split is not in this release.** What is: `--with-root-slots` ([provisioning.md](provisioning.md)) installs root's copy of `recovery/unoq-root.sh`, and its `plan` is a dry run that only reads:

```bash
sudo bash ~/two-computers-one-board/provision/86-root-slots.sh
sudo /usr/local/lib/unoq/recovery/unoq-root.sh plan
```

It prints:

- **The disk**, found from what `findmnt /` says is mounted, never by name, and today's `efi`, `rootfs` and `userdata` partitions from `sfdisk --dump`, with what `df /` says the root holds. Then `no rootfs-b: nothing to split yet`, or, once there is one, its size and filesystem, and nothing else.
- **The proposed layout.** `rootfs` keeps its start and shrinks to 10 GiB, rounded up to the next 1 MiB boundary; `rootfs-b` takes the rest, up to `userdata`, which does not move. On this board that is `rootfs` at 20973248 sectors, ending at 23007231, and `rootfs-b` (`mmcblk0p70`) from 23007232 for 20969792 sectors. `userdata` ends on the eMMC's last sector, so the second root can only come out of the first.
- **Whether the root fits a slot**: `resize2fs -P`'s estimate of the smallest the filesystem can be, against the smaller of the two slots, since B has to hold all of A. It refuses, and says why, unless that leaves at least 1 GiB: ext4 keeps about 5% of a 10 GiB filesystem for root alone, and a kernel upgrade holds two kernels' modules, two initrds and the downloads at once. On this board, with `/srv/arduino-home` staying on the root: 8.61 GiB of 10.00 GiB, 1.39 GiB of headroom.
- **The EFI partition's budget**: free space against two of the largest kernel-and-initrd pair, for B's kernel in `/<machine-id>-b/` and the next one staged beside it. It refuses if they would not fit.
- **The exact `sfdisk` script** phase 2 would hand to the rescue shell: today's table with `rootfs`'s size changed and `rootfs-b` added, every other line byte for byte, then the `e2fsck`, `resize2fs` and `sfdisk` commands in order. None of it is run.

`unoq-root.sh status` says which root is running, by its UUID, and lists the boot entries by the slot their kernel is in, with their tries. `split`, `init`, `sync`, `stage` and `commit` answer `not in this release; see #169`. The split rewrites the partition table, from the rescue shell with nothing mounted; it is the one planned exception to [never writing it](hardware.md#what-this-project-writes-and-what-it-never-writes), and comes back for its own approval first.
