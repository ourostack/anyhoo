# Anyhoo agent notes

## Delivery

- Trunk-based. Each proven change ships as its own small pull request from `main`, opened after review and validation with auto-merge on, and merges on green ([prs-merge-within-30-minutes](https://github.com/ourostack/.github/blob/main/agents/prs-merge-within-30-minutes.md)). There is no merge order: a pull request waits on another only when it can't build without it.
- Merge as fast as possible; 30 minutes past green is the outer alarm, not the goal. Rebase it, fix it and merge it, or close it with a one-line reason and an issue for whatever is still worth doing.
- Don't stack fixes on a branch under review. A new finding during review is its own pull request, unless it's a defect in that pull request's own change.

## Interfaces follow Ouro UI

**[Interfaces follow Ouro UI](https://github.com/ourostack/.github/blob/main/agents/interfaces-follow-ouro-ui.md).** Every screen a person uses is built from Ouro HX, every door an agent uses is declared once with `ouro-actions` and checked by the Ouro AX X-ray in CI, Ouro is taken from its release tags (never copied by hand) and kept within a day of them, and what Ouro lacks is fixed in Ouro first.

**[Privacy notices and terms](https://github.com/ourostack/.github/blob/main/agents/privacy-and-terms.md).** Read it before you write or change a policy: lasting promises and kinds of data, short, and never more privacy than there is, so people rarely have to hear that it changed.

<!-- ouro-ui:bar -->
**The bar, for people and agents alike** ([design craft](https://ui.ouroboros.bot/docs/design-craft/#the-bar)): would the people who made the Mac and the iPhone ship it? Whenever you scope or design something a person or an agent meets (a screen, a menu, a setting, a command, an action, a tool, a line of output):

1. Start from the jobs people do, in their words. Read a reference product's items, a service's functions or an API's fields as evidence of jobs, never as the list to build.
2. Make the first cut restraint: for each thing, name the job it serves and ask what breaks if it goes; if nothing does, leave it out and say why. Give each job one way in, not one per item or function, and extend the one that exists before adding another.
3. Build what is left well, the basics people use daily among it, for the person and for agents, with a result that says what it did.
4. Write how fresh people or fresh agents doing a real job will prove it, and rerun them after each small change.
5. Before you show a scope or design, follow the [`the-bar` skill](.agents/skills/the-bar/SKILL.md): a fresh agent that didn't write it checks every item against these steps, and you fix what it finds.
6. Never write a page's own layout: start from [Ouro UI's start](https://ui.ouroboros.bot/docs/installing/#start-a-new-app), whose page brings its column, margins and type, and give it your brand through tokens. Before you open a pull request, run [Ouro check](https://ui.ouroboros.bot/docs/guardrails/#the-screen-check) on every page you touched, at a phone's sizes first, and fix what it finds instead of waiving it.

**Asked to create a new app, site or service, separate from this repository's own?** Open [what a new app starts with](https://github.com/ourostack/.github/blob/main/agents/new-app-stack.md) before you answer. In your first reply, name the choices it lists and say which of them, if any, it marks as still open, even if you also have to ask what the app does or where it goes; leave out only the parts you know it won't have. A new app doesn't take this repository's stack by default. Running, changing or splitting up what is already here isn't a new app.
<!-- /ouro-ui:bar -->

## CI

How CI works (what a pull request, the merge queue and `main` each run, the shards, the TestFlight gate, the tree proof and the shots) is in [CONTRIBUTING.md](CONTRIBUTING.md). The rules:

- **Run `bash scripts/ci-offline.sh` before you push a change to `scripts/`, `.github/` or a Swift test.** It runs every step of `CI scripts, offline`, read from your checkout's `app.yml`, here in about 5 min with no simulator, and names each step that fails; CI runs the same job and `GatefoldCore tests` reports it, so a break it catches otherwise costs a round trip.
- **Watch a run with `scripts/gh-watch-run.sh RUN_ID --repo ourostack/anyhoo`, not a loop of your own.** It makes one `gh api` call per poll, at least 3 min apart, and sleeps out a rate limit. Read a run's jobs only after it reports a change. A scan that reads many runs or jobs caches every response on disk, starts only with more than 5,000 core calls left (the lower of `gh api rate_limit` and a response's `x-ratelimit-remaining`; they differ) and stops below 3,000.
- **[Scratch runs end green](https://github.com/ourostack/.github/blob/main/agents/scratch-runs-end-green.md).** A workflow on a never-merged branch (`jank-hunt/…`, `probe/…`) puts `continue-on-error: true` on every job and writes its verdict to the step summary and an artifact, because every red run emails Ari; a before/after proof's `before` leg still fails its steps, but the run ends green. Delete the branch once its result is read. A probe that runs tests ends with `python3 -I scripts/ci-failures.py --report failures.md <bundle>` under `if: always()` and uploads `failures.md`.
- **Red `main` has an owner.** The Anyhoo agent (a6b161f63fcc3159d) fixes it, or reverts the change that turned it red, before its next app pull request, and files an issue for a random red before any rerun. If the agent that merged the change is still working, it does the fix and the Anyhoo agent sees it through. A red `main` counts on the PR clock, like a pull request over its time. Bisect a red run's `Merges this run covers` with probes of the failing shard only, never a full run.
- **Shards hold 25 to 45 min of tests**; each spends 9 on setup (#1494). A new UI test goes in a catch-all shard (one with `skip:`); past 45 min, move tests to its group's shortest, or add one; a test that alone takes longer than about 6 min runs on `main` only; split it into shorter tests to bring it back to pull requests. After adding or removing a test, run `python3 -I scripts/ci-shards.py write` and add the test's slowest pass to its file (`scripts/ci-shards/README.md`). A shard that hits its limit is a red to fix at its cause, never a limit to raise.
- **Keep the pull-request lists (`pr_tests`) small.** They run only on a pull request that changes what App's macOS jobs run, and each smoke shard's is the canary before the full suite; a test earns a place only when it catches a break `main` would otherwise find an hour later.
- **Simulator jobs test the one build.** Never add `xcodebuild test` from source to a simulator job: it downloads `Build for testing` and runs `test-without-building`.
- **Run the tests you pick on GitHub. If a simulator must start on a Mac of ours, use `sim-boot`, never `simctl boot`** ([how](CONTRIBUTING.md#run-the-tests-you-pick)).
- **Every required check reports on every pull request.** A check that doesn't apply skips with a job-level `if:`, which reports success. A sharded check (`iPad (...)`, `Duo (the reviewers' checks)`, `Build and unit-test the app`) is a gate job with `if: always()` that is green only when every shard passed, or when only Markdown changed. Never gate a required check with a workflow-level `paths` or `paths-ignore` (gatefold#42). When a required check is added to the branch protection, add it to `.github/required-checks.txt`.
- **Never cancel a run in progress on `main`.** One runs, one waits, and a newer push replaces the waiting one, which shows as cancelled.

## Ouro Feel

- **A jank report is first a missing Feel check.** When a person reports jank (a flicker, a jump, a lost place, something covered or under the status bar), first write the Ouro Feel check that would have caught it and see it fail in CI; then fix the app so it passes. If no Feel check covers the report, add it to Ouro UI for Apple ([ourostack/ouro-ui-apple](https://github.com/ourostack/ouro-ui-apple), its `docs/ouro-feel/README.md`) with a fixture page that has the bug, then use it here.
- `GatefoldUITests/FeelReaderUITests.swift` runs Feel over the reader on the iPhone Duo: folded, open in portrait and open on its side, each in scroll and paged mode (shards `duo-scroll` and `duo-feel-open`; the open one moves the hinge through Device Hub, `hinge: true`). Each test checks that nothing moves with no input, nothing covers the text, everything lies inside the window, and stray input keeps the place. A red the app still has is a mark in `FeelReaderUITests.known` naming its issue (an expected failure, never a skip); a strict mark fails once the check passes, so the fix removes it. A new reading mode or posture gets its test here.
- Build 39 shipped jank that no test caught, because the UI tests never linked OuroFeel (Ari, 2026-11-15).
