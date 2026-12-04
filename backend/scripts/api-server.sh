#!/usr/bin/env bash
#
# scripts/api-server.sh -- keep one arkham-api running.
#
#   scripts/api-server.sh        # take over and supervise it (start with &)
#   scripts/api-server.sh stop   # stop the supervisor and its server
#
# The watch loops used to start the server with a bare
#
#   pkill arkham-api; stack exec arkham-api &
#
# so nothing owned it once stack had exited. A server that died -- a signal, a
# wedge somebody killed by hand, an uncaught exception out of the accept loop --
# then stayed dead until something under library/ changed and the poller ran
# another rebuild. The stack read "up, and then just down", with no way back
# except editing a file, which is the whole of the bug this script exists for.
#
# Supervising it here rather than in the watch loop, which is busy waiting for
# changes, or in scripts/boot, which is not running when you use `make
# api.watch` in a plain shell, means every entry point gets the same promise: a
# server that dies comes back on its own in about a second.
#
# Restarts back off 1, 2, 4, 8, 15s and then stay at 15s; the count resets once
# a server has stayed up API_HEALTHY_AFTER seconds. So the ordinary case (one
# death, long uptime either side of it) is always back in a second, while a
# crash loop -- a port that is taken, a config that will not load -- says so in
# the log once every 15s instead of spinning a core.
#
# INT and TERM stop the server and the supervisor together, so Ctrl-C in the
# watch loop's terminal and scripts/boot's process-group kill both leave
# nothing behind. The pid file is how the *next* rebuild finds this supervisor
# in order to replace it: without that it would respawn the server the rebuild
# had just killed, and the new one would find the port taken.
#
# The child runs in a process group of its own so that stopping it takes down
# arkham-api itself and not just the `stack exec` wrapper in front of it.
#
# Knobs: APP_DIR, API_PID_FILE, API_HEALTHY_AFTER, API_EXEC, and DEVELOPMENT
# plus anything else the server reads, which is passed straight through.
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
APP_DIR=${APP_DIR:-$HERE/../arkham-api}
PID_FILE=${API_PID_FILE:-$HERE/../tmp/api-server.pid}
HEALTHY_AFTER=${API_HEALTHY_AFTER:-30}
# How the server is run. A knob only so that this script can be exercised
# against something cheaper than a real build; stack resolves the binary the
# same way every other target here does.
API_EXEC=${API_EXEC:-stack exec arkham-api}

say() { printf '>> api-server: %s\n' "$*"; }

# Wait for a pid to go, then insist. Returns once it is gone either way.
reap() {
  local pid=$1 n=0
  while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 50 ]; do
    sleep 0.1
    n=$((n + 1))
  done
  kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null
}

# Stop whatever is serving now. The supervisor named in the pid file goes
# first, so that it is not around to respawn the server we kill next; then the
# server itself, which may well be an orphan from a run that predates this
# script and has no supervisor at all. Returns only once the port's owner is
# really gone, because the caller is about to bind it.
stop_serving() {
  local pid n=0
  pid=$(cat "$PID_FILE" 2>/dev/null)
  if [ -n "${pid:-}" ] && [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then
    say "replacing supervisor $pid"
    kill -TERM "$pid" 2>/dev/null
    reap "$pid"
  fi
  pkill -x arkham-api 2>/dev/null
  while pgrep -x arkham-api >/dev/null 2>&1 && [ "$n" -lt 50 ]; do
    sleep 0.1
    n=$((n + 1))
  done
  pgrep -x arkham-api >/dev/null 2>&1 && pkill -KILL -x arkham-api 2>/dev/null
  return 0
}

case ${1-} in
  stop)
    stop_serving
    rm -f "$PID_FILE"
    say "stopped"
    exit 0
    ;;
  "") ;;
  *)
    echo "usage: api-server.sh [stop]" >&2
    exit 2
    ;;
esac

mkdir -p "$(dirname "$PID_FILE")" || exit 1
cd "$APP_DIR" || { say "no such directory: $APP_DIR"; exit 1; }

CHILD=
QUIT=0

# The trap only records the intent and nudges the child: the loop below is what
# tears down, so a signal arriving between two states cannot leave a server
# running with nobody waiting on it.
on_signal() {
  QUIT=1
  [ -n "$CHILD" ] && kill -TERM -"$CHILD" 2>/dev/null
  return 0
}
trap on_signal INT TERM

on_exit() {
  [ -n "$CHILD" ] && kill -TERM -"$CHILD" 2>/dev/null
  [ "$(cat "$PID_FILE" 2>/dev/null)" = "$$" ] && rm -f "$PID_FILE"
  return 0
}
trap on_exit EXIT

stop_serving
printf '%s\n' "$$" > "$PID_FILE"

tries=0
while [ "$QUIT" = 0 ]; do
  started=$(date +%s)
  # Job control just for the fork, so the server lands in a process group of
  # its own; switched straight back off so this shell keeps its own signals.
  set -m
  DEVELOPMENT=${DEVELOPMENT:-true} $API_EXEC &
  CHILD=$!
  set +m

  wait "$CHILD" 2>/dev/null
  rc=$?

  if [ "$QUIT" = 1 ]; then
    kill -TERM -"$CHILD" 2>/dev/null
    reap "$CHILD"
    CHILD=
    break
  fi
  reap "$CHILD"
  CHILD=

  up=$(($(date +%s) - started))
  [ "$up" -ge "$HEALTHY_AFTER" ] && tries=0
  tries=$((tries + 1))
  case $tries in
    1) delay=1 ;;
    2) delay=2 ;;
    3) delay=4 ;;
    4) delay=8 ;;
    *) delay=15 ;;
  esac
  say "arkham-api exited (status $rc) after ${up}s; restarting in ${delay}s"

  # Backgrounded, so a signal arriving mid-wait is handled now rather than
  # after the sleep: bash runs no trap while a foreground child is running.
  sleep "$delay" &
  wait $! 2>/dev/null
done

say "supervisor stopping"
