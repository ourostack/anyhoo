#!/usr/bin/env python3
"""CI only: a UI shard of a main run that has already failed ends here, before it boots a simulator (gatefold#1494).

    python3 -I scripts/ci-stop-failed-run.py     # GH_TOKEN, GH_REPO and GITHUB_RUN_ID set (ui-tests.yml)
    python3 -I scripts/ci-stop-failed-run.py --selftest

One App run goes on main at a time and TestFlight publishes only a green one, so a run whose required check has failed
holds every later merge back until its last shard ends. Main's run 52174065736 failed "Build and unit-test the app" at
22:31Z on 2026-12-27 and still had 21 shards to go at 02:20Z.

The required checks (.github/required-checks.txt) judge their jobs after those jobs' own retries, so one that failed is
final for this attempt. A shard that starts after that fails with the line `stopped` in scripts/ci-runner-faults.py
reads: never a pass, so its gate stays red; never retried in the run; and titled `infra`, so red-main blames no merge for
it and gives it no verify run. Shards already past this step finish. When GitHub can't be read, the tests run.
"""
import importlib.util
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REQUIRED = os.path.join(HERE, "..", ".github", "required-checks.txt")


def _faults():
    spec = importlib.util.spec_from_file_location("ci_runner_faults", os.path.join(HERE, "ci-runner-faults.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


FAULTS = _faults()


def required(text):
    return [line.strip() for line in text.splitlines() if line.strip() and not line.startswith("#")]


def failed_checks(jobs, names, started):
    """The required checks among `jobs` ([{name, conclusion, completed_at}]) that failed since `started`, when this attempt
    began. GitHub copies a job a rerun leaves out into the new attempt, under the new attempt's number (run 49411855896's
    ipad-undo-chapter failed once and is listed in attempts 1 to 4), so only its times tell an old failure."""
    return sorted({j["name"] for j in jobs
                   if j["name"] in names and j["conclusion"] == "failure" and (j["completed_at"] or "") >= started})


def gh(*args):
    return subprocess.run(["gh", "api", *args], check=True, capture_output=True, text=True, timeout=50).stdout


def read_run(run_id):
    """(when the run's current attempt began, its latest jobs)."""
    run = f"repos/{{owner}}/{{repo}}/actions/runs/{run_id}"
    started = gh(run, "--jq", ".run_started_at").strip()
    if not started.startswith("20"):
        raise ValueError(f"no start time: {started!r}")
    out = gh("--paginate", f"{run}/jobs?filter=latest&per_page=100", "--jq", ".jobs[]|{name, conclusion, completed_at}|tojson")
    return started, [json.loads(line) for line in out.splitlines() if line.strip()]


def main(read=read_run):
    try:
        with open(REQUIRED) as f:
            names = required(f.read())
        started, jobs = read(os.environ["GITHUB_RUN_ID"])
        failed = failed_checks(jobs, names, started)
    except (OSError, KeyError, ValueError, subprocess.SubprocessError) as e:
        print(f"This run's jobs couldn't be read ({e}), so the tests run.")
        return 0
    if not failed:
        print("No required check has failed in this run, so the tests run.")
        return 0
    print(f"::error title=infra::{FAULTS.STOPPED_SAYS} ({'; '.join(failed)}), so no build can come of it. "
          "Main's next run tests this.")
    return 1


def selftest():
    import contextlib
    import io
    bad = 0

    def check(ok, what):
        nonlocal bad
        if not ok:
            bad += 1
            print("FAIL:", what)

    with open(REQUIRED) as f:
        names = required(f.read())

    began, rerun = "2026-12-27T21:59:34Z", "2026-12-28T03:00:00Z"

    def job(name, conclusion):
        return {"name": name, "conclusion": conclusion, "completed_at": "2026-12-27T22:31:00Z" if conclusion else None}

    # Main's run 52174065736: the unit tests failed, and then their gate did.
    unit = job("Unit tests (iPhone Duo)", "failure")
    gate = job("Build and unit-test the app", "failure")
    check(failed_checks([unit, gate], names, began) == ["Build and unit-test the app"], "a failed required check stops the run")
    check(failed_checks([unit, job("Build and unit-test the app", None)], names, began) == [],
          "a failed job whose gate hasn't judged it may still pass its retry")
    check(failed_checks([job("iPad (taps)", "cancelled"), job("iPad (place)", "skipped")], names, began) == [],
          "a cancelled or skipped check isn't a failed one")
    check(failed_checks([gate], names, rerun) == [], "an earlier attempt's failure says nothing of a rerun")

    def ran(read):
        said = io.StringIO()
        with contextlib.redirect_stdout(said):
            code = main(read)
        return code, said.getvalue()

    def unread(_):
        raise subprocess.TimeoutExpired("gh", 60)

    kept = os.environ.get("GITHUB_RUN_ID")
    os.environ["GITHUB_RUN_ID"] = "1"
    try:
        code, said = ran(lambda _: (began, [gate]))
        check(code == 1 and said.startswith("::error title=infra::"), f"a stopped shard is red, titled infra: {code} {said}")
        note = {"annotation_level": "failure", "title": "infra", "message": said.split("::", 2)[2].strip()}
        check(FAULTS.stopped([note]), "ci-retry.py reads the line back")
        check(FAULTS.fault(note["message"]) is None, "it is no runner fault, which would be retried")
        check(ran(lambda _: (began, [job("iPad (taps)", "success")]))[0] == 0, "a run with nothing failed runs its tests")
        check(ran(unread)[0] == 0, "GitHub unreadable: the tests run")
    finally:
        os.environ.pop("GITHUB_RUN_ID")
        if kept is not None:
            os.environ["GITHUB_RUN_ID"] = kept
    print("checks passed" if not bad else f"{bad} failed")
    return 1 if bad else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        sys.exit(selftest())
    elif not sys.argv[1:]:
        sys.exit(main())
    else:
        sys.exit(__doc__)
