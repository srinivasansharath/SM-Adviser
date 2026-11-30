#!/usr/bin/env bash
# launchd job wrapper — the macOS counterpart of the systemd *.service units.
#
#   sma-job.sh morning-run      # full daily pipeline
#   sma-job.sh intraday-run     # light price refresh (self-gates to market hours)
#   sma-job.sh weekly-screen    # weekly new-stock screener
#
# Why a wrapper and not a bare `docker compose` in the plist:
#   1. launchd hands jobs a minimal PATH — Homebrew (and therefore Colima's docker) is absent.
#   2. Colima's VM may not be up yet; we start it rather than failing the run.
#   3. launchd has no `OnFailure=`, so failure alerting has to live here.
#   4. The intraday tick fires every 15 min all day; gating here avoids ~70 pointless
#      container starts outside market hours.
#   5. launchd can't retry a failed run either, so morning-run's retry loop lives here (step 3).
set -uo pipefail

JOB="${1:?usage: sma-job.sh <morning-run|intraday-run|weekly-screen>}"
REPO="${SMA_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
LOG_DIR="${SMA_LOG_DIR:-$HOME/Library/Logs/sm-adviser}"
LOG="$LOG_DIR/$JOB.log"
mkdir -p "$LOG_DIR"

# Homebrew first: that's where colima + docker live on Apple Silicon.
# SMA_PATH_PREPEND is a test seam (tests/test_sma_job.py puts stub docker/date/sleep first);
# it is unset in production.
export PATH="${SMA_PATH_PREPEND:+$SMA_PATH_PREPEND:}/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

log() { printf '[%s] %s\n' "$(date '+%F %T %Z')" "$*" >>"$LOG"; }

# --- 1. Market-hours gate (intraday only) ---------------------------------------
# The job itself gates precisely to 09:15-15:30 IST; this is the cheap outer guard so we
# don't spin a container just to have it no-op. Deliberately wider (09:00-15:45).
if [ "$JOB" = "intraday-run" ]; then
  dow="$(date +%u)"                        # 1=Mon .. 7=Sun
  hhmm=$((10#$(date +%H%M)))               # 10# so "0900" isn't read as octal
  if [ "$dow" -gt 5 ] || [ "$hhmm" -lt 900 ] || [ "$hhmm" -gt 1545 ]; then
    exit 0
  fi
fi

# --- 2. Make sure the Docker VM is up -------------------------------------------
# `brew services start colima` normally has it running from login; this is the backstop
# (e.g. first tick after an unattended reboot, or the VM died).
if command -v colima >/dev/null 2>&1; then
  if ! colima status >/dev/null 2>&1; then
    log "colima not running — starting it"
    if ! colima start >>"$LOG" 2>&1; then
      log "FATAL: colima start failed; skipping $JOB"
      "$REPO/deploy/monitor/sma-heartbeat.sh" "$JOB" fail "colima start failed" 2>>"$LOG"
      "$REPO/deploy/monitor/sma-morning-failure.sh" "$JOB" "$LOG" 2>/dev/null \
        || log "(failure alert could not be sent)"
      exit 1
    fi
  fi
fi

# --- 3. Run the job (morning-run retries until a deadline) ----------------------
# Kite, Yahoo and the headless login all fail transiently, and a single failed attempt used to
# cost the whole day's report (2026-11-30: Kite answered holdings() with an HTML 503 at 08:00
# and was back within the hour). So morning-run retries every SMA_RETRY_EVERY_MIN minutes for
# as long as the next attempt would still START by SMA_RETRY_UNTIL (HHMM, default 0900): with
# the 08:00 schedule that is attempts at 08:00, 08:10 ... 09:00, done before the 09:15 open.
# Heartbeat and alert below fire only on the final outcome; a blip a retry fixes isn't news.
# Trade-off: a genuine bug alerts at ~09:00 instead of ~08:00, still before the open.
# SMA_RETRY_UNTIL=0000 disables retries (e.g. a manual run you want to fail fast). A run started
# after the deadline, like a re-run in the afternoon, never retries. Bad values also mean no retry.
RETRY_EVERY_MIN="${SMA_RETRY_EVERY_MIN:-10}"
RETRY_UNTIL="${SMA_RETRY_UNTIL:-0900}"
[[ "$RETRY_EVERY_MIN" =~ ^[1-9][0-9]*$ ]] || RETRY_EVERY_MIN=10   # 0 would be a tight loop
[[ "$RETRY_UNTIL" =~ ^([01][0-9]|2[0-3])[0-5][0-9]$ ]] || RETRY_UNTIL=0000
hhmm_to_min() { local t=$((10#$1)); echo $(( t / 100 * 60 + t % 100 )); }  # 10#: "0900" isn't octal

cd "$REPO" || { log "FATAL: repo $REPO missing"; exit 1; }
attempt=1
while :; do
  if [ "$attempt" -eq 1 ]; then log "start $JOB"; else log "start $JOB (attempt $attempt)"; fi
  docker compose --profile job run --rm "$JOB" >>"$LOG" 2>&1
  rc=$?
  log "end $JOB (exit $rc)"
  [ "$rc" -eq 0 ] && break
  [ "$JOB" = "morning-run" ] || break
  now_hhmm="$(date +%H%M)"
  # An unreadable clock means stop, never "retry forever".
  if ! [[ "$now_hhmm" =~ ^[0-9]{4}$ ]] \
     || [ $(( $(hhmm_to_min "$now_hhmm") + RETRY_EVERY_MIN )) -gt "$(hhmm_to_min "$RETRY_UNTIL")" ]; then
    [ "$attempt" -gt 1 ] && log "giving up after $attempt attempts (no retry may start after $RETRY_UNTIL)"
    break
  fi
  log "attempt $attempt failed; retrying in $RETRY_EVERY_MIN min (last start by $RETRY_UNTIL)"
  sleep $(( RETRY_EVERY_MIN * 60 ))
  attempt=$((attempt + 1))
done

# --- 3b. Off-box heartbeat (see deploy/monitor/sma-heartbeat.sh for why) ----------
# The intraday tick is excluded: it is gated to market hours, so its silence is normal and
# would produce daily false alarms. morning-run and weekly-screen are the meaningful ones.
if [ "$JOB" != "intraday-run" ]; then
  if [ "$rc" -eq 0 ]; then
    "$REPO/deploy/monitor/sma-heartbeat.sh" "$JOB" ok "exit 0" 2>>"$LOG"
  else
    "$REPO/deploy/monitor/sma-heartbeat.sh" "$JOB" fail "exit $rc" 2>>"$LOG"
  fi
fi

# --- 4. Alert on failure (systemd's OnFailure= equivalent) ----------------------
# Intraday is deliberately silent: a missed tick just means prices lag until the next one,
# and alerting every 15 min would drown the signal. Same rationale as the Linux units.
if [ "$rc" -ne 0 ] && [ "$JOB" != "intraday-run" ]; then
  "$REPO/deploy/monitor/sma-morning-failure.sh" "$JOB" "$LOG" 2>/dev/null \
    || log "(failure alert could not be sent)"
fi

exit "$rc"
