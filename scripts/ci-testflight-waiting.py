#!/usr/bin/env python3
"""Keeps one open issue while changes to the app have waited too long for a TestFlight build (gatefold#1433).

    python3 -I scripts/ci-testflight-waiting.py check [--act]   # in a full clone with the builds' tags; GH_TOKEN, GITHUB_REPOSITORY
    python3 -I scripts/ci-testflight-waiting.py --selftest

Between 25 and 26 December no build went out for 24 hours, and a row of passed TestFlight runs hid it. The issue says since
when changes have waited and what for, opens once the oldest has waited `LIMIT_HOURS`, is rewritten only when what it says
changes, and closes once none has waited that long. A change counts from its merge, and only when the app is built from it
(scripts/changelog.py `app_files`), as testflight.yml's Decide judges it.

Eight hours: over builds 98 to 145 the oldest change waited 3.9 h at the median and 7.5 h at the third quarter, so it marks
the slow quarter and not an ordinary day.
"""
import datetime
import importlib.util
import json
import os
import pathlib
import re
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
LIMIT_HOURS = 8
MARK = "<!-- testflight-waiting -->"
TITLE = "Changes to the app have waited over {} hours for a TestFlight build".format(LIMIT_HOURS)
AUTHOR = "github-actions[bot]"


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), HERE / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def when(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00"))


def said(time):
    return f"{time.astimezone(datetime.timezone.utc):%H:%M UTC on %-d %B}"


def overdue(waiting, now):
    """Whether the oldest of `waiting`, [(sha, merged)] oldest first, has waited past the limit."""
    return bool(waiting) and now - waiting[0][1] >= datetime.timedelta(hours=LIMIT_HOURS)


def sending(job):
    """Whether this TestFlight job runs only for a commit the gate let through, and hasn't been skipped."""
    return job["name"].startswith(("Feel before it goes out", "Publish to ")) and job["conclusion"] != "skipped"


def last_failure(runs, since):
    """The newest failed TestFlight run begun after `since`: the oldest change's merge, or the last build's record if that is
    later. A run whose build went out, or that a later build followed, is no failure to publish."""
    return next((r for r in runs if when(r["created_at"]) >= since), None)


def waits_for(runs, publishing, failed, held):
    """What the changes wait for. `runs`: [(sha, App run or None)] of main's commits since the last build, newest first;
    `publishing`: a TestFlight run sending a build now; `failed`: the newest that failed since the oldest change was merged."""
    if publishing:
        return f"A build is on its way: [TestFlight run {publishing['id']}]({publishing['html_url']}), begun at {said(when(publishing['created_at']))}."
    if held:
        return "Publishing is on hold (the repository variable `TESTFLIGHT_HOLD` is 1)."
    before = f"The last try to publish failed ([TestFlight run {failed['id']}]({failed['html_url']})). " if failed else ""
    real = [(sha, r) for sha, r in runs if r]
    for status, words in (("in_progress", "is running its checks"), ("", "is waiting for a Mac or for its checks to start")):
        for sha, r in real:
            if r["status"] != "completed" and (r["status"] == status or not status):
                return f"{before}{sha[:7]} {words}: [App run {r['id']}]({r['html_url']}), begun at {said(when(r['created_at']))}."
    if failed:
        return before + "Nothing newer is being checked."
    for sha, r in real:
        if r["conclusion"] == "success":
            return f"{sha[:7]} passed its checks, and no TestFlight run has published it: [App run {r['id']}]({r['html_url']})."
        if r["conclusion"] not in ("cancelled", "skipped"):
            return f"{sha[:7]}'s checks ended in {r['conclusion']}, and nothing newer is being checked: [App run {r['id']}]({r['html_url']})."
    return "No commit since the last build is being checked: every App run was cancelled, or none began."


def body(waiting, last, why):
    many = f"{len(waiting)} changes" if len(waiting) > 1 else "One change"
    return (f"**{many} to the app since {last or 'the first build'} {'have' if len(waiting) > 1 else 'has'} not gone out on TestFlight.** "
            f"The oldest, {waiting[0][0][:7]}, was merged at {said(waiting[0][1])}.\n\n"
            f"**What it waits for:** {why}\n\n"
            "A check looks every hour, rewrites this when the reason changes, and closes it once no change has waited that long. "
            f"How it decides: `scripts/ci-testflight-waiting.py`.\n\n{MARK}\n")


def step(issue, late, text):
    """What to do: ("open" | "edit" | "close" | "", why). `issue`: the open one, or None."""
    if late:
        if not issue:
            return "open"
        return "" if (issue.get("body") or "").replace("\r\n", "\n").strip() == text.strip() else "edit"
    return "close" if issue else ""


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout.strip()


def passing(why):
    """Whether `gh`'s error passes by itself: GitHub's own fault, a rate limit or the network. A refusal (a permission this
    workflow lacks, say) doesn't, and must be seen."""
    code = re.search(r"HTTP (\d{3})", why)
    return not code or code[1][0] == "5" or code[1] == "429" or "rate limit" in why.lower()


def gh(*args, body=None):
    """GitHub's answer. A read is tried three times; a write once, since it may have landed."""
    tries = 3 if body is None else 1
    for n in range(tries):
        done = subprocess.run(["gh", "api", *args] + (["--input", "-"] if body is not None else []), text=True,
                              capture_output=True, input=json.dumps(body) if body is not None else None)
        if done.returncode == 0:
            return json.loads(done.stdout) if done.stdout.strip() else None
        if n + 1 < tries:
            time.sleep(10 * (n + 1))
    why = done.stderr.strip()[:300]
    if passing(why):
        # The next hour looks again, so GitHub's trouble is no red run here.
        print(f"::warning::GitHub didn't answer {args[-1]}, so the issue is left as it is: {why}")
        sys.exit(0)
    sys.exit(f"::error::GitHub refused {args[-1]}: {why}")


def since_last_build(head="origin/main"):
    """(the last build's tag or "", main's commits since it, newest first, and those the app is built from, oldest first)."""
    last = subprocess.run(["git", "describe", "--tags", "--first-parent", "--match", "testflight/build-*", "--abbrev=0", head],
                          capture_output=True, text=True).stdout.strip()
    if not last:
        return "", [], []
    app_files = load("changelog").app_files
    commits = [line.split() for line in git("log", "--first-parent", "--format=%H %cI", f"{last}..{head}").splitlines()]
    # Only what still differs from the last build waits: a change undone since doesn't, and sets no clock.
    differs = set(app_files(last, head))
    waiting = [(sha, when(at)) for sha, at in reversed(commits) if differs & set(app_files(f"{sha}^1", sha))]
    return last, [sha for sha, _ in commits], waiting


def check(act):
    repo, now = os.environ["GITHUB_REPOSITORY"], datetime.datetime.now(datetime.timezone.utc)
    last, commits, waiting = since_last_build()
    late, text = overdue(waiting, now), ""
    if late:
        at = f"repos/{repo}/actions/workflows"
        app = gh(f"{at}/app.yml/runs?event=push&branch=main&per_page=100")["workflow_runs"]
        runs = [(sha, next((r for r in app if r["head_sha"] == sha), None)) for sha in commits]
        # Not by `status=in_progress`: a run whose next job waits for a Mac is "queued" again.
        going = [r for r in gh(f"{at}/testflight.yml/runs?branch=main&per_page=30")["workflow_runs"] if r["status"] != "completed"]
        publishing = next((r for r in going if any(sending(j) for j in gh(f"repos/{repo}/actions/runs/{r['id']}/jobs?per_page=100")["jobs"])), None)
        failures = gh(f"{at}/testflight.yml/runs?branch=main&status=failure&per_page=5")["workflow_runs"]
        recorded = gh(f"repos/{repo}/deployments?environment=testflight-builds&per_page=1")
        failed = last_failure(failures, max([waiting[0][1]] + [when(d["created_at"]) for d in recorded]))
        text = body(waiting, last, waits_for(runs, publishing, failed, os.environ.get("TESTFLIGHT_HOLD") == "1"))
    issues = gh(f"repos/{repo}/issues?state=open&creator={AUTHOR}&per_page=100")
    issue = next((i for i in issues if MARK in (i.get("body") or "")), None)
    do = step(issue, late, text)
    oldest = f"; the oldest, {waiting[0][0][:7]}, merged at {said(waiting[0][1])}" if waiting else ""
    print(f"Last build: {last or 'none'}. App changes waiting: {len(waiting)}{oldest}. Issue: {'#%d' % issue['number'] if issue else 'none'}; {do or 'nothing'} to do.")
    if text:
        print(text)
    if not act or not do:
        return
    if do == "open":
        print(gh(f"repos/{repo}/issues", body={"title": TITLE, "body": text})["html_url"])
    elif do == "edit":
        gh("-X", "PATCH", f"repos/{repo}/issues/{issue['number']}", body={"body": text})
    else:
        why = f"The last build is {last}. " + (f"Changes waiting for the next one: {len(waiting)}, none for over {LIMIT_HOURS} hours."
                                             if waiting else "No change to the app is waiting for the next one.")
        gh(f"repos/{repo}/issues/{issue['number']}/comments", body={"body": why})
        gh("-X", "PATCH", f"repos/{repo}/issues/{issue['number']}", body={"state": "closed", "state_reason": "completed"})


def selftest():
    now = when("2026-12-26T10:00:00Z")
    old, new = ("a" * 40, when("2026-12-26T01:59:00Z")), ("b" * 40, when("2026-12-26T09:00:00Z"))
    assert overdue([old, new], now) and not overdue([new], now) and not overdue([], now)
    run = lambda status, conclusion=None, n=1: {"id": n, "status": status, "conclusion": conclusion, "html_url": f"u/{n}",
                                                "created_at": "2026-12-26T05:16:00Z"}
    a, b, c = "a" * 40, "b" * 40, "c" * 40
    going = [(c, run("pending", n=3)), (b, run("completed", "cancelled", 2)), (a, run("in_progress", n=1))]
    assert waits_for(going, None, None, False) == "aaaaaaa is running its checks: [App run 1](u/1), begun at 05:16 UTC on 26 December."
    assert waits_for(going[:2], None, None, False).startswith("ccccccc is waiting for a Mac or for its checks to start")
    bad = run("completed", "failure", 9)
    assert "on hold" in waits_for(going, None, bad, True)
    assert waits_for(going, run("in_progress", n=8), bad, False).startswith("A build is on its way: [TestFlight run 8]")
    both = waits_for(going, None, bad, False)
    assert both.startswith("The last try to publish failed ([TestFlight run 9]") and "aaaaaaa is running its checks" in both, "run 51865809705"
    assert waits_for([], None, bad, False).endswith("Nothing newer is being checked.")
    assert "ended in failure" in waits_for([(b, run("completed", "cancelled")), (a, run("completed", "failure"))], None, None, False)
    assert "passed its checks" in waits_for([(c, None), (a, run("completed", "success"))], None, None, False)
    assert waits_for([(b, run("completed", "cancelled")), (c, None)], None, None, False).startswith("No commit since")
    assert last_failure([bad], when("2026-12-26T05:00:00Z")) is bad and last_failure([bad], when("2026-12-26T05:20:00Z")) is None
    assert passing("gh: Bad Gateway (HTTP 502)") and passing("gh: API rate limit exceeded (HTTP 403)") and passing("dial tcp: timeout")
    assert not passing("gh: Resource not accessible by integration (HTTP 403)")
    job = lambda name, conclusion=None: {"name": name, "conclusion": conclusion}
    assert sending(job("Feel before it goes out / Anyhoo on iPhone Duo")) and sending(job("Publish to Gatefold Internal"))
    assert not sending(job("Publish to Gatefold Internal", "skipped")) and not sending(job("Is this commit green? (verdict in summary)"))
    text = body([old, new], "testflight/build-142", "x.")
    assert "**2 changes to the app since testflight/build-142 have not" in text and "aaaaaaa, was merged at 01:59 UTC on 26 December" in text and MARK in text
    assert "One change to the app since testflight/build-142 has not" in body([old], "testflight/build-142", "x.")
    assert step(None, True, text) == "open" and step(None, False, "") == ""
    assert step({"body": text.replace("\n", "\r\n")}, True, text) == "", "GitHub's line ends are no change"
    assert step({"body": "older"}, True, text) == "edit" and step({"body": text}, False, "") == "close"
    print("ci-testflight-waiting selftest: ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        selftest()
    elif sys.argv[1:] in (["check"], ["check", "--act"]):
        check("--act" in sys.argv)
    else:
        sys.exit(__doc__)
