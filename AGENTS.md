# AGENTS.md

This file provides guidance to coding agents (Claude Code, Codex and Gemini) when working with code in this repository. `CLAUDE.md` is a symlink to it.

## Build Commands

`xcode-select` may point at the Command Line Tools; prefix `xcodebuild` with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if it fails to find Xcode.

```bash
# Build
xcodebuild -scheme Aikana -destination 'platform=macOS' build

# Run all tests (app tests and AikanaCore tests)
xcodebuild test -scheme Aikana -destination 'platform=macOS,arch=arm64'

# Run a single test class
xcodebuild test -scheme Aikana -destination 'platform=macOS,arch=arm64' -only-testing:AikanaCoreTests/AikanaCoreTests

# Engine only, without the Xcode project (fastest loop for AikanaCore work)
cd Packages/AikanaCore && swift test
cd Packages/AikanaCore && swift run aikana --version
cd Packages/AikanaCore && swift run aikana validate --config Examples/config.example.json5
cd Packages/AikanaCore && swift run aikana status --config Examples/config.example.json5

# Lint (never with --config: SwiftLint then ignores the configs in the test folders)
swiftlint lint

# Lint with auto-fix
swiftlint lint --fix

# Dead code analysis
periphery scan
```

SwiftLint: `.swiftlint-base.yml` and the `.swiftlint.yml` files in the test folders are shared copies; don't edit them here. Rules for this project go in the root `.swiftlint.yml`. Force unwraps, casts and tries are errors outside tests. Suppress one only on its line and with a reason: `// swiftlint:disable:next force_unwrapping - <reason>`.

## Architecture

macOS menu bar app (deployment target: macOS 15.3, Swift 6 language mode) on top of a local Swift package.

```
Aikana/                  The app: MenuBarExtra, SwiftUI views, notifications. No Dock icon (LSUIElement).
  App/                    Entry point
  Features/               Watch/ (WatchModel), StatusMenu/ (panel, list, footer), JobDetail/,
                          Notifications/ (SystemNotifier, PanelOpener), Updates/ (Updater, UpdateReminderView)
AikanaTests/             XCTest, hosted in the app
Packages/AikanaCore/     The engine
  Sources/AikanaCore/    Config/ (model, validating loader), Launchd/ (plist reader, launchctl parser, collector,
                          LaunchdAccess), Evaluation/ (Timetable, Evidence, JobEvaluator and its EvaluationPass
                          extensions, JobRecord, RunLog, History), Checks/ (HostAccess, LocalHost, CheckRunner
                          and its CheckPass+Log, CheckState, JobAssessor),
                          Watch/ (JobReport, JobWatch, WatchSession, StatusDocument, LogTail, Alert),
                          Remote/ (RemoteShell, RemoteCommands, RemoteHost, ShellQuoting),
                          Support/ (CommandRunner, PlainName, SystemUptime). Later: systemd and cron collectors
  Sources/AikanaCLI/     `aikana` command line tool (product name `aikana`)
  Tests/AikanaCoreTests/ XCTest
```

The Xcode project uses `PBXFileSystemSynchronizedRootGroup`: new files under `Aikana/` and `AikanaTests/` are included without editing the project file. The package picks up files under its `Sources/` and `Tests/` folders on its own.

The Xcode project also has an `AikanaCLI` tool target that compiles `Packages/AikanaCore/Sources/AikanaCLI` (a synchronized folder) against the `AikanaCore` product; the app copies it to `Contents/Helpers/aikana` and signs it on copy. `swift run aikana` builds the same sources through the package. `AikanaTests` checks that the helper is there and reports the app's version.

## Rules

- **AikanaCore is Foundation only.** No AppKit, SwiftUI or UserNotifications in it, and it never imports the app. It will be published as a separate package; keep its public API deliberate and documented.
- **Logic goes in AikanaCore, presentation in the app.** If it can be tested without a window, it belongs in the package.
- **Read-only.** Aikana observes jobs. Do not add code that starts, stops, loads, unloads or edits a job, a plist, a unit or a crontab.
- **Nothing personal in the repo.** No real host names, user names, paths or job names in sources, tests, fixtures or examples. Use made-up ones.
- **Every script run on another machine is in `RemoteCommands.swift`, and nowhere else.** Remote work goes through `RemoteShell`, which runs `ssh … -- <alias> /bin/sh` and sends the script on standard input; nothing from the config is ever on the command line the remote login shell reads. A config value enters a script only through `ShellQuoting.quote`. Scripts are POSIX sh, only read (except running a `command` check), start their output after an `aikana:begin` line (what the remote user's startup files print before it is dropped) and end by reporting a status after `aikana:` on a line of its own on stderr. Tools whose output is parsed are called by full path. A path that is not absolute is anchored with `./`, and a `~/` pattern is matched from inside the home folder, so no name from the machine is read as an option or a pattern. A new or changed script needs: tests that run it through real `/bin/sh` and `/bin/dash` against a temp folder (`RemoteHostTestCase`), with hostile names, and a row in the README table under "On other machines". Do not add ssh options beyond those in `RemoteShell.sshArguments` without listing them in the README.
- **A machine that cannot be reached is `hostOffline`; one that answers but cannot be relied on (clock off, unexpected answer) is `unknown`.** Neither is ever `missed`, `failed` or `ok`, and no checks run. Changes to offline handling need timeline tests in `JobEvaluatorHostTests`, including a machine that drops out of reach while awake: it must not hide a job that does not run, and a machine that was really off or asleep over a scheduled time must not be called `missed` for it. The time away counts from the last look that found the machine, not from the first that did not, and ends at the first look that can rely on it: an `unknown` machine is still away. Within one look a machine that stops answering is waited for once (`RemoteShell.forOneLook`).
- **Time is injected.** Schedule and evaluation logic takes the current time and its evidence as parameters; no `Date()` and no I/O inside it. A look takes a clock, not one time: each job is judged at the time read right after its own state (`JobWatch`), because a time from before would date a run that started in between too early. When this Mac slept while a job was being looked at, the machine and the job are asked again; the runs the scheduler showed before the sleep are kept (`JobAssessor.observe`), so that one of them never stands in for a run that was slept through. Changes to this need timelines in `JobWatchTimeTests`.
- **`JobEvaluator` decides every alert.** It is a pure function of the job, the evidence, the previous record, the time and the calendar. Any change to it needs a scenario test in `Tests/AikanaCoreTests/Evaluation/` written as a timeline (`Scenario`), and must keep these properties: the verdict is about the oldest scheduled time no run accounts for, so a stopped job turns `missed` once and stays `missed` (no flapping, however often it is scheduled); an absent run is `missed` only after its deadline and only if it was due while the job was loaded and being watched; scheduled times slept through count as one; the moment a grace period counts from is settled when a scheduled time is first found open, so a later wake never turns `missed` back into `waiting`, nor `failed` for a job judged by its checks alone; only a look that read the job (`JobRecord.lastReadAt`) shows that the machine was awake, so an offline or unreadable look never takes away the grace after a wake; a run in progress is a run; unreadable state or an unreadable timetable is `unknown`, never `ok`, `missed` or `failed`; evidence from the future is ignored; a failing check does not fail a job whose run still has time. The known limits are listed in the README under "Limits"; update that list when one is closed or a new one is found.
- **Checks reach the job's machine only through `HostAccess`.** `CheckRunner` never touches `FileManager` or `Process`; `LocalHost` does it for this Mac and `RemoteHost` for machines reached over SSH, so a check behaves the same everywhere. A check has three results, and "could not be carried out" is never reported as failed. Every check type needs tests for pass, fail and could-not-run, with the exact message. A passing check may claim to prove a run (`provesRunAt`) only with the time the proof is from; the evaluator credits the run at that time, never at "now".
- **`JobAssessor.assess` is the one way to look at a job.** It evaluates, runs the checks against the run the evaluation expects, and evaluates again. Commands that were waiting for a run which another check then proves are run at the same look, followed by one more evaluation, so no verdict on a run is given before every check has judged it. `JobWatch` is its only caller; the CLI and the app reach it through `WatchSession.round`, and nothing else calls `CheckRunner` or `JobEvaluator`.
- **`WatchSession.round` is one look at everything**: read the config, read the history, look at every job on every machine (`JobWatch`), save. The CLI and the app both call it and nothing else; the app's `WatchModel` only decides when, and turns the outcome into what is shown. What a view shows about a job comes from its `JobReport`; add a field there, with a test, before reaching into the engine from a view.
- **`AlertPlanner` decides what the user is told, once per incident.** It reads only the states the evaluator gave and keeps what was told in `JobRecord.alerted`. Only a round asked to `announce` runs it; the CLI never does, or it would use up what the app has yet to tell. The app turns its alerts into one `Announcement` per look and hands it to `SystemNotifier`; whether to tell at all (the menu switches) is the model's part. A new kind of alert needs planner tests for no-repeat, recovery and grouping.
- **Updates are the app's, through Sparkle.** Sparkle is a dependency of the app target only, never of AikanaCore. `Updater.forThisBuild` gives no updater in Debug builds or under XCTest. Its helpers run outside `CommandRunner`; that rule is for Aikana's own code. The feed URL in `Aikana/Info.plist` is shipped in every copy: do not move `appcast.xml`. Releases are made as described in `docs/RELEASING.md`.
- **The app never watches while it hosts tests.** `AikanaApp` does not start the model under XCTest, so a test run cannot read the user's jobs or write the user's history. `WatchModel` takes everything from outside through `WatchModel.Environment`; tests pass their own.
- **Try the app on scratch files.** Launch the built binary with `AIKANA_CONFIG` and `AIKANA_HISTORY` set, not against the user's own config and history. Without them a Debug build of the app reads the user's config but keeps its own history (`Aikana Dev/history.json`); `aikana status` still uses the installed app's.
- **Collectors gather, the evaluator judges.** A collector turns what it read into `Evidence` and never decides a `JobState` itself.
- **Not sandboxed, hardened runtime on.** Do not enable the App Sandbox.
- **The config is validated in one place.** `ConfigLoader` is the only way to get a `Config`, and it reports every problem with a path and a message written for a person. A new setting needs: the model, the parser, a test per rule with the exact message, and an entry in `Packages/AikanaCore/Examples/config.example.json5`. Unknown settings are errors.
- **Values that reach another program must stay one harmless word.** Host aliases, launchd labels and unit names may only contain letters, digits and a few listed punctuation characters, and may not start with `-`: they end up as arguments to `launchctl` and `ssh`, and ssh hands its command to a remote shell. Free text (paths, patterns, cron text) must be a single line. Do not loosen these without a test that shows the value is quoted safely where it is used.
- **Other programs are reached only through `CommandRunner`.** Never call `Process` elsewhere. Arguments are a list, never a shell string, and every command has a timeout. Tests use `FakeCommandRunner`.
- **Every command Aikana runs is listed in the README** ("What Aikana runs and reads"). Add to that list in the same change that adds a command.
- **`launchctl print` output is not a stable format.** `LaunchctlPrintParser` takes what it recognises and leaves the rest `nil`; it must never fail on an unknown line. When the format changes, capture real output from a throwaway `com.example.*` job, strip everything personal, add it under `Tests/AikanaCoreTests/Launchd/Fixtures/` and update the parser.
- **"Could not be read" is not "is broken".** A collector reports `unknown` with a reason when it cannot tell; it never guesses a job's state.
- **Tests are XCTest.** The command line target is named `AikanaCLI` so its module does not collide with the app module `Aikana` on a case-insensitive disk.

## Tasks

Tasks are GitHub issues in `jnersn/aikana`. Versions change only in a separate bump PR; feature and fix PRs do not touch them.
