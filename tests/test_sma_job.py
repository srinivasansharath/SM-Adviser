"""deploy/macos/sma-job.sh — the launchd wrapper's morning-run retry loop.

The wrapper runs for real under bash, against stub `docker`, `colima`, `date` and `sleep` put
first on PATH via SMA_PATH_PREPEND. A fake clock (minutes since midnight, in a file) is read by
the `date +%H%M` stub and advanced by the `sleep` stub, so a full 08:00-09:00 retry window runs
in milliseconds. Heartbeat and failure-alert scripts are stubbed under a fake SMA_REPO.
"""

import os
import shutil
import stat
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "deploy" / "macos" / "sma-job.sh"

pytestmark = pytest.mark.skipif(shutil.which("bash") is None, reason="needs bash")


def _exe(path: Path, body: str) -> None:
    path.write_text("#!/bin/bash\n" + body)
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


class Harness:
    def __init__(self, tmp: Path, clock: str, docker_rcs: list[int]):
        self.tmp = tmp
        self.stubs = tmp / "stubs"
        self.repo = tmp / "repo"
        self.logs = tmp / "logs"
        monitor = self.repo / "deploy" / "monitor"
        for d in (self.stubs, monitor, self.logs):
            d.mkdir(parents=True)

        hh, mm = int(clock[:2]), int(clock[2:])
        (tmp / "clock").write_text(str(hh * 60 + mm))
        # One exit code per docker call; the last one repeats once the list runs out.
        (tmp / "rcs").write_text("\n".join(map(str, docker_rcs)) + "\n")
        for name in ("docker_calls", "sleeps", "heartbeats", "alerts"):
            (tmp / name).write_text("")

        _exe(self.stubs / "docker", f"""
echo "$*" >> "{tmp}/docker_calls"
rc=$(head -n1 "{tmp}/rcs")
if [ "$(wc -l < "{tmp}/rcs")" -gt 1 ]; then tail -n +2 "{tmp}/rcs" > "{tmp}/rcs.new"; mv "{tmp}/rcs.new" "{tmp}/rcs"; fi
exit "$rc"
""")
        _exe(self.stubs / "colima", "exit 0\n")
        _exe(self.stubs / "date", f"""
if [ "$1" = "+%H%M" ]; then m=$(cat "{tmp}/clock"); printf '%02d%02d\\n' $((m / 60)) $((m % 60)); exit 0; fi
exec /bin/date "$@"
""")
        _exe(self.stubs / "sleep", f"""
echo "$1" >> "{tmp}/sleeps"
echo $(( $(cat "{tmp}/clock") + $1 / 60 )) > "{tmp}/clock"
""")
        _exe(monitor / "sma-heartbeat.sh", f'echo "$*" >> "{tmp}/heartbeats"\n')
        _exe(monitor / "sma-morning-failure.sh", f'echo "$*" >> "{tmp}/alerts"\n')

    def run(self, job: str = "morning-run", **env_overrides: str) -> subprocess.CompletedProcess:
        env = {k: v for k, v in os.environ.items() if not k.startswith("SMA_")}
        env.update(SMA_PATH_PREPEND=str(self.stubs), SMA_REPO=str(self.repo),
                   SMA_LOG_DIR=str(self.logs), **env_overrides)
        return subprocess.run(["bash", str(SCRIPT), job], env=env, capture_output=True,
                              text=True, timeout=30)

    def lines(self, name: str) -> list[str]:
        return (self.tmp / name).read_text().splitlines()

    def log(self, job: str = "morning-run") -> str:
        return (self.logs / f"{job}.log").read_text()


def test_success_first_try_runs_once_and_reports_ok(tmp_path):
    h = Harness(tmp_path, "0800", [0])
    r = h.run()
    assert r.returncode == 0
    assert len(h.lines("docker_calls")) == 1
    assert h.lines("sleeps") == []
    assert h.lines("heartbeats") == ["morning-run ok exit 0"]
    assert h.lines("alerts") == []


def test_transient_failure_is_retried_and_never_alerts(tmp_path):
    # The 2026-11-30 case: Kite 503s at 08:00, is back by the time a retry runs.
    h = Harness(tmp_path, "0800", [1, 1, 0])
    r = h.run()
    assert r.returncode == 0
    assert h.lines("docker_calls") == ["compose --profile job run --rm morning-run"] * 3
    assert h.lines("sleeps") == ["600", "600"]
    # Only the final outcome is reported: no fail heartbeat, no alert mail.
    assert h.lines("heartbeats") == ["morning-run ok exit 0"]
    assert h.lines("alerts") == []
    assert "start morning-run (attempt 3)" in h.log()


def test_persistent_failure_retries_until_0900_then_alerts_once(tmp_path):
    h = Harness(tmp_path, "0800", [1])
    r = h.run()
    assert r.returncode == 1
    # Attempts start at 08:00, 08:10 ... 09:00 — the last one still starts by the deadline.
    assert len(h.lines("docker_calls")) == 7
    assert h.lines("sleeps") == ["600"] * 6
    assert h.lines("heartbeats") == ["morning-run fail exit 1"]
    assert len(h.lines("alerts")) == 1
    assert "giving up after 7 attempts" in h.log()


def test_last_attempt_must_start_by_the_deadline(tmp_path):
    # 08:55 + 10 min = 09:05 > 09:00, so a failure at 08:55 gets no retry.
    h = Harness(tmp_path, "0855", [1, 0])
    r = h.run()
    assert r.returncode == 1
    assert len(h.lines("docker_calls")) == 1
    assert len(h.lines("alerts")) == 1


def test_retry_interval_and_deadline_are_configurable(tmp_path):
    h = Harness(tmp_path, "0800", [1])
    h.run(SMA_RETRY_EVERY_MIN="15", SMA_RETRY_UNTIL="0830")
    assert h.lines("sleeps") == ["900", "900"]  # 08:00, 08:15, 08:30
    assert len(h.lines("docker_calls")) == 3


@pytest.mark.parametrize(
    "clock, job, env",
    [
        ("1600", "morning-run", {}),                            # afternoon manual re-run
        ("0800", "morning-run", {"SMA_RETRY_UNTIL": "0000"}),   # explicitly disabled
        ("0800", "morning-run", {"SMA_RETRY_UNTIL": "9am"}),    # malformed -> no retry
        ("0800", "morning-run", {"SMA_RETRY_UNTIL": "2500"}),   # impossible time -> no retry
        ("0700", "weekly-screen", {}),                          # only morning-run retries
    ],
)
def test_no_retry_cases_fail_fast(tmp_path, clock, job, env):
    h = Harness(tmp_path, clock, [1])
    r = h.run(job, **env)
    assert r.returncode == 1
    assert len(h.lines("docker_calls")) == 1
    assert h.lines("sleeps") == []
    assert len(h.lines("alerts")) == 1


def test_zero_interval_falls_back_to_default_instead_of_spinning(tmp_path):
    h = Harness(tmp_path, "0800", [1, 0])
    h.run(SMA_RETRY_EVERY_MIN="0")
    assert h.lines("sleeps") == ["600"]
