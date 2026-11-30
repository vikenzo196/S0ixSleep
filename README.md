<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo/wordmark-dark.svg">
    <img alt="S0ixSleep" src="docs/logo/wordmark-light.svg" width="393">
  </picture>
</h1>

<p align="center">Sleep for Hackintosh laptops whose firmware has no S3.</p>

Most laptops released since about 2020 only support Modern Standby (S0ix): the firmware no longer
implements S3 (suspend to RAM). macOS only knows S3, so on these machines closing the lid or choosing
Sleep resets the laptop, hangs it with a black screen, or never wakes. The usual advice is to disable
sleep altogether (`pmset disablesleep 1`).

S0ixSleep is a [Lilu](https://github.com/acidanthera/Lilu) plugin that lets macOS sleep anyway.

> **Experimental.** Tested on one machine so far (Samsung Galaxy Book3 Ultra, i9-13900H, macOS Tahoe 26.7).
> Reports from other laptops are very welcome.

## How it works

macOS keeps its whole sleep path: apps and drivers are told about sleep and power their devices down,
the other CPU cores are turned off and the firmware's `_PTS` runs. Only the very last step changes.
`acpi_sleep_kernel` ends with a callback that writes `SLP_TYP`/`SLP_EN` to enter S3; S0ixSleep replaces
that callback. Instead of entering S3, the last CPU core:

1. lowers its HWP performance request to the minimum;
2. sleeps in `MWAIT` C10 and wakes every 50 ms on its local APIC timer;
3. each time, checks the ACPI event registers (power button, RTC alarm, and every general purpose event
   the OS armed for wake: lid, embedded controller, ...);
4. on a wake event, puts the CPU state back and returns. XNU then runs its normal resume path, exactly as
   after a sleep attempt that failed, and macOS wakes up.

XNU has already shut the core's local APIC down at that point, so no interrupt would end a deep `MWAIT`.
S0ixSleep enables the APIC for the wait, points its timer (TSC deadline mode) at a vector of a copy of the
kernel's IDT whose gate only acknowledges it, and raises the task priority so that no kernel interrupt can
be delivered; afterwards everything is put back exactly as it was. With the waiting core in C7 the
package can leave its active state. (Fallback `wait 1`: `TPAUSE` C0.2, simpler but the package stays in
PC0.) The I/O ports of the event registers come from the FADT; the embedded controller's ports come from
the ECDT (default `0x62`/`0x66`).

After a wake caused by the user (key, lid, power button), S0ixSleep asks the power manager for a full wake
(`IOPMrootDomain::requestUserActive`), otherwise macOS would stay in a dark wake with the display off.

**This is not real S0ix.** macOS has no driver for the Intel PMC, so the package does not reach the deep
S0ix states that Windows uses (SLP_S0). Devices are powered down by their macOS drivers and the CPU waits at its
lowest level: on the tested laptop the whole machine draws about 0.8 W asleep, about 1 % of the battery per
hour (an 8-hour night took 8 %). Without the PCIe and graphics settings described below it was about 4.9 W.

## Results (Galaxy Book3 Ultra)

| | |
|---|---|
| Wake | lid open, any key, power button; display back in about 2 s |
| Whole machine while asleep (battery gauge) | about 0.8 W: an 8-hour night on battery took 8 % (86 % → 78 %) |
| CPU package while asleep (RAPL) | about 0.2-0.3 W, PC10 87-95 % of the time, with `SLEEP_L12`, `HPET_FIX=1`, `PERIOD=500` and the display engine in DC5 (graphics kext); about 1.5-1.8 W in PC3 without L1.2; 2.9 W with `wait 1` |
| Fans, power LED | off (with the SSDT that tells the EC about Modern Standby) |
| Time to fall asleep | about 17 s, mostly powerd's own dark wake delay |

Two things held the package in PC3 on this machine (see [Package idle states](#package-idle-states)): the display
engine, which only a graphics driver can take to DC5, and the NVMe link, which macOS leaves in plain L1
([PCIe L1.2 in sleep](#pcie-l12-in-sleep)). Taking the Wi-Fi card down during the sleep made no measurable difference.

## Requirements

- OpenCore, [Lilu](https://github.com/acidanthera/Lilu) 1.6.0 or newer.
- Intel CPU. HWP and the RAPL power reading need an Intel CPU; the wait itself is plain ACPI.
- macOS 13 to 26. S0ixSleep checks the code of `acpi_sleep_kernel` before it hooks it; if the check
  fails (`route=3` in the status), nothing is changed and sleep stays disabled.
- An ACPI setup where macOS can already reach sleep: if your machine resets when it sleeps, that is the
  right starting point.
- A graphics driver that survives a wake where the GPU **kept** its power (after S3 it would have lost
  it). This is the main unknown on other machines; see [Graphics](#graphics).

## Installation

The setup assistant does it step by step and shows every change before it makes it:

```
cd S0ixSleep-x.y.z
./scripts/s0ixsleep-setup.sh check           # does S0ixSleep fit this Mac? (changes nothing)
sudo ./scripts/s0ixsleep-setup.sh install    # kext into your OpenCore EFI (after a backup), then the daemon
# reboot
sudo ./scripts/s0ixsleep-setup.sh test       # a first sleep with a 60 s safety timer, explained
```

- `install` finds the EFI partition OpenCore started from, backs up `config.plist` and the whole `EFI/OC`
  folder to `~/S0ixSleep-backup`, copies the kext and adds it to Kernel → Add right after Lilu.
  `--dry-run` shows the changes without writing anything.
- `test` tells what woke the laptop. If an embedded controller event woke it while nobody touched it, it
  offers to add that event to `EC_IGNORE` (see [Spurious wakes](#spurious-wakes-embedded-controller-events)).
- `report` writes a report for an issue to the Desktop, with the serial number removed.
- `uninstall` removes the daemon, the kext and its `config.plist` entry.

The ACPI part ([docs/ACPI.md](docs/ACPI.md)) depends on the laptop and stays manual.

### By hand

1. Add `S0ixSleep.kext` to `EFI/OC/Kexts` and to `config.plist` → Kernel → Add, **after Lilu**.
2. Optional but recommended: the ACPI part, see [docs/ACPI.md](docs/ACPI.md).
3. Reboot, then install the daemon:

   ```
   cd S0ixSleep-x.y.z/scripts
   sudo ./install.sh
   ```

   The daemon `io.github.vikenzo196.s0ixsleep` disables sleep at boot, configures and enables the kext from
   `/usr/local/etc/s0ixsleep.conf`, and **only then** allows sleep. If the kext is missing or cannot be
   enabled, sleep stays disabled, so the machine never falls back to the firmware's broken S3.
   It also sets `hibernatemode 0`, `standby 0` and `autopoweroff 0`.

4. First test, with a 60 s safety timer: set `SAFETY=60` in `/usr/local/etc/s0ixsleep.conf`, run
   `sudo launchctl kickstart -k system/io.github.vikenzo196.s0ixsleep`, then `pmset sleepnow`.
   The laptop should wake by itself after a minute, or earlier when you press a key.

Kill switch: `sudo touch /usr/local/etc/s0ixsleep-off` and reboot. Uninstall: `sudo ./uninstall.sh`.

## Protections (daemon)

macOS cannot see the battery while it sleeps this way (the embedded controller's battery events are not
handled during the wait), and a wake nobody asked for would leave the laptop running in a closed bag. The
daemon therefore watches every wake from s0ix sleep (all settings in `s0ixsleep.conf`):

- **Hourly dark wake** (`SAFETY=3600`): the machine wakes in the dark (display off, about 15-45 s) and goes back
  to sleep, so the checks below also run during a long sleep. With `SAFETY_FULL=10800` the interval is 3 hours
  while the charge is above `SAFETY_FULL_ABOVE` (40 %) or on AC power: fewer dark wakes when there is plenty of
  battery left (at 5 W, 3 hours of sleep take about 23 % of a 66 Wh battery, so the guard still runs well before
  10 %).
- **Short dark wakes** (`DARK_WAKE_SLEEP=10`, off by default): on battery, once the battery guard has checked the
  charge, a dark wake goes back to sleep after 10 s. macOS itself keeps every dark wake about 45 s (powerd holds a
  "Wait for Device enumeration" assertion until its timeout), which is most of the energy a dark wake costs.
  Only when it is still a dark wake (no graphics capability, `battcap=` from kext 0.1.6), the display is off and
  nobody touched the keyboard or trackpad. On the tested machine macOS ignored that sleep request, and its dark wakes
  now end after about 13 s by themselves, so the setting stays off there.
- **Battery guard**: on battery, a clean `shutdown` when the charge is at or below `LOW_BATTERY_SLEEP` (10 %)
  a few seconds after a wake, or `LOW_BATTERY_AWAKE` (4 %) at any time. A drained battery would otherwise
  end in a hard power loss. With `LOW_BATTERY_MV` (off by default) a low charge counts only if the battery voltage is
  below that value too: some ECs report a much too low capacity for a while after a wake, with the voltage of a
  well charged battery.
- **Bag guard** (`BAG_GUARD=60`): after a wake, if nobody touched the keyboard or trackpad and the display is
  off for 60 s, back to sleep. Only on battery: on AC power it leaves the machine to macOS's own AC sleep setting
  (`BAG_GUARD_AC=1` makes it act on AC too). `/var/run/s0ixsleep-keepawake` (removed at reboot) holds it off for
  remote work.
- **EC event replay** (`EC_REPLAY=1`): after a wake, the firmware's `_Qxx` methods of the EC events ignored
  during the sleep run once, so macOS sees battery and AC changes at once.
- Optional `SLEEP_IF_DOWN=en0`: network interfaces down while the lid is closed and no display is on.

## Status and tuning

```
sysctl debug.s0ix.stat
```

| Field | Meaning |
|---|---|
| `route` | 1 = hooked. 2 = symbol not found, 3 = unexpected code (macOS version not supported) |
| `platform` | 1 = FADT read. `pm1`, `gpe0` (port/bytes), `ec` (command/data ports), `ecgpe`: what it found |
| `sleeps`, `reason` | completed sleeps and last wake reason: 1 power button, 2 RTC, 3 safety timer, 4 lid opened (state read from the EC, `LID_EC`), `0x100` + GPE number |
| `ms`, `pkg_mw`, `core_mw` | length of the last sleep, average package and core power during it |
| `mwait`, `timer_irqs`, `core_c7_ms`, `mwait_fail` | 1 = last sleep used `wait 2`; timer wakes; core C7 time; why `wait 2` was not entered (1 APIC mode changed, 2 IDT) |
| `ec_q`, `ec_ign`, `replayed` | last embedded controller events read during sleep (newest first), events ignored, `_Qxx` replayed after the last wake / in total |
| `userwake` | full wakes requested after a user wake |
| `hooks` | wait hooks added by other kexts / calls (see [Graphics](#graphics)) |
| `lid_ec`, `lid` | lid state location in EC RAM (`LID_EC`); its value at sleep entry > last value read / read errors |
| `wake_gpe`, `gpe_sts` | extra wake GPEs (`WAKE_GPE`); GPE0 status at sleep entry > at wake |
| `pc`, `res_ok` | package C-state residency of the last sleep, per mille (PC2,3,6,7,8,9,10) |
| `hpet` | HPET comparator fix on/comparators set/timers (`HPET_FIX`) |
| `idle` | Deep Idle sleeps and their details (only with `SSDT-S0IXIDLE`, see [Deep Idle](#deep-idle-experimental)) |

### Lid that does not always wake the laptop

Opening the lid normally wakes the laptop through an embedded controller event (a `_Qxx` method that notifies
the lid device). Some ECs do not always send it after a long sleep. `LID_EC` makes S0ixSleep read the lid state
from the EC's RAM every 500 ms during the sleep and wake when it changes from closed to open (`reason` 4):

```
LID_EC=83.0      # EC RAM byte 0x83, bit 0, 1 = open (~83.0 if 0 = open)
```

Find it in your DSDT: the field of the EC's `EmbeddedControl` region that the lid's `_Qxx` method copies into
the variable `_LID` returns (on the Samsung Galaxy Book3 it is `LSTE`, `Offset (0x83)`, bit 0). Each read is a
short EC transaction; the measured package power did not change.

### Spurious wakes: embedded controller events

The embedded controller raises one GPE for all its events: battery level, AC adapter, temperature, fans,
as well as the lid and the keyboard. By default every EC event wakes the laptop. If it wakes up by itself,
`reason` is `0x100` + the EC's GPE and `ec_q` shows the event number (the `_Qxx` method in your DSDT).
Look the methods up in your DSDT and list the ones that should not wake in `s0ixsleep.conf`:

```
EC_IGNORE=51,52,53,54     # these events do not wake
# or
EC_WAKE=50,5e,5f          # only these events wake
```

A filtered event is consumed: its `_Qxx` method cannot run during the wait; with `EC_REPLAY=1` (default) it
runs once after the next wake. The kext reads the event only when no keyboard byte is waiting in the 8042,
so key presses always wake.

The settings are also sysctls (`debug.s0ix.ec_ignore`, `debug.s0ix.ec_wake`, `debug.s0ix.safety`,
`debug.s0ix.wait`, `debug.s0ix.period`, `debug.s0ix.gtreset`) and boot arguments (`s0ixecign=51,52`,
`s0ixecwake=5e,5f`).

### Battery reading after a wake

Some embedded controllers report a wrong remaining capacity for a few seconds after a wake (and once about a
minute after boot). The battery driver (SMCBatteryManager) reads the battery once a minute, so a reading taken in
that window can stay on screen for a minute, or until the next wake if the machine went back to sleep. The kext
therefore sends a battery notification (0x80) to the ACPI battery 5, 15, 30 and 60 s after each wake and every
15 s during the first 4 minutes after boot, so the driver reads it again. Dark wakes count too: macOS sends them
neither `WillPowerOn` nor `HasPoweredOn`, only a system capability change, so the re-read also starts on a
capability change that adds capabilities (the ones on the way down to sleep are ignored). `batt=` in the status
shows enabled/batteries found/notifications sent, `battmsg=` how many WillPowerOn/HasPoweredOn/capability change
messages arrived and `battcap=` the last capability change (from, to, flags); `debug.s0ix.batt_refresh=0` or the
boot argument `s0ixbatt=0` turns it off.

Some ECs also keep a wrong reading for many minutes (on the Galaxy Book3 Ultra more than 10, for example 0 mAh with
the voltage of a full battery), and reading again does not help. `LOW_BATTERY_MV` keeps the battery guard from
acting on such a reading, and `acpi/examples/samsung-galaxy-book3/SSDT-BATFIX.dsl` shows a `_BST` filter that
keeps it off the screen.

### PCIe L1.2 in sleep

macOS never enables PCIe L1 PM Substates. A link that stays in plain L1 while its device sleeps in D3hot keeps
the reference clock request asserted, and on a CPU root port that is enough to hold the package in PC3. On the
tested machine the NVMe SSD on the CPU root port 00:06.0 alone kept the package at ~1.5 W in PC3 during sleep;
with `SLEEP_L12=00:06.0` the package sleeps at ~0.3 W, 87% of the time in PC10. The kext enables PCI-PM L1.2 on the
listed root ports and their devices inside the wait, with the timing values Linux computes (T_POWER_ON and
Common_Mode_Restore_Time of the slower end, LTR_L1.2_THRESHOLD), only if the device is in D3hot, and restores the
registers before the wake hooks. `l12=` in the status shows links/applied/skipped. The board must route CLKREQ#
for the slot; if a sleep with it does not wake, remove the setting. With `AWAKE_L12=1` the same links also use ASPM L1.2 while
the machine is awake (`l12_awake=` in the status); the kext programs them again after each wake if needed.

### HPET comparators

AppleHPET programs HPET timers 0-3 with comparator 0 and leaves the HPET halted with its counter at 0. That standing
match keeps a PCH low power mode requirement unmet (LPM "VNN misc" bit 19), which kept SLP_S0 at 0 on Tiger Lake and
Alder Lake-P machines (found by S0ixStandby, see [Credits](#credits)). With `HPET_FIX=1` in `s0ixsleep.conf` (or
`sudo sysctl debug.s0ix.hpet_fix=1`) S0ixSleep puts the comparators of a halted HPET back to all ones, their reset
value, at boot and before each sleep. On the Galaxy Book3 Ultra it clears that requirement; SLP_S0 is still not reached
there, because something else keeps the PMC from starting its S0ix entry.

### Package idle states

`pc=` in the status is the share of the last sleep (per mille) the package spent in PC2, PC3, PC6, PC7,
PC8, PC9 and PC10; `core_c7_ms` is the time the waiting core spent in C7. If the package stops at PC2/PC3,
something outside the CPU cores keeps it awake. On the tested machine it was the display engine (its pipe and
eDP link stay on unless the graphics driver uses the display's DC5/DC6 states) and the NVMe link without L1.2. With
`sudo sysctl debug.s0ix.pmc_diag=1` S0ixSleep also snapshots the PCH power management controller around each sleep
(latency tolerance of every PCH device and of the whole platform, power-gated blocks, SLP_S0 conditions, low power
mode status) and `sudo sysctl debug.s0ix.pci_diag=1` the power and link state of every PCI function inside the wait.
`python3 tools/pmc_decode.py` decodes `sysctl debug.s0ix.pmc` (Intel 300 to 700 series PCH layout). On PCHs with
S0ix substates (Tiger Lake layout: Tiger Lake, Alder Lake-P/N, Raptor Lake-P) it also reads the substate requirements
from the firmware, as Linux does (`_DSM` of the Intel Power Engine device), and lists the conditions that kept the
chipset out of each enabled substate at the first C10 entry of the last sleep. `psys_mw` in the status is the
platform energy counter over the wait; on some boards it covers only part of the platform.

### Graphics

After this kind of sleep the GPU kept its power and its state, while macOS graphics drivers expect the
cold GPU of an S3 resume. On the tested machine (Iris Xe with a patched framebuffer) the graphics kext
needed changes to wake cleanly. Things to try if the display does not come back:

- Graphics kexts can follow S0ixSleep: it publishes the `S0ixSleep` resource (an `OSData` holding the address
  of a small shared structure: enabled, "sleeping" from `kIOMessageSystemWillSleep` to
  `kIOMessageSystemHasPoweredOn`, sleep counter, last wake reason), see `S0ixSleep/kern_s0ix.hpp`.
- From version 2 the structure has `addHook()`: a kext adds a function that S0ixSleep calls inside the sleep,
  on the waiting CPU with interrupts off, once when entering the wait and once when leaving it. Register
  writes only (no locks, allocations or IOKit calls). The WhateverXe fork uses it to reset the GT (render
  engine) on the way out, as a power cycle would have.
- `GT_RESET=1` (Intel Gen12, Tiger Lake and newer): the same reset done by S0ixSleep itself, for graphics
  kexts that do not use the hook.

### Deep Idle (experimental)

Real Macs with an S0 sleep define `\_SB.LPS0` and `\_GPE.LXEN`; with both, macOS sleeps with sleep type 7 (Deep Idle,
XNU's `acpi_idle_kernel`) instead of its S3 path. `acpi/SSDT-S0IXIDLE.dsl` defines them for Darwin. Compile it with
`iasl` and add the `.aml` to ACPI → Add. S0ixSleep then works through platform actions around XNU's halt (service
`S0ixSleepIdle`): by default its own wait runs there (`debug.s0ix.idle_wait=1`), with the same L1.2, HPET, EC filter,
lid and safety timer as the S3 route. `idle_wait=0` leaves the halt to XNU, `2` is an interrupt-driven MWAIT C10.
`IOPMDeepIdleSupported` in `ioreg -rd1 -c IOPMrootDomain` shows whether macOS took it.

On the tested machine it works in short test sleeps, with PC10 up to 99.9 % (all cores in C10), but it did not reach
SLP_S0 either, so the S3 route stays the default there. Without the SSDT nothing changes.

## Measuring

`sudo tools/sleep-power.sh 1800` puts the machine to sleep for 30 minutes (lid open, on battery), wakes it
with the safety timer and prints the whole-machine sleep power. Battery gauges that move in 1 % steps are
read at the moment of a step before and after the sleep; the awake part in between is integrated from the
sampled current (about ±0.25 W for 30 minutes). Compare settings with runs of the same length.

## Building

```
git clone https://github.com/acidanthera/MacKernelSDK
# Lilu headers: Lilu.kext from a Lilu DEBUG or RELEASE zip, in the repository root
python3 tools/build.py --release --output build/RELEASE
```

## Boot arguments

| | |
|---|---|
| `-s0ixoff` | do not load |
| `-s0ixdbg` | debug log (DEBUG build) |
| `s0ixecign=`, `s0ixecwake=` | EC event lists at boot |
| `s0ixbatt=0` | no battery re-read after wake and boot |
| `-s0ixdebug` | register access tools for experiments (`debug.s0ix.cfgw`, `cfgr`, `mmio`, `pit`, `ish`); they give root raw access to physical memory, so they exist only with this argument |

## Credits

- [Lilu](https://github.com/acidanthera/Lilu) and [MacKernelSDK](https://github.com/acidanthera/MacKernelSDK) by acidanthera.
- The Linux kernel's s2idle and LPS0 code (`drivers/acpi/x86/s2idle.c`) and i915 documentation, for how
  Modern Standby firmware expects to be driven.
- [S0ixStandby](https://github.com/labrouss/S0ixStandby) by labrouss and contributors. The HPET comparator fix
  was found independently on the Galaxy Book3 Ultra, but S0ixStandby published it first
  ([#11](https://github.com/labrouss/S0ixStandby/pull/11), brandonedley). The optional Deep Idle mode
  (`acpi/SSDT-S0IXIDLE`, platform actions around XNU's halt) follows S0ixStandby's Deep Idle design and its
  `SSDT-DEEPIDLE`.

## License

BSD 3-Clause, see [LICENSE](LICENSE).
