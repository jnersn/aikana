import AikanaCore
import XCTest

/// Looks during which time passes: scheduled times go by and this Mac falls asleep between two answers.
final class JobWatchTimeTests: WatchTestCase {
    /// This Mac's clock and last wake, moved by the test while a look is under way.
    private final class Moment: @unchecked Sendable {
        private let lock = NSLock()
        private var time = TestClock.date("2026-11-13 22:00")
        private var woke = TestClock.date("2026-11-13 08:00")

        var now: Date { lock.withLock { time } }
        var uptime: JobWatch.Uptime { lock.withLock { JobWatch.Uptime(awakeSince: woke, bootedAt: nil) } }

        func set(_ text: String, awakeSince: String? = nil) {
            lock.withLock {
                time = TestClock.date(text)
                woke = awakeSince.map { TestClock.date($0) } ?? woke
            }
        }
    }

    private let target = "gui/501/com.example.exit-3"
    private let moment = Moment()
    private var history = History()

    override func setUpWithError() throws {
        try super.setUpWithError()
        try addFailingAgent()
        watch = makeWatch { _ in RemoteShell(runner: ProcessCommandRunner(), executable: "/usr/bin/false", arguments: []) }
        runner.answer(target, output: Self.printed(runs: 5))
    }

    func testARunThatStartsDuringTheLookCountsForItsScheduledTime() throws {
        try look(at: "2026-11-14 01:58")
        let (runner, moment, target) = (runner!, moment, target)
        // The look begins just before 02:00 and gets to the job just after.
        runner.whileRunning { _ in
            moment.set("2026-11-14 02:01")
            runner.answer(target, output: Self.printed(runs: 6))
        }

        XCTAssertEqual(try look(at: "2026-11-14 01:59").state, .ok)
        runner.whileRunning { _ in }

        XCTAssertEqual(history.jobs["report"]?.lastEvaluatedAt, TestClock.date("2026-11-14 02:01"))
        XCTAssertNil(history.jobs["report"]?.extraRunSeenAt)
        XCTAssertEqual(try look(at: "2026-11-14 02:02").state, .ok)
        XCTAssertEqual(try look(at: "2026-11-14 03:00").state, .ok)
    }

    func testARunMadeUpForAfterASleepInTheMiddleOfALookCounts() throws {
        try look(at: "2026-11-13 22:59")
        sleepDuringTheFirstCommand(runsAfterwards: 6)

        XCTAssertEqual(try look(at: "2026-11-13 23:00").state, .ok)

        XCTAssertEqual(try look(at: "2026-11-14 08:01").state, .ok)
        XCTAssertEqual(try look(at: "2026-11-14 09:00").state, .ok)
    }

    /// The run of Friday was counted, then the Mac slept through Saturday's time, and no run made up for that one.
    /// Friday's run must not be taken for it, wherever in the look the sleep came.
    func testARunSeenBeforeASleepInTheMiddleOfALookDoesNotStandInForTheOneSleptThrough() throws {
        for sleepsDuringChecks in [false, true] {
            history = History()
            moment.set("2026-11-13 01:00", awakeSince: "2026-11-12 08:00")
            runner.answer(target, output: Self.printed(runs: 5))
            let job = sleepsDuringChecks ? Self.jobWithCheck : Self.failingAgentJob
            try look(at: "2026-11-13 01:59", job: job)
            runner.answer(target, output: Self.printed(runs: 6))
            let moment = moment
            let sleep: @Sendable () -> Void = { moment.set("2026-11-14 08:00", awakeSince: "2026-11-14 07:59") }
            if sleepsDuringChecks {
                host.duringNextCheck(sleep)
            } else {
                let first = runner.calls.count + 1
                runner.whileRunning { if $0 == first { sleep() } }
            }

            XCTAssertEqual(try look(at: "2026-11-13 02:01", job: job).state, .waiting, "during checks: \(sleepsDuringChecks)")
            runner.whileRunning { _ in }

            XCTAssertEqual(history.jobs["report"]?.lastRun, TestClock.date("2026-11-13 02:00"))
            XCTAssertEqual(try look(at: "2026-11-14 08:29", job: job).state, .waiting)
            XCTAssertEqual(try look(at: "2026-11-14 09:00", job: job).state, .missed)
        }
    }

    /// A look that a sleep cuts in two during the checks knows what two looks would, one on each side of the sleep.
    /// That holds for a job that was never looked at before too.
    func testALookCutInTwoByASleepComesToWhatTwoLooksWould() throws {
        host.put("/reports/a.md", modified: "2026-11-13 02:00")
        let job = """
            { id: 'report', source: { launchd: 'com.example.exit-3' }, checks: [ { type: 'file-age', path: '/reports/*.md', maxAge: '9d' } ] }
            """
        for (isWatched, runsAfterwards) in [(true, 5), (true, 6), (false, 5), (false, 6)] {
            var outcomes: [[JobState]] = []
            var records: [JobRecord] = []
            for isCutInTwo in [true, false] {
                history = History()
                runner.answer(target, output: Self.printed(runs: 5))
                moment.set("2026-11-13 21:00", awakeSince: "2026-11-13 08:00")
                if isWatched {
                    try look(at: "2026-11-13 22:00", job: job)
                }
                let (runner, moment, target) = (runner!, moment, target)
                let sleep: @Sendable () -> Void = {
                    moment.set("2026-11-14 08:00", awakeSince: "2026-11-14 07:59")
                    runner.answer(target, output: Self.printed(runs: runsAfterwards))
                }
                if isCutInTwo {
                    host.duringNextCheck(sleep)
                }
                var report = try look(at: "2026-11-13 23:00", job: job)
                if isCutInTwo {
                    XCTAssertEqual(report.changed, !isWatched || report.state != .waiting)
                } else {
                    sleep()
                    report = try look(at: "2026-11-14 08:00", job: job)
                }
                records.append(try XCTUnwrap(history.jobs["report"]))
                outcomes.append([report.state, try look(at: "2026-11-14 08:29", job: job).state, try look(at: "2026-11-14 09:00", job: job).state])
            }
            let expected: [JobState] = runsAfterwards == 6 ? [.ok, .ok, .ok] : [.waiting, .waiting, .missed]
            let message = "watched before: \(isWatched), runs afterwards: \(runsAfterwards)"
            XCTAssertEqual(outcomes, [expected, expected], message)
            XCTAssertEqual(records[0].watchingSince, records[1].watchingSince, message)
            XCTAssertEqual(records[0].lastRun, records[1].lastRun, message)
            XCTAssertEqual(records[0].lastRunCount, records[1].lastRunCount, message)
            XCTAssertEqual(records[0].openRunGraceFrom, records[1].openRunGraceFrom, message)
        }
    }

    /// Two times slept through together are made up for by one run. A second sleep, in the middle of the look after
    /// that wake, must not make them look like two times that each needed a run.
    func testTimesSleptThroughTogetherStayOneWhenTheMacSleepsAgainDuringTheLook() throws {
        moment.set("2026-11-13 21:00", awakeSince: "2026-11-13 08:00")
        try look(at: "2026-11-13 22:00")
        runner.answer(target, output: Self.printed(runs: 6))
        let (moment, first) = (moment, runner.calls.count + 1)
        runner.whileRunning { if $0 == first { moment.set("2026-11-15 09:00", awakeSince: "2026-11-15 08:59") } }
        moment.set("2026-11-15 08:00", awakeSince: "2026-11-15 07:59")

        XCTAssertEqual(try look(at: "2026-11-15 08:00").state, .ok)
        XCTAssertEqual(try look(at: "2026-11-15 10:00").state, .ok)
    }

    /// A run started by hand and counted before the sleep is not the one that was slept through either.
    func testARunStartedByHandBeforeASleepInTheMiddleOfALookDoesNotStandIn() throws {
        try look(at: "2026-11-13 22:58", job: Self.jobWithCheck)
        runner.answer(target, output: Self.printed(runs: 6))
        let moment = moment
        host.duringNextCheck { moment.set("2026-11-14 08:00", awakeSince: "2026-11-14 07:59") }

        XCTAssertEqual(try look(at: "2026-11-13 23:00", job: Self.jobWithCheck).state, .waiting)
        XCTAssertEqual(try look(at: "2026-11-14 09:00", job: Self.jobWithCheck).state, .missed)
    }

    /// What was read before the sleep is kept, but not a verdict reached without the checks: a job that failed by
    /// its check and still does has no news.
    func testASleepDuringTheChecksIsNoNewsForAJobThatStillFails() throws {
        host.answerCommands(with: .success(CommandResult(exitCode: 1)))
        try look(at: "2026-11-13 01:59", job: Self.jobWithCheck)
        runner.answer(target, output: Self.printed(runs: 6))
        XCTAssertEqual(try look(at: "2026-11-13 02:01", job: Self.jobWithCheck).state, .failed)
        let moment = moment
        host.duringNextCheck { moment.set("2026-11-13 14:00", awakeSince: "2026-11-13 13:59") }

        let report = try look(at: "2026-11-13 12:00", job: Self.jobWithCheck)

        XCTAssertEqual(report.state, .failed)
        XCTAssertFalse(report.changed)
        XCTAssertEqual(report.transitions.map(\.state), [.failed])
    }

    func testARunNotMadeUpForYetHasItsGraceFromTheWakeInTheMiddleOfALook() throws {
        try look(at: "2026-11-13 22:59")
        sleepDuringTheFirstCommand(runsAfterwards: 5)

        XCTAssertEqual(try look(at: "2026-11-13 23:00").state, .waiting)

        XCTAssertEqual(try look(at: "2026-11-14 08:29").state, .waiting)
        XCTAssertEqual(try look(at: "2026-11-14 08:30").state, .missed)
    }

    func testAJobIsReadAgainAfterASleepButNotForever() throws {
        try look(at: "2026-11-13 22:59")
        let before = runner.calls.count
        sleepDuringTheFirstCommand(runsAfterwards: 6)
        try look(at: "2026-11-13 23:00")
        XCTAssertEqual(runner.calls.count, before + 2)

        // A Mac that falls asleep at every attempt.
        let (moment, start) = (moment, runner.calls.count)
        runner.whileRunning { count in
            let hour = 10 + count - start
            moment.set("2026-11-14 \(hour):01", awakeSince: "2026-11-14 \(hour):00")
        }
        XCTAssertEqual(try look(at: "2026-11-14 10:00").state, .ok)
        XCTAssertEqual(runner.calls.count, start + 3)
    }

    // MARK: - Another machine

    func testAMachineAskedAcrossASleepIsNotTakenToHaveItsClockOff() throws {
        let moment = moment
        let facts = "Darwin\n501\n/Users/example\n\(Int(TestClock.date("2026-11-14 08:00").timeIntervalSince1970))\n\n\n\n"
        let shell = SleepingShell(moment: { moment.set("2026-11-14 08:00") }, answers: [.success(Self.reply(facts))])
        watch = makeWatch { _ in RemoteShell(runner: shell, executable: "/usr/bin/ssh", arguments: []) }

        let report = try look(at: "2026-11-13 23:00", job: Self.remoteJob)

        // It was reached and could be relied on: its job is judged.
        XCTAssertEqual(report.state, .waiting, report.reason)
    }

    func testAMachineLostToASleepIsAskedAgainAfterTheWake() throws {
        let moment = moment
        let facts = "Darwin\n501\n/Users/example\n\(Int(TestClock.date("2026-11-14 08:00").timeIntervalSince1970))\n\n\n\n"
        let shell = SleepingShell(
            moment: { moment.set("2026-11-14 08:00", awakeSince: "2026-11-14 07:59") },
            answers: [.success(CommandResult(exitCode: 255, errorOutput: "ssh: connection lost\n")), .success(Self.reply(facts))]
        )
        watch = makeWatch { _ in RemoteShell(runner: shell, executable: "/usr/bin/ssh", arguments: []) }

        let report = try look(at: "2026-11-13 23:00", job: Self.remoteJob)

        // It was reached and could be relied on: its job is judged.
        XCTAssertEqual(report.state, .waiting, report.reason)
    }

    // MARK: - Helpers

    private static let jobWithCheck = """
        { id: 'report', source: { launchd: 'com.example.exit-3' }, checks: [ { type: 'command', run: ['/usr/bin/true'] } ] }
        """

    private static let remoteJob = """
        { id: 'far', host: 'studio', schedule: { every: '1h' }, checks: [ { type: 'command', run: ['/usr/bin/true'] } ] }
        """

    /// Answers scripts in turn, the last answer for all that follow; this Mac sleeps during the first.
    private final class SleepingShell: CommandRunner, @unchecked Sendable {
        private let lock = NSLock()
        private let moment: @Sendable () -> Void
        private var answers: [Result<CommandResult, CommandError>]
        private var hasSlept = false

        init(moment: @escaping @Sendable () -> Void, answers: [Result<CommandResult, CommandError>]) {
            self.moment = moment
            self.answers = answers
        }

        func run(_ executable: String, arguments: [String], input: Data?, timeout: TimeInterval) throws(CommandError) -> CommandResult {
            let answer = lock.withLock {
                if !hasSlept {
                    hasSlept = true
                    moment()
                }
                return answers.count > 1 ? answers.removeFirst() : answers[0]
            }
            return try answer.get()
        }
    }

    private static func reply(_ output: String) -> CommandResult {
        CommandResult(exitCode: 0, output: "aikana:begin\n" + output, errorOutput: "aikana:ok\n")
    }

    private static func printed(runs: Int) -> String {
        LaunchdFixture.agentExit3.text
            .replacingOccurrences(of: "runs = 1", with: "runs = \(runs)")
            .replacingOccurrences(of: "last exit code = 3", with: "last exit code = 0")
    }

    private func makeWatch(remoteShell: @escaping @Sendable (String) -> RemoteShell) -> JobWatch {
        let moment = moment
        return JobWatch(
            collector: LaunchdCollector(runner: runner, locations: [LaunchdSearchLocation(directory: agents, domain: .user(id: 501))]),
            host: host,
            uptime: { moment.uptime },
            remoteShell: remoteShell
        )
    }

    /// The Mac sleeps from 23:00 to 07:59, after the scheduler counted the runs and before the look goes on.
    /// From then on the scheduler counts this many runs.
    private func sleepDuringTheFirstCommand(runsAfterwards runs: Int) {
        let (runner, moment, target) = (runner!, moment, target)
        let first = runner.calls.count + 1
        runner.whileRunning { count in
            if count == first {
                moment.set("2026-11-14 08:00", awakeSince: "2026-11-14 07:59")
            } else {
                runner.answer(target, output: Self.printed(runs: runs))
            }
        }
    }

    @discardableResult
    private func look(at time: String, job: String = WatchTestCase.failingAgentJob) throws -> JobReport {
        moment.set(time)
        let config = try ConfigFixture.load(Self.configText(jobs: job, hosts: "{ id: 'studio', ssh: 'studio-mac' }"))
        let moment = moment
        return try XCTUnwrap(watch.look(at: config, history: &history, clock: { moment.now }, calendar: calendar).first)
    }
}
