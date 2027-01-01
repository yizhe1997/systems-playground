#!/usr/bin/env bash
# Turns the AI server off at night once nobody is using it, and back on in the morning.
# Runs on the AI server itself, as root. Setup and BIOS settings: README.md in this folder.
#
#   install   copy this file to /usr/local/sbin and enable the systemd units below
#   status    say whether the server counts as in use right now, and why. Changes nothing
#   check     what the timer runs: power off if the server is not in use
#   trial     power off now and wake up in 5 minutes, to test the hardware clock alarm
#   wake      set the hardware clock alarm for the next WAKE_AT (runs at every shutdown)
#   boot      let the network card wake the server (runs at every boot)
set -euo pipefail

# The server's own clock is UTC, so every time here names its zone.
ZONE=Asia/Kuala_Lumpur
OFF_HOURS=01..06   # checked every 10 minutes in these hours, so the last check is at 06:50
WAKE_AT=08:00
IDLE_MINUTES=30
MODEL_UNITS=(hindsight-qwen4 hindsight-decision)
MAX_LOAD=2         # 15-minute load average. Idle is near 0; one model answering adds about 1

BIN=/usr/local/sbin/ai-server-power
UNITS=${UNITS_DIR:-/etc/systemd/system}
RUN=${RUN_DIR:-/run}
DEV=${DEV_DIR:-/dev}
PROC=${PROC_DIR:-/proc}

# Prints why the server counts as in use, or returns 1 when it doesn't. Anything it can't read counts
# as in use: staying on by mistake costs a few sen, going off by mistake loses work. It doesn't ask
# nvidia-smi, which stops working after a driver update until the next reboot.
in_use() {
  local up load unit log tty blocks
  up=$(cut -d. -f1 "$PROC/uptime") || { echo "can't read the uptime"; return 0; }
  if ((up < IDLE_MINUTES * 60)); then echo "it started less than $IDLE_MINUTES minutes ago"; return 0; fi

  for unit in "${MODEL_UNITS[@]}"; do
    if ! systemctl is-active -q "$unit"; then echo "$unit isn't running, so its use can't be checked"; return 0; fi
    # Both model servers log every request, and nothing while idle. Real work is always a POST. A GET only
    # asks whether the server is up or which models it has, and something does that all night.
    log=$(journalctl -q -u "$unit" --since "-${IDLE_MINUTES}min" -o short-iso | sed '/"GET /d' | tail -n 1) \
      || { echo "can't read the log of $unit"; return 0; }
    if [ -n "$log" ]; then echo "$unit was active: $log"; return 0; fi
  done

  # A terminal's timestamp moves with its output and typing, so a forgotten SSH window doesn't count.
  tty=$(find "$DEV/pts" -name '[0-9]*' -mmin "-$IDLE_MINUTES" -print -quit) \
    || { echo "can't read the open terminals"; return 0; }
  if [ -n "$tty" ]; then echo "a terminal was used ($tty)"; return 0; fi

  blocks=$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager BlockInhibited) \
    || { echo "can't read what blocks a shutdown"; return 0; }
  if [[ $blocks =~ [\":]shutdown[\":] ]]; then echo "something blocks a shutdown, such as a package being installed"; return 0; fi

  load=$(cut -d' ' -f3 "$PROC/loadavg") || { echo "can't read the load"; return 0; }
  if awk -v l="$load" -v m="$MAX_LOAD" 'BEGIN { exit !(l >= m) }'; then echo "the processor is busy (load $load)"; return 0; fi
  return 1
}

next_wake() {
  local at now
  now=$(date +%s)
  at=$(TZ=$ZONE date -d "$WAKE_AT" +%s)
  # An alarm due within 5 minutes could fire before the power is off, and be lost.
  if ((at < now + 300)); then at=$(TZ=$ZONE date -d "tomorrow $WAKE_AT" +%s); fi
  echo "$at"
}

set_alarm() {
  local at
  if [ -f "$RUN/ai-server-power.trial" ]; then at=$(cat "$RUN/ai-server-power.trial"); else at=$(next_wake); fi
  rtcwake -m no -t "$at" >/dev/null
  echo "wakes at $(TZ=$ZONE date -d "@$at" '+%a %d %b %H:%M %Z')"
}

power_off() {
  set_alarm   # set -e: no alarm, no power off
  # in_use has looked for blocks. systemctl's own check would also refuse for any open SSH window.
  systemctl poweroff --check-inhibitors=no
}

check() {
  local why
  if why=$(in_use); then echo "staying on: $why"; return 0; fi
  echo "not used for $IDLE_MINUTES minutes, powering off"
  power_off
}

trial() {
  echo $(($(date +%s) + 300)) >"$RUN/ai-server-power.trial"   # /run is emptied at boot
  power_off || { rm -f "$RUN/ai-server-power.trial"; return 1; }
}

boot() {
  local nic
  nic=$(ip route show default | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')
  ethtool -s "$nic" wol g
  echo "$nic: $(ethtool "$nic" | awk '/^\tWake-on:/ { print "Wake-on " $2 }'), address $(cat "/sys/class/net/$nic/address")"
}

install_units() {
  local tool
  for tool in ethtool rtcwake; do
    command -v "$tool" >/dev/null || { echo "$tool is missing. Install it with apt first." >&2; return 1; }
  done
  install -m 755 "$0" "$BIN"
  # ExecStop runs at every shutdown, so the alarm is also set when the server is turned off by hand.
  cat >"$UNITS/ai-server-power.service" <<EOT
[Unit]
Description=AI server: wake by network, and by clock at $WAKE_AT
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=-$BIN boot
ExecStop=$BIN wake

[Install]
WantedBy=multi-user.target
EOT
  cat >"$UNITS/ai-server-power-check.service" <<EOT
[Unit]
Description=AI server: power off if not in use

[Service]
Type=oneshot
ExecStart=$BIN check
EOT
  cat >"$UNITS/ai-server-power-check.timer" <<EOT
[Unit]
Description=AI server: check at night whether it can power off

[Timer]
OnCalendar=*-*-* $OFF_HOURS:00/10:00 $ZONE
AccuracySec=1s

[Install]
WantedBy=timers.target
EOT
  systemctl daemon-reload
  systemctl enable ai-server-power.service ai-server-power-check.timer
  systemctl restart ai-server-power.service ai-server-power-check.timer
  systemctl list-timers ai-server-power-check.timer --no-pager
  journalctl -u ai-server-power.service -n 5 -o cat --no-pager
}

main() {
  if [ -n "${1:-}" ] && [ -z "${UNITS_DIR:-}" ] && [ "$(id -u)" != 0 ]; then echo "Run it with sudo." >&2; exit 1; fi
  case "${1:-}" in
    install) install_units ;;
    status) if why=$(in_use); then echo "In use: $why"; else echo "Not in use. At night it would power off now."; fi ;;
    check) check ;;
    trial) trial ;;
    wake) set_alarm ;;
    boot) boot ;;
    *) sed -n '2,/^set -/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2 ;;
  esac
}
main "$@"
