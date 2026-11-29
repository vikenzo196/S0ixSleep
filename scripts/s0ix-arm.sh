#!/bin/bash
# s0ix-arm: enables S0ixSleep and only then lets macOS sleep.
# Runs as the LaunchDaemon io.github.vikenzo196.s0ixsleep (root). On firmware without a working S3, a sleep
# that is not handled by S0ixSleep resets or hangs the machine, so:
#  - at boot sleep is disabled at once (pmset disablesleep 1);
#  - the kext is configured from /usr/local/etc/s0ixsleep.conf and enabled (sysctl debug.s0ix.enable=1);
#  - sleep is allowed (disablesleep 0) only once the kext reports it is enabled;
#  - every minute this is checked again; at shutdown (SIGTERM) sleep is disabled again.
# While running it also watches the wakes from s0ix sleep (debug.s0ix.stat sleeps=):
#  - battery guard: on battery, a clean shutdown when the charge is at or below LOW_BATTERY_SLEEP % a few
#    seconds after a wake (SAFETY in s0ixsleep.conf wakes the machine in the dark periodically for this, or
#    SAFETY_FULL while the charge is above SAFETY_FULL_ABOVE % or on AC power), or at or below
#    LOW_BATTERY_AWAKE % at any time;
#  - short dark wakes: on battery, once the battery is checked, a dark wake goes back to sleep after
#    DARK_WAKE_SLEEP seconds instead of the ~45 s macOS keeps it awake;
#  - bag guard: after a wake, if nobody touched the keyboard or trackpad and the display is off for
#    BAG_GUARD seconds, back to sleep (a wake nobody asked for must not keep the laptop running in a bag);
#    on battery only, unless BAG_GUARD_AC=1;
#  - network off while asleep: the interfaces in SLEEP_IF_DOWN go down while the lid is closed and no display
#    is on (so not in clamshell mode with an external monitor), and come back when the lid opens or a display
#    turns on. Off by default: on the tested machine (itlwm) it made no measurable difference.
# Kill switch: create /usr/local/etc/s0ixsleep-off and reboot (sleep stays disabled).
export PATH=/usr/sbin:/usr/bin:/bin:/sbin
CONF=/usr/local/etc/s0ixsleep.conf
LOG=/var/log/s0ixsleep.log
log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
safe() { pmset -a disablesleep 1; log "$1: sleep disabled"; }
idle() { while :; do sleep 3600 & wait $!; done; }
trap 'safe "shutdown"; [ "${net_down:-0}" = 1 ] && for i in $SLEEP_IF_DOWN; do if_set "$i" up; done; exit 0' TERM INT

pmset -a disablesleep 1
log "start"
if [ -f /usr/local/etc/s0ixsleep-off ]; then log "s0ixsleep-off present, not enabling"; idle; fi
for i in $(seq 1 120); do sysctl -n debug.s0ix.stat 2>/dev/null | grep -q "^route=1 " && break; sleep 1; done
if ! sysctl -n debug.s0ix.stat 2>/dev/null | grep -q "^route=1 "; then
  log "S0ixSleep not loaded or its route failed ($(sysctl -n debug.s0ix.stat 2>/dev/null | cut -d' ' -f1)): sleep stays disabled"
  idle
fi

# Configuration: KEY=value lines, see s0ixsleep.conf.
WAIT=2; PERIOD=50; SAFETY=3600; GT_RESET=0; EC_IGNORE=; EC_WAKE=; EC_REPLAY=1; WAKE_GPE=; LID_EC=
LOW_BATTERY_SLEEP=10; LOW_BATTERY_AWAKE=4; LOW_BATTERY_MV=0; BAG_GUARD=60; BAG_GUARD_AC=0; SLEEP_IF_DOWN=; SLEEP_L12=; AWAKE_L12=0
SAFETY_FULL=0; SAFETY_FULL_ABOVE=40; DARK_WAKE_SLEEP=0; HPET_FIX=0
[ -f "$CONF" ] && . "$CONF"
sysctl -w debug.s0ix.period="$PERIOD" >/dev/null
if ! sysctl -w debug.s0ix.wait="$WAIT" >/dev/null 2>&1; then
  log "wait $WAIT refused (CPU or APIC not suitable), using wait 1"
  sysctl -w debug.s0ix.wait=1 >/dev/null
fi
sysctl -w debug.s0ix.safety="$SAFETY" >/dev/null
sysctl -w debug.s0ix.gtreset="$GT_RESET" >/dev/null
sysctl -w debug.s0ix.ec_replay="$EC_REPLAY" >/dev/null 2>&1
[ -n "$EC_IGNORE" ] && sysctl -w debug.s0ix.ec_ignore="$EC_IGNORE" >/dev/null
[ -n "$EC_WAKE" ] && sysctl -w debug.s0ix.ec_wake="$EC_WAKE" >/dev/null
[ -n "$WAKE_GPE" ] && sysctl -w debug.s0ix.wake_gpe="$WAKE_GPE" >/dev/null 2>&1
[ -n "$LID_EC" ] && sysctl -w debug.s0ix.lid_ec="$LID_EC" >/dev/null 2>&1
if [ -n "$SLEEP_L12" ]; then
  if sysctl -w debug.s0ix.l12="$SLEEP_L12" >/dev/null 2>&1; then log "PCI-PM L1.2 in sleep on $SLEEP_L12"
  else log "SLEEP_L12=$SLEEP_L12 refused (no such root port, no device behind it, or no L1.2 support on both ends)"; fi
fi
if [ "$HPET_FIX" = 1 ]; then
  if sysctl -w debug.s0ix.hpet_fix=1 >/dev/null 2>&1; then log "HPET comparators of the halted HPET set to all ones"
  else log "HPET_FIX refused (no Intel HPET, or kext older than 0.1.7)"; fi
fi
if [ "$AWAKE_L12" = 1 ] && [ -n "$SLEEP_L12" ]; then
  if sysctl -w debug.s0ix.l12_awake=1 >/dev/null 2>&1; then log "ASPM L1.2 also while awake on $SLEEP_L12"
  else log "AWAKE_L12 refused"; fi
fi

# Hibernation and standby would take another path to S3/S4.
pmset -a hibernatemode 0 standby 0 autopoweroff 0 >/dev/null 2>&1

if sysctl -w debug.s0ix.enable=1 >/dev/null 2>&1 && [ "$(sysctl -n debug.s0ix.enable)" = 1 ]; then
  pmset -a disablesleep 0
  log "enabled (wait $(sysctl -n debug.s0ix.wait)), sleep allowed: $(sysctl -n debug.s0ix.stat | cut -d' ' -f1-12)"
else
  log "enable failed (no FADT event blocks?): sleep stays disabled: $(sysctl -n debug.s0ix.stat 2>/dev/null | cut -d' ' -f1-8)"
  idle
fi
stat() { sysctl -n debug.s0ix.stat 2>/dev/null; }
field() { stat | tr ' ' '\n' | sed -n "s/^$1=//p"; }
# "<percent> <BAT|AC>"
battery() {
  local b; b=$(pmset -g batt 2>/dev/null)
  printf '%s %s\n' "$(printf '%s' "$b" | grep -oE '[0-9]+%' | head -1 | tr -d '%')" \
    "$(printf '%s' "$b" | grep -q "'Battery Power'" && echo BAT || echo AC)"
}
# Raw battery data, for the log: remaining/full mAh, mV, mA, time of macOS's last battery update.
battery_raw() {
  local c m v a u
  read -r c m v a u <<< "$(ioreg -rn AppleSmartBattery 2>/dev/null | awk '
    $1 == "\"AppleRawCurrentCapacity\"" {c = $3} $1 == "\"AppleRawMaxCapacity\"" {m = $3}
    $1 == "\"Voltage\"" {v = $3} $1 == "\"InstantAmperage\"" {a = $3} $1 == "\"UpdateTime\"" {u = $3}
    END {print c, m, v, a, u}')"
  printf '%s/%s mAh, %s mV, %s mA, updated %ss ago' "$c" "$m" "$v" "$((a))" "$(( $(date +%s) - ${u:-0} ))"
}
# The charge read right after a wake or at boot is sometimes wrong for a while (the EC reports a wrong remaining
# capacity, and macOS rereads the battery only once a minute). A low reading must therefore be confirmed:
# awake, by a second reading 70 s later (after macOS's next update); after a sleep, by the next dark wake, which
# is brought forward to 10 minutes.
low_suspect=0
# Dark wake interval: SAFETY s, SAFETY_FULL s (if longer) while the charge is above SAFETY_FULL_ABOVE % or on AC power,
# 600 s while a low reading waits for confirmation. Set again every minute and after each wake, but a value someone
# else wrote (a test or tools/sleep-power.sh) is left alone. $1 forces a value.
safety_set=$SAFETY
set_safety() {
  local want=${1:-} pct src cur
  if [ -z "$want" ]; then
    want=$SAFETY
    if [ "$low_suspect" = 1 ]; then want=600
    elif [ "$SAFETY" -gt 0 ] 2>/dev/null && [ "$SAFETY_FULL" -gt "$SAFETY" ] 2>/dev/null; then
      read -r pct src <<< "$(battery)"
      if [ "$src" = AC ] || { [ -n "$pct" ] && [ "$pct" -gt "$SAFETY_FULL_ABOVE" ]; }; then want=$SAFETY_FULL; fi
    fi
  fi
  cur=$(sysctl -n debug.s0ix.safety 2>/dev/null)
  if [ "$want" = "$cur" ]; then safety_set=$want; return; fi
  [ -z "${1:-}" ] && [ "$cur" != "$safety_set" ] && return
  sysctl -w debug.s0ix.safety="$want" >/dev/null && safety_set=$want && log "dark wake every $want s (battery $(battery))"
}
# Battery voltage in mV (0 if unknown).
battery_mv() { ioreg -rn AppleSmartBattery 2>/dev/null | awk '$1 == "\"Voltage\"" {print $3; f = 1; exit} END {if (!f) print 0}'; }
# A low charge is believed only if the voltage is low too (LOW_BATTERY_MV, 0 = off): the EC's wrong readings come with
# the voltage of a well charged battery, and under load the voltage only drops, so a real low charge is never ignored.
low_but_high_voltage() {   # $1 charge, $2 label
  local mv; [ "$LOW_BATTERY_MV" -gt 0 ] 2>/dev/null || return 1
  mv=$(battery_mv); [ "${mv:-0}" -ge "$LOW_BATTERY_MV" ] || return 1
  log "battery $1% ($2) but $mv mV >= LOW_BATTERY_MV $LOW_BATTERY_MV ($(battery_raw)): wrong reading, ignored"
}
check_battery() {   # $1 threshold, $2 label
  local pct src; read -r pct src <<< "$(battery)"
  if [ "$src" = BAT ] && [ -n "$pct" ] && [ "$pct" -le "$1" ] && low_but_high_voltage "$pct" "$2"; then pct=$(( $1 + 1 )); fi
  if [ "$src" != BAT ] || [ -z "$pct" ] || [ "$pct" -gt "$1" ]; then
    if [ "$low_suspect" = 1 ]; then
      low_suspect=0
      if [ "$src" = BAT ]; then log "battery now $pct% ($(battery_raw)): the low reading was wrong"
      else log "on AC power ($pct%): low-battery check cancelled"; fi
      set_safety
    fi
    return
  fi
  if [ "$2" = awake ]; then
    log "battery $pct% <= $1% (awake, $(battery_raw)): reading again in 70 s"
    sleep 70
    read -r pct src <<< "$(battery)"
    if [ "$src" = BAT ] && [ -n "$pct" ] && [ "$pct" -le "$1" ] && ! low_but_high_voltage "$pct" "awake, again"; then
      log "battery $pct% <= $1% again ($(battery_raw)): clean shutdown"
      shutdown -h now; idle
    fi
    log "battery now $pct% ($src, $(battery_raw)): the low reading was wrong, no shutdown"
  elif [ "$low_suspect" = 1 ]; then
    log "battery $pct% <= $1% ($2) again ($(battery_raw)): clean shutdown"
    shutdown -h now; idle
  else
    low_suspect=1; set_safety 600
    log "battery $pct% <= $1% ($2, $(battery_raw)): to be confirmed at the next dark wake, in 10 min"
  fi
}
hid_idle() { ioreg -c IOHIDSystem -d 4 -r -k HIDIdleTime 2>/dev/null | awk '/HIDIdleTime/ {print int($NF / 1000000000); exit}'; }
# The last system capability change (kext 0.1.6+, battcap=FFTTXX) went to CPU without graphics: a dark wake.
dark_wake() {
  local c; c=$(field battcap)
  [ ${#c} = 6 ] && [ $(( 0x${c:2:2} & 3 )) = 1 ]
}
display_on() { pmset -g powerstate IODisplayWrangler 2>/dev/null | awk '$1 == "IODisplayWrangler" {exit !($2 >= 4)}'; }
# Lid closed and the lid makes the machine sleep (macOS sets AppleClamshellCausesSleep No with an external display).
lid_closed() {
  ioreg -rc IOPMrootDomain -d1 2>/dev/null | awk -F'= ' '/"AppleClamshellState"/ {c = ($2 == "Yes")} /"AppleClamshellCausesSleep"/ {s = ($2 == "Yes")} END {exit !(c && s)}'
}
# Native Wi-Fi through networksetup, anything else (itlwm, Ethernet) through ifconfig.
if_set() {   # $1 interface, $2 up|down
  if networksetup -listallhardwareports 2>/dev/null |
     awk -v d="$1" '/^Hardware Port:/ {p = $0} $0 == "Device: " d {f = (p ~ /Wi-Fi|AirPort/)} END {exit !f}'; then
    networksetup -setairportpower "$1" "$([ "$2" = up ] && echo on || echo off)"
  else
    ifconfig "$1" "$2"
  fi
}
net_down=0

log "battery at start: $(battery | cut -d" " -f1)% ($(battery_raw))"
set_safety
last=$(field sleeps); woke=0; checked=1; guard=0; dark=0; n=0
while :; do
  sleep 2 & wait $!
  n=$((n + 1))
  if [ $((n % 30)) = 0 ]; then
    if [ "$(sysctl -n debug.s0ix.enable 2>/dev/null)" != 1 ]; then safe "S0ixSleep disabled"; idle; fi
    check_battery "$LOW_BATTERY_AWAKE" awake
    set_safety
  fi
  if [ -n "$SLEEP_IF_DOWN" ]; then
    if [ "$net_down" = 0 ] && lid_closed && ! display_on; then
      for i in $SLEEP_IF_DOWN; do if_set "$i" down; done; net_down=1; log "lid closed, display off: $SLEEP_IF_DOWN down"
    elif [ "$net_down" = 1 ] && { ! lid_closed || display_on; }; then
      for i in $SLEEP_IF_DOWN; do if_set "$i" up; done; net_down=0; log "lid open or display on: $SLEEP_IF_DOWN up"
    fi
  fi
  s=$(field sleeps)
  if [ -n "$s" ] && [ "$s" != "$last" ]; then
    last=$s; woke=$(date +%s); checked=0; guard=1; dark=0
    [ "$DARK_WAKE_SLEEP" -gt 0 ] 2>/dev/null && dark=1
    log "wake $s: reason $(field reason), $(field ms) ms, package $(field pkg_mw) mW, platform $(field psys_mw) mW, EC $(field ec_q), replayed $(field replayed); battery $(battery | cut -d" " -f1)% ($(battery_raw))"
  fi
  [ "$woke" = 0 ] && continue
  since=$(( $(date +%s) - woke ))
  if [ "$checked" = 0 ] && [ "$since" -ge 5 ]; then checked=1; check_battery "$LOW_BATTERY_SLEEP" "after sleep"; set_safety; fi
  # Short dark wake: battery checked, still a dark wake (no graphics), display off, no input since the wake, on
  # battery: back to sleep. macOS itself would keep the machine awake ~45 s (powerd's device enumeration wait).
  if [ "$dark" = 1 ] && [ "$checked" = 1 ] && [ "$since" -ge "$DARK_WAKE_SLEEP" ]; then
    dark=0
    if dark_wake && ! display_on && [ "$(battery | cut -d' ' -f2)" = BAT ]; then
      idle_s=$(hid_idle)
      if [ -z "$idle_s" ] || [ "$idle_s" -ge "$since" ]; then
        log "dark wake: battery checked, back to sleep after $since s"
        pmset sleepnow >/dev/null
      fi
    fi
  fi
  # /var/run/s0ixsleep-keepawake (removed at reboot) holds the bag guard off, e.g. for remote or scripted work.
  if [ "$guard" = 1 ] && [ "$BAG_GUARD" -gt 0 ] 2>/dev/null && [ ! -e /var/run/s0ixsleep-keepawake ]; then
    idle_s=$(hid_idle)
    # Input in the first 10 s belongs to the wake itself (key, lid, or the event that woke it).
    if [ -n "$idle_s" ] && [ "$since" -ge 10 ] && [ "$idle_s" -lt $((since - 10)) ]; then guard=0   # in use
    elif [ "$since" -ge "$BAG_GUARD" ] && ! display_on; then
      guard=0
      # On AC power (a laptop on a charger is rarely in a bag) the guard leaves the machine to macOS's own AC sleep
      # setting, unless BAG_GUARD_AC=1.
      if [ "$BAG_GUARD_AC" != 1 ] && [ "$(battery | cut -d' ' -f2)" = AC ]; then
        log "bag guard: no input for $since s since the wake, but on AC power: left to macOS"
      else
        log "bag guard: no input for $since s since the wake, display off: back to sleep"
        pmset sleepnow >/dev/null
      fi
    fi
  fi
done
