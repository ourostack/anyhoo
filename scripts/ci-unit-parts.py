#!/usr/bin/env python3
"""CI only: which of the unit tests each of app.yml's three unit jobs runs, each on a Mac of its own (#1676).

    python3 -I scripts/ci-unit-parts.py flags <part>             # xcodebuild's -only-testing/-skip-testing, one per line
    python3 -I scripts/ci-unit-parts.py ran <part> <unit.log>    # exits 1 unless that part's own suites ran, and no other's
    python3 -I scripts/ci-unit-parts.py check                    # the suites exist, and every unit job names its part
    python3 -I scripts/ci-unit-parts.py --selftest

The suites that put a page on screen run one at a time (`.oneHostAtATime`, gatefold#1208), and those turns alone came to
27 of the 35 minutes of pull request run 53065199424. Nothing on the same Mac shortens them, so they are shared out.
Parts 2 and 3 run the suites named here. Part 1 runs everything else, by skipping those, so a suite that is new, moved or
renamed still runs, and no test can be in no part. When part 1 grows too long, move its longest on-screen suite to the
part that ends first.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TARGET = "GatefoldTests"
REST = "1"
# Seconds in run 53065199424: FixedLayout 495 and UnfoldRestore 54; LastResort 346 and PageProcessEnded 158, with
# LayoutReport's (no turns to wait for, and much of the processor) beside them.
PARTS = {
    "2": ("FixedLayoutTests", "UnfoldRestoreHostTests"),
    "3": ("LastResortHostTests", "PageProcessEndedHostTests", "LayoutReportTests"),
}
# app.yml's jobs, and the part each runs: a part's first try and its one retry.
JOBS = {"unit": "1", "unit-retry": "1", "unit-2": "2", "unit-2-retry": "2", "unit-3": "3", "unit-3-retry": "3"}
CASE = re.compile(r"Test case '(\w+)[./][^']*' (?:passed|failed) on ")


def flags(part, parts=PARTS):
    if part == REST:
        return [f"-only-testing:{TARGET}"] + [f"-skip-testing:{TARGET}/{s}" for p in sorted(parts) for s in parts[p]]
    return [f"-only-testing:{TARGET}/{s}" for s in parts[part]]


def ran_problems(part, log, parts=PARTS):
    """xcodebuild passes when a suite it was told to run doesn't exist, so a part says what it really ran."""
    ran = set(CASE.findall(log))
    named = {s: p for p in parts for s in parts[p]}
    problems = [f"{s} is part {named[s]}'s, and ran in part {part}" for s in sorted(ran) if named.get(s, REST) != part]
    problems += [f"{s} ran no test" for s in parts.get(part, ()) if s not in ran]
    if not ran:
        problems.append("no test ran")
    return problems


def check(sources, app, parts=PARTS, jobs=JOBS):
    """[problems]. sources: {file: text} of the unit tests; app: app.yml's text."""
    problems, seen = [], {}
    for part in sorted(parts):
        for suite in parts[part]:
            if suite in seen:
                problems.append(f"{suite} is in parts {seen[suite]} and {part}: it would run twice")
            seen[suite] = part
            homes = [f for f, text in sources.items()
                     if re.search(rf"^(?:@\S.*\s)?(?:final )?(?:struct|class|enum|actor) {suite}\b", text, re.M) and "@Test" in text]
            if len(homes) != 1:
                problems.append(f"{suite} (part {part}) is a suite in {len(homes)} files of {TARGET}, not 1: renamed or gone?")
    found = {}
    for m in re.finditer(r"^  ([\w-]+):\n((?:    .*\n|\s*\n)+)", app, re.M):
        part = re.search(r"^      UNIT_PART: \"(\d)\"", m.group(2), re.M)
        if part:
            found[m.group(1)] = part.group(1)
    if found != jobs:
        problems.append(f"app.yml's unit jobs run parts {found}, not {jobs}: a part no job runs is tests nobody runs")
    if set(jobs.values()) != {REST, *parts}:
        problems.append(f"the jobs run parts {sorted(set(jobs.values()))}, and the parts are {sorted({REST, *parts})}")
    return problems


def read():
    folder = os.path.join(ROOT, TARGET)
    sources = {}
    for base, _, names in os.walk(folder):
        for n in names:
            if n.endswith(".swift"):
                with open(os.path.join(base, n), encoding="utf-8") as f:
                    sources[os.path.relpath(os.path.join(base, n), folder)] = f.read()
    with open(os.path.join(ROOT, ".github", "workflows", "app.yml"), encoding="utf-8") as f:
        return sources, f.read()


def selftest():
    parts = {"2": ("A", "B"), "3": ("C",)}
    jobs = {"unit": "1", "unit-2": "2", "unit-3": "3"}
    job = lambda name, part: f'  {name}:\n    env:\n      UNIT_PART: "{part}"\n    steps: *unit-steps\n\n'
    app = "jobs:\n" + "".join(job(n, p) for n, p in jobs.items())
    sources = {"A.swift": "@Suite(.serialized) struct A {\n @Test func a() {} }", "BC.swift": "@Suite(.serialized)\nstruct B {\n @Test func b() {} }\nstruct C {}\n"}
    line = lambda suite: f"Test case '{suite}/a()' passed on 'Clone 1 of iPhone Duo' (0.1 seconds)\n"
    cases = [
        ("the parts as they should be", check(sources, app, parts, jobs), None),
        ("a suite in two parts", check(sources, app, {"2": ("A", "B"), "3": ("A",)}, jobs), "run twice"),
        ("a renamed suite", check({**sources, "A.swift": "struct AA { @Test func a() {} }"}, app, parts, jobs), "renamed or gone"),
        ("a part with no job", check(sources, app.replace(job("unit-3", "3"), ""), parts, jobs), "nobody runs"),
        ("two jobs with one part", check(sources, app.replace('UNIT_PART: "3"', 'UNIT_PART: "2"'), parts, jobs), "nobody runs"),
        ("a part that ran its suites", ran_problems("2", line("A") + line("B"), parts), None),
        ("a part that lost a suite", ran_problems("2", line("A"), parts), "B ran no test"),
        ("the rest, with a suite no part names", ran_problems("1", line("New"), parts), None),
        ("the rest, with another part's suite", ran_problems("1", line("New") + line("C"), parts), "part 3's"),
        ("nothing ran", ran_problems("1", "** TEST EXECUTE SUCCEEDED **", parts), "no test ran"),
    ]
    failed = 0
    for what, got, want in cases:
        ok = not got if want is None else any(want in g for g in got)
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else f": {got}"))
        failed += not ok
    rest = flags("1", parts)
    ok = rest[0] == f"-only-testing:{TARGET}" and {f.split("/")[1] for f in rest[1:]} == {
        f.split("/")[1] for p in parts for f in flags(p, parts)}
    print(("ok   " if ok else "FAIL ") + "part 1 skips exactly what the others run")
    return 1 if failed or not ok else 0


def main(argv):
    if argv[1:] == ["--selftest"]:
        return selftest()
    if argv[1:] == ["check"]:
        problems = check(*read())
    elif argv[1:2] == ["flags"] and len(argv) == 3:
        print("\n".join(flags(argv[2])))
        return 0
    elif argv[1:2] == ["ran"] and len(argv) == 4:
        with open(argv[3], encoding="utf-8", errors="replace") as f:
            problems = ran_problems(argv[2], f.read())
    else:
        print(__doc__)
        return 2
    for p in problems:
        print(f"::error title=Unit test parts::{p} (scripts/ci-unit-parts.py)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
