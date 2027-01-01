#!/usr/bin/env bats
# Tests for self-host/infra/ai-server-power. Every command that could touch the machine is a stub, and
# "systemctl poweroff" only writes to a log, so nothing here can turn a computer off.

setup() {
  SCRIPT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../../self-host/infra/ai-server-power" && pwd)/ai-server-power.sh"
  T="$BATS_TEST_TMPDIR"
  export CALLS="$T/calls" UNITS_DIR="$T/units" RUN_DIR="$T/run" DEV_DIR="$T/dev" PROC_DIR="$T/proc"
  mkdir -p "$T/bin" "$UNITS_DIR" "$RUN_DIR" "$DEV_DIR/pts" "$PROC_DIR"
  : >"$CALLS"
  export PATH="$T/bin:$PATH"

  # An idle server: up for a day, no load, no log lines, one SSH window untouched for hours.
  echo "86400.00 1.00" >"$PROC_DIR/uptime"
  echo "0.00 0.01 0.05 1/900 1234" >"$PROC_DIR/loadavg"
  touch -d '3 hours ago' "$DEV_DIR/pts/0"
  stub journalctl ''
  stub busctl 'echo "s \"handle-lid-switch\""'
  stub systemctl ''
  stub rtcwake ''
}

stub() { printf '#!/usr/bin/env bash\necho "%s $*" >>"$CALLS"\n%s\n' "$1" "$2" >"$T/bin/$1"; chmod +x "$T/bin/$1"; }
powered_off() { grep -q '^systemctl poweroff' "$CALLS"; }
stays_on() { run bash "$SCRIPT" check; echo "$output"; [ "$status" -eq 0 ]; [[ "$output" == *"staying on: $1"* ]]; ! powered_off; }

@test "idle: sets the alarm, then powers off" {
  run bash "$SCRIPT" check
  [ "$status" -eq 0 ]
  powered_off
  [ "$(grep -nm1 '^rtcwake' "$CALLS" | cut -d: -f1)" -lt "$(grep -nm1 '^systemctl poweroff' "$CALLS" | cut -d: -f1)" ]
}

@test "stays on while a model answers requests" {
  stub journalctl 'case "$*" in *hindsight-decision*) echo "a request" ;; esac'
  stays_on "hindsight-decision was active"
}

# The decision model's log while something asks for its model list every 10 minutes.
MODEL_LIST='2026-12-31T22:41:55+00:00 ubuntu sh[2719]: INFO:     192.0.2.1:50942 - "GET /v1/models HTTP/1.1" 200 OK'
REQUEST='2026-12-31T22:35:10+00:00 ubuntu sh[2719]: INFO:     192.0.2.1:50952 - "POST /v1/systemone HTTP/1.1" 200 OK'

@test "powers off when a model was only asked for its model list" {
  stub journalctl "echo '$MODEL_LIST'; echo '$MODEL_LIST'"
  run bash "$SCRIPT" check
  [ "$status" -eq 0 ]
  powered_off
}

@test "stays on when a request came before the last model list" {
  stub journalctl "echo '$REQUEST'; echo '$MODEL_LIST'"
  stays_on "hindsight-qwen4 was active: $REQUEST"
}

@test "stays on when a model service is stopped" {
  stub systemctl '[ "$1" != is-active ]'
  stays_on "hindsight-qwen4 isn't running"
}

@test "stays on when the log can't be read" { stub journalctl 'exit 1'; stays_on "can't read the log"; }
@test "stays on just after a start" { echo "600.00 1.00" >"$PROC_DIR/uptime"; stays_on "it started"; }
@test "stays on while a terminal is used" { touch "$DEV_DIR/pts/1"; stays_on "a terminal was used"; }
@test "stays on while the processor is busy" { echo "9 9 12.50 1/900 1" >"$PROC_DIR/loadavg"; stays_on "the processor is busy"; }
@test "stays on while a package is being installed" { stub busctl 'echo "s \"shutdown:sleep\""'; stays_on "something blocks a shutdown"; }

@test "doesn't power off without an alarm" {
  stub rtcwake 'exit 1'
  run bash "$SCRIPT" check
  [ "$status" -ne 0 ]
  ! powered_off
}

@test "status changes nothing" {
  run bash "$SCRIPT" status
  [[ "$output" == "Not in use."* ]]
  run grep -E '^(rtcwake|systemctl poweroff)' "$CALLS"
  [ "$status" -eq 1 ]
}

# Pins date to a moment (UTC): "08:00" and "tomorrow 08:00" are then counted from that day in the
# caller's time zone. The alarm must be the next 08:00 in Malaysia, which is 00:00 UTC.
wakes_from() {
  local real; real=$(command -v date)
  export NOW; NOW=$(TZ=UTC "$real" -d "$1" +%s)
  cat >"$T/bin/date" <<EOT
#!/usr/bin/env bash
if [ "\$1" = +%s ]; then echo "$NOW"; exit; fi
case "\$2" in @*) exec $real "\$@" ;; esac
exec $real -d "\$($real -d "@$NOW" +%F) \$2" "\$3"
EOT
  chmod +x "$T/bin/date"
  run bash "$SCRIPT" wake
  [ "$status" -eq 0 ]
  local at; at=$(sed -n 's/^rtcwake -m no -t //p' "$CALLS")
  [ "$(TZ=UTC "$real" -d "@$at" '+%F %T')" = "$2" ]
}

@test "the alarm is the next 08:00 in Malaysia" {
  wakes_from "2026-12-31 18:10:00" "2027-01-01 00:00:00"   # 02:10 on 1 January there
}

@test "minutes before 08:00: skips to the next day" {
  wakes_from "2026-12-31 23:57:00" "2027-01-02 00:00:00"
}

@test "turned off by hand in the evening: wakes the next morning" {
  wakes_from "2027-01-01 10:00:00" "2027-01-02 00:00:00"   # 18:00 there
}

@test "trial wakes in 5 minutes, also when the shutdown sets the alarm again" {
  run bash "$SCRIPT" trial
  powered_off
  run bash "$SCRIPT" wake
  local now; now=$(date +%s)
  [ "$(grep -c '^rtcwake' "$CALLS")" -eq 2 ]
  while read -r at; do ((at > now + 280 && at <= now + 300)); done < <(sed -n 's/^rtcwake -m no -t //p' "$CALLS")
}
