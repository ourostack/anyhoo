#!/usr/bin/env bash
# Create and boot a simulator, and print its UDID once it is really booted.
# `simctl bootstatus -b` can exit 0 on a device whose first boot failed ("Data Migration Failed",
# or a runtime that won't mount), and the install then dies minutes later (#57). So check the
# device's state. On some hosts the failure repeats on every new device even after restarting
# CoreSimulatorService (#57, runs 42437958662 and 42439381768), so the attempts escalate:
#   1. a plain create and boot;
#   2. the same device booted a second time (the migration has run once), then a fresh one;
#   3. `xcodebuild -runFirstLaunch` and a service restart, then a fresh device.
# On every failure the device's migration lines go to the log, so the next failure names its cause.
# Before those, a warm device restored from the Actions cache, when the job has one ($BOOT_SIM_WARM_SET; see try_warm).
# Usage: boot-sim.sh <name> <device type id> <runtime id>
set -uo pipefail
name="$1" type="$2" runtime="$3"
# Limits, in whole seconds; the offline test (scripts/test-ci-simulator.sh) shortens them. An override that is empty
# means the default; a fraction is rounded down; anything else is refused.
limit() {
  local v="${1:-$2}"; v="${v%%.*}"
  [[ $v =~ ^[0-9]+$ ]] || { echo "boot-sim.sh: a limit must be a number of seconds, not '$1'" >&2; exit 2; }
  echo "$v"
}
BOOTSTATUS_LIMIT="$(limit "${BOOT_SIM_BOOTSTATUS_LIMIT:-}" 420)" || exit 2
RECHECK_LIMIT="$(limit "${BOOT_SIM_RECHECK_LIMIT:-}" 90)" || exit 2
LIST_LIMIT="$(limit "${BOOT_SIM_LIST_LIMIT:-}" 60)" || exit 2
# bootstatus is asked in slices of this many seconds, within BOOTSTATUS_LIMIT in all: one call can miss the end of the
# boot and wait out its whole limit while the device is ready (gatefold#227: 7 of 41 boots over 300 s on 2026-11-11 hung 420 s, and
# a second bootstatus then finished at once), so a missed end now costs one slice, not 420 s.
SLICE_LIMIT="$(limit "${BOOT_SIM_BOOTSTATUS_SLICE:-}" 60)" || exit 2
# A device still not listed Booted this long after its boot was asked for is given up on then, not at BOOTSTATUS_LIMIT.
NOBOOT_LIMIT="$(limit "${BOOT_SIM_NOBOOT_LIMIT:-}" 180)" || exit 2
# After a clean bootstatus the listing only confirms (a listing that doesn't answer leaves it standing), so it gets a
# short bound: 14 of those 41 boots spent 60 s on one that didn't answer.
CONFIRM_LIMIT="$(limit "${BOOT_SIM_CONFIRM_LIMIT:-}" 15)" || exit 2
# Sets NOW, in whole seconds: $SECONDS, or the number in $BOOT_SIM_CLOCK, a file the offline test moves on only while a
# command hangs, so a busy Mac can't use up a limit there (anyhoo#1506).
now() {
  if [[ -n ${BOOT_SIM_CLOCK:-} ]]; then read -r NOW < "$BOOT_SIM_CLOCK"; else NOW=$SECONDS; fi
}
# within <seconds> <command...>: the command's own exit code, or 124 if it ran out of time; then it is killed (TERM,
# then KILL 5 s later) and this logs "hung". (A command that exits 124 by itself reads as a hang too; simctl does
# not.) The limit is measured on the clock (`now`), not by counting polls, which run slow on a busy runner.
# This shell watches the command itself, every 0.2 s, so no watchdog
# process exists to race or outlive it: a watchdog subshell could be stopped between forking its sleep and noting its
# PID, and the orphaned sleep then held `$(... 2>&1)` open for the whole limit (#74 review). The command writes to
# files, not to the caller's pipe, and they are copied out when it ends or is killed: a child of the command that
# outlives the kill would otherwise hold that pipe open, and the caller's `$(...)` waited on it (gatefold#227: 60 s
# slices took 79 and 96 s, and a listing bounded at 60 s held the boot about 140 s more, in probe 43007631651). No
# pkill, so it runs the same on macOS's /bin/bash 3.2 and on Linux's bash 5 (the job `CI scripts, offline`).
WITHIN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/boot-sim.XXXXXX")" || exit 2
trap 'rm -rf "$WITHIN_DIR"' EXIT
trap 'exit 143' TERM
within() {
  local secs="$1"; shift
  # Fresh files per call (mktemp, not a counter: most calls run in a `$(...)` subshell, where a counter never moves),
  # so a child an earlier, killed call left behind can't write into this call's output.
  local out err code
  out="$(mktemp "$WITHIN_DIR/out.XXXXXX")" && err="$(mktemp "$WITHIN_DIR/err.XXXXXX")" || return 125
  "$@" >"$out" 2>"$err" </dev/null &
  local pid=$! end; now; end=$(( NOW + secs ))
  _within_wait "$pid" "$end" "$secs" "$@"; code=$?
  cat "$err" >&2; cat "$out"
  return $code
}
_within_wait() {
  local pid="$1" end="$2" secs="$3"; shift 3
  while kill -0 "$pid" 2>/dev/null; do
    now
    # Past the end, not at it: $SECONDS counts whole seconds, so this fires between secs and secs + 1, never early.
    if (( NOW > end )); then
      echo "$* hung past $secs s" >&2
      kill "$pid" 2>/dev/null
      now; local grace=$(( NOW + 5 ))
      # 0.1, not 0.2: the offline test's clock moves only at the 0.2 s polls, so ending a command uses up none of it.
      while kill -0 "$pid" 2>/dev/null && (( NOW < grace )); do sleep 0.1; now; done
      kill -9 "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 0.2
  done
  wait "$pid"
}
# "True", "False", or "Unknown" when the listing did not answer in time (run 42502520118).
booted() {
  within "${2:-$LIST_LIMIT}" xcrun simctl list devices -j | python3 -c '
import json, sys
try: print(any(d["udid"] == sys.argv[1] and d["state"] == "Booted" for v in json.load(sys.stdin)["devices"].values() for d in v))
except ValueError: print("Unknown")' "$1"
}
# The device's listed state ("Booted", "Booting", "Shutdown", ...), "Missing" when it isn't listed, or "Unknown" when
# the listing did not answer in time.
device_state() {
  within "$LIST_LIMIT" xcrun simctl list devices -j | python3 -c '
import json, sys
try: print(next((d["state"] for v in json.load(sys.stdin)["devices"].values() for d in v if d["udid"] == sys.argv[1]), "Missing"))
except ValueError: print("Unknown")' "$1"
}
# The first-boot jobs in quiet-sim.labels never start on a device this script makes: their labels go, before its first
# boot, into the file where the device's launchd keeps what `launchctl disable` turned off, which it reads at every boot
# (ouro-ui-apple's run 52133623187). `simctl boot --disabledJob`, used here before, is accepted and does nothing. Started,
# they held the runner's load at 600 to 900 and froze it for 2 to 6 min, long enough that GitHub lost the job and
# cancelled it from outside (gatefold#404). The file is named by UDID, so a clone needs its own. ci-simulator.py still
# removes any that run. On a GitHub-hosted runner only, which one job has to itself.
OFF_DIR="${BOOT_SIM_OFF_DIR:-/private/var/tmp}"
quiet_labels="${BOOT_SIM_QUIET_LABELS:-$(dirname "$0")/quiet-sim.labels}"
[[ -r $quiet_labels ]] || echo "boot-sim.sh: no $quiet_labels; every first-boot job starts" >&2
never_start() {
  [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && -r $quiet_labels ]] || return 0
  python3 -I - "$quiet_labels" "$OFF_DIR/com.apple.CoreSimulator.SimDevice.$1" >&2 <<'PY' || echo "$1: its first-boot jobs could not be turned off; they start" >&2
import pathlib, plistlib, sys
names = [n for n in (l.split("#")[0].strip() for l in open(sys.argv[1])) if n]
d = pathlib.Path(sys.argv[2])
d.mkdir(parents=True, exist_ok=True)
(d / "disabled.plist").write_bytes(plistlib.dumps({n: True for n in names}))
print(f"{d.name}: {len(names)} first-boot jobs turned off before the boot")
PY
}
try_boot() {
  never_start "$1"
  xcrun simctl boot "$1" >&2 || true
  # Every slice's output is kept: a "Failed" printed in a slice that was then cut off still fails the boot (#57).
  now; local began=$NOW code=124 rest slice asked="" all="" boot=-b
  while :; do
    now; rest=$(( BOOTSTATUS_LIMIT - (NOW - began) ))
    (( rest < 1 )) && break
    slice=$(( rest < SLICE_LIMIT ? rest : SLICE_LIMIT ))
    # -b only on the first ask: later slices only wait, so they can't boot a device again whose first boot failed.
    status="$(within "$slice" xcrun simctl bootstatus "$1" $boot 2>&1)"; code=$?; boot=""
    all="$all$status"$'\n'
    now
    [[ $code == 124 ]] || break
    # Once, past NOBOOT_LIMIT and with time for the listing (its limit, its kill grace and a second of $SECONDS
    # rounding) inside the limit: a device listed Shutdown, or not listed, never came up and goes now. One still
    # Booting is slow, not dead (boots have taken 10 min, gatefold#198), so it keeps its whole limit.
    if [[ -z $asked ]] && (( NOW - began >= NOBOOT_LIMIT && NOW - began + LIST_LIMIT + 6 < BOOTSTATUS_LIMIT )); then
      asked=1
      local listed; listed="$(device_state "$1")"; now
      if [[ $listed == Shutdown || $listed == Missing ]]; then
        echo "$1 never booted: listed $listed $(( NOW - began )) s after its boot was asked for" >&2
        within "$LIST_LIMIT" xcrun simctl shutdown "$1" >/dev/null 2>&1
        return 1
      fi
    fi
    echo "$1: bootstatus gave no answer in a ${slice} s slice, $(( NOW - began )) s in; asking again" >&2
  done
  status="$all"
  [[ $code == 124 ]] || echo "$1: bootstatus finished after $(( NOW - began )) s" >&2
  if [[ $code == 124 ]]; then
    echo "$status" | tail -3 >&2
    # Slow, not failed: no slice said Failed. try_warm boots no second device after a clone that ran out its limit so.
    grep -q "Failed" <<<"$all" || TIMED_OUT=1
    # Listed Booted is not ready: the data migration runs after that, and bootstatus is what waits for it (#57). So a
    # device that is up gets one more bounded bootstatus; it passes only if that one finishes clean (gatefold#132:
    # the old watchdog shut down a device that had booted, and the attempt failed with it).
    local state; state="$(booted "$1")"
    [[ $state == Unknown ]] && state="$(booted "$1")"
    if [[ $state == True ]]; then
      status="$(within "$RECHECK_LIMIT" xcrun simctl bootstatus "$1" -b 2>&1)"
      # A Failed from any slice still counts (#57), not only the recheck's own.
      if [[ $? != 124 ]] && ! grep -q "Failed" <<<"$status$all"; then
        echo "$status" | tail -3 >&2
        echo "$1 is booted; its second bootstatus finished" >&2
        return 0
      fi
      echo "$1 is listed Booted, but its second bootstatus did not finish clean" >&2
    elif [[ $state == Unknown ]]; then
      echo "$1: state unknown (the device listing did not answer twice); taken as not booted" >&2
    else
      echo "$1 never booted" >&2
    fi
    within "$LIST_LIMIT" xcrun simctl shutdown "$1" >/dev/null 2>&1
    return 1
  fi
  echo "$status" | tail -3 >&2
  grep -q "Failed" <<<"$status" && return 1
  # A bootstatus that exited 0 is the stronger word: a listing that did not answer does not undo it (as
  # ci-simulator.py since 8b144cf; a healthy device was thrown away over one, run 42502520118). One that exited
  # otherwise is not trusted on an unanswered listing (both happen when CoreSimulatorService is failing). The listing
  # only confirms here, so its bound is short; ci-simulator.py's check still confirms Booted and the runtime before the
  # device is used.
  case "$(booted "$1" "$CONFIRM_LIMIT")" in
    True) return 0 ;;
    Unknown)
      if [[ $code == 0 ]]; then
        echo "$1: bootstatus finished clean; the device listing did not answer, so that stands" >&2; return 0
      fi
      echo "$1: bootstatus exited $code and the device listing did not answer; taken as not booted" >&2; return 1 ;;
    *) return 1 ;;
  esac
}
diagnose() {
  echo "--- migration lines for $1" >&2
  grep -hiE "migrat|datamigrator|failed" "$HOME/Library/Logs/CoreSimulator/$1/system.log" 2>/dev/null | tail -15 >&2 || true
  df -h / | tail -1 >&2
}
# Devices this script created. A restart shuts down only these: other agents may be running their own simulators on
# the same Mac, so never every simulator. The service itself is restarted only on a GitHub-hosted runner, where this
# job owns the whole machine.
created=""
restart_service() {
  local u
  for u in $created; do xcrun simctl shutdown "$u" >/dev/null 2>&1 || true; done
  if [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; then
    killall -9 com.apple.CoreSimulator.CoreSimulatorService >/dev/null 2>&1 || true
    sleep 20
  else
    echo "not a GitHub-hosted runner: CoreSimulatorService left running for the other simulators on this Mac" >&2
  fi
  xcrun simctl list devices >/dev/null 2>&1 || true
}
# A warm device first, when the job restored one (gatefold#533): a device that booted once on a runner like this one,
# was shut down cleanly and saved with actions/cache by app.yml's `warm-sim` job, restored by the shard into
# $BOOT_SIM_WARM_SET. That set's warm.txt names its UDID, device type and runtime. `simctl --set <warm set> clone`
# copies it into the default set, which CoreSimulatorService already has loaded, so no service restart (3 to 8 s). On
# the probe runners its clone booted in 39 to 205 s (iPad) and 133 to 269 s (Duo), where a first boot took 177 to 297 s
# and 338 to 396 s (runs 44664827545, 44667405350, 44670666912). If there is none for this device type and runtime, or
# the clone fails, the attempts below run exactly as they would with no cache.
# The clone boots as any device does (try_boot: 420 s of bootstatus, the listing at 180 s, the recheck). One that
# failed (a slice said Failed) or never came up (listed Shutdown or gone at 180 s) is deleted and a new device boots.
# One that ran out its whole limit still coming up is shut down and the boot fails there: never a second device beside
# it. With a 180 s limit and then a new device, the clone's shutdown and delete hung under the load (and the listing
# with them), so it kept booting beside the new one: two simulators' first-boot storms at once, load 600 to 1000 and
# 400 to 500 simulator processes for the whole job, and the new device took 744 to 1081 s, never booted in 1200 s, or
# the job was cancelled from outside (gatefold#198: main run 44681763713's duo-reviewer-rest, which then failed its
# tests; probe runs 44685016016, 44699592856 and 44711034732). 5 of 16 and 2 of 4 clones in those probes, and 11 of 35
# in main run 44699693594, ran past 180 s. At worst the clone costs the clone (65 s), one attempt (680 s, BOOT_ATTEMPT
# in scripts/ci-simulator.py) and the shutdown and delete (65 s each): about 875 s, inside the wait step's 1200 s.
WARM_SET="${BOOT_SIM_WARM_SET:-}"
DEVICES="${BOOT_SIM_DEVICES:-$HOME/Library/Developer/CoreSimulator/Devices}"
warm="" TIMED_OUT=""
# 0 booted; 1 a new device next; 2 the clone ran out its limit still coming up, so no new device.
try_warm() {
  [[ -n $WARM_SET ]] || return 1
  local u="" t="" r=""
  [[ -r $WARM_SET/warm.txt ]] && read -r u t r < "$WARM_SET/warm.txt"
  if [[ -z $u || $t != "$type" || $r != "$runtime" || ! -d $WARM_SET/$u ]]; then
    echo "warm: $WARM_SET holds no $type on $runtime; a new device" >&2
    return 1
  fi
  now; local began=$NOW out
  out="$(within "$LIST_LIMIT" xcrun simctl --set "$WARM_SET" clone "$u" "$name" "$DEVICES")"
  if [[ $? != 0 || ! $out =~ ^[0-9A-Za-z-]+$ ]]; then
    echo "warm: cloning $u failed ('$out'); a new device" >&2
    # A clone that printed more than its UDID still made a device: delete it by the UDID in its output.
    [[ $out =~ [0-9A-Fa-f-]{36} ]] && within "$LIST_LIMIT" xcrun simctl delete "${BASH_REMATCH[0]}" >&2
    return 1
  fi
  warm="$out"
  created="$created $warm"
  now; echo "warm: $u cloned as $warm in $(( NOW - began )) s" >&2
  TIMED_OUT=""
  if try_boot "$warm"; then
    now; echo "warm: $warm booted $(( NOW - began )) s after the clone began" >&2
    return 0
  fi
  diagnose "$warm"
  within "$LIST_LIMIT" xcrun simctl shutdown "$warm" >/dev/null 2>&1
  within "$LIST_LIMIT" xcrun simctl delete "$warm" >&2
  if [[ -n $TIMED_OUT ]]; then
    echo "warm: $warm was still coming up after $BOOTSTATUS_LIMIT s; no second device beside it (gatefold#198)" >&2
    return 2
  fi
  echo "warm: $warm failed or never came up; deleted, a new device" >&2
  return 1
}
try_warm; case $? in 0) echo "$warm"; exit 0 ;; 2) exit 1 ;; esac
for attempt in 1 2 3; do
  if [[ $attempt == 3 ]]; then
    xcodebuild -runFirstLaunch >&2 || true
    restart_service
  fi
  udid="$(xcrun simctl create "$name" "$type" "$runtime")" || { echo "attempt $attempt: create failed" >&2; restart_service; continue; }
  created="$created $udid"
  if try_boot "$udid"; then echo "$udid"; exit 0; fi
  diagnose "$udid"
  if [[ $attempt == 2 ]]; then
    echo "attempt 2: booting $udid a second time" >&2
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    if try_boot "$udid"; then echo "$udid"; exit 0; fi
  fi
  echo "attempt $attempt: $udid did not boot" >&2
  xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
  xcrun simctl delete "$udid" >&2 || true
  restart_service
done
echo "the $name simulator never booted" >&2
exit 1
