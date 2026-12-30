import AikanaCore
import XCTest

/// A look at which one check proves the run that the commands were waiting for: they are run at that same look, so
/// the job is never called fine before all of its checks have judged the run.
final class JobAssessorProvenRunTests: JobAssessorTestCase {
    private let verify = Check.command(arguments: ["/usr/bin/verify"], timeout: 30)
    private let failure = CommandResult(exitCode: 1)

    func testAMissedJobWhoseLateRunFailsItsCommandIsNeverCalledFine() {
        let checks = [Check.fileAge(path: backup, maxAge: nil), verify]
        host.answerCommands(with: .success(failure))
        host.put("/backup/a.tar", modified: "2026-11-13 02:10")
        XCTAssertEqual(assess(at: "2026-11-14 02:31", checks, Scenario.loaded(runs: nil)).evaluation.state, .missed)
        XCTAssertEqual(host.commands, [])

        host.put("/backup/a.tar", modified: "2026-11-14 02:40")
        let assessment = assess(at: "2026-11-14 02:41", checks, Scenario.loaded(runs: nil))

        XCTAssertEqual(assessment.evaluation.state, .failed)
        XCTAssertEqual(assessment.evaluation.reason, "/usr/bin/verify exited with code 1")
        XCTAssertEqual(assessment.outcomes.map(\.result), [.passed, .failed("/usr/bin/verify exited with code 1")])
        XCTAssertEqual(record?.lastRun, TestClock.date("2026-11-14 02:40"))
        XCTAssertEqual(record?.transitions.suffix(2).map(\.state), [.missed, .failed])

        // The result is kept for the run: the next look does not ask again.
        XCTAssertEqual(assess(at: "2026-11-14 02:42", checks, Scenario.loaded(runs: nil)).evaluation.state, .failed)
        XCTAssertEqual(host.commands.count, 1)
    }

    /// The command comes first in the list, and passes: the job is fine at once, with every check carried out.
    func testAPassingCommandIsRunAtTheLookThatFindsTheProofWhateverTheOrder() {
        let checks = [verify, Check.fileAge(path: backup, maxAge: nil)]
        host.put("/backup/a.tar", modified: "2026-11-14 02:10")

        let assessment = assess(at: "2026-11-14 02:11", checks, Scenario.loaded(runs: nil))

        XCTAssertEqual(assessment.evaluation.state, .ok)
        XCTAssertEqual(assessment.outcomes.map(\.result), [.passed, .passed])
        XCTAssertEqual(host.commands, [["/usr/bin/verify"]])
    }

    func testALineInTheLogThatProvesTheRunHasTheCommandRunToo() {
        let checks = [Check.logPattern(path: "/tmp/job.log", contains: "done", notContains: nil), verify]
        host.answerCommands(with: .success(failure))
        host.put("/tmp/job.log", modified: "2026-11-13 02:10", contents: "done\n")
        XCTAssertEqual(assess(at: "2026-11-14 01:59", checks, Scenario.loaded(runs: nil)).evaluation.state, .failed)
        let before = host.commands.count
        XCTAssertEqual(assess(at: "2026-11-14 02:05", checks, Scenario.loaded(runs: nil)).evaluation.state, .waiting)
        XCTAssertEqual(host.commands.count, before)

        host.put("/tmp/job.log", modified: "2026-11-14 02:10", contents: "done\ndone\n")

        XCTAssertEqual(assess(at: "2026-11-14 02:11", checks, Scenario.loaded(runs: nil)).evaluation.state, .failed)
        XCTAssertEqual(host.commands.count, before + 1)
    }

    func testAnIntervalJobIsJudgedByItsCommandAtTheLookThatFindsTheProof() {
        let hourly = Timetable(interval: 3600)
        let checks = [Check.fileAge(path: backup, maxAge: nil), verify]
        host.answerCommands(with: .success(failure))
        record = nil
        XCTAssertEqual(assess(at: "2026-11-14 10:00", checks, Scenario.loaded(runs: nil, timetable: hourly)).evaluation.state, .waiting)
        XCTAssertEqual(host.commands, [])

        host.put("/backup/a.tar", modified: "2026-11-14 10:30")
        XCTAssertEqual(assess(at: "2026-11-14 10:31", checks, Scenario.loaded(runs: nil, timetable: hourly)).evaluation.state, .failed)
        XCTAssertEqual(assess(at: "2026-11-14 10:32", checks, Scenario.loaded(runs: nil, timetable: hourly)).evaluation.state, .failed)
        XCTAssertEqual(host.commands.count, 1)
    }

    /// The last run's result is only minutes old, but it says nothing about the run that has just been proven.
    func testTheResultForTheRunBeforeIsNotTakenForTheProvenOne() {
        let every5 = Timetable(interval: 300)
        let checks = [Check.fileAge(path: backup, maxAge: nil), verify]
        record = nil
        host.put("/backup/a.tar", modified: "2026-11-14 10:00")
        XCTAssertEqual(assess(at: "2026-11-14 10:01", checks, Scenario.loaded(runs: nil, timetable: every5), grace: 60).evaluation.state, .ok)
        XCTAssertEqual(assess(at: "2026-11-14 10:08", checks, Scenario.loaded(runs: nil, timetable: every5), grace: 60).evaluation.state, .missed)
        XCTAssertEqual(host.commands.count, 1)

        host.answerCommands(with: .success(failure))
        host.put("/backup/a.tar", modified: "2026-11-14 10:09")

        XCTAssertEqual(assess(at: "2026-11-14 10:10", checks, Scenario.loaded(runs: nil, timetable: every5), grace: 60).evaluation.state, .failed)
        XCTAssertEqual(host.commands.count, 2)
    }

    /// The file is from a run before the open one, so the command still waits.
    func testACommandGoesOnWaitingWhenTheProofIsForAnOlderRun() {
        let hourly = Timetable(calendarRules: [.init(minute: 0)])
        let checks = [Check.fileAge(path: backup, maxAge: nil), verify]
        record = nil
        assess(at: "2026-11-14 09:30", checks, Scenario.loaded(runs: nil, timetable: hourly))
        let before = host.commands.count
        host.put("/backup/a.tar", modified: "2026-11-14 10:05")

        let assessment = assess(at: "2026-11-14 11:10", checks, Scenario.loaded(runs: nil, timetable: hourly))

        XCTAssertEqual(assessment.evaluation.state, .waiting)
        XCTAssertEqual(assessment.outcomes.last?.result, .skipped("it is run once the job has run"))
        XCTAssertEqual(host.commands.count, before)
    }

    // MARK: - No proof

    /// No run has been due yet, and a file is missing. That fails the job, but shows no run for a command to judge.
    func testACommandIsNotRunWhenAnotherCheckFailsBeforeAnyRunWasDue() {
        let checks = [Check.fileAge(path: backup, maxAge: nil), verify]
        record = nil

        for moment in ["2026-11-14 12:00", "2026-11-14 12:01", "2026-11-14 12:02"] {
            let assessment = assess(at: moment, checks, Scenario.loaded(runs: nil))
            XCTAssertEqual(assessment.evaluation.state, .failed, moment)
            XCTAssertEqual(assessment.outcomes.last?.result, .skipped("it is run once the job has run"), moment)
        }

        XCTAssertNil(record?.lastRun)
        XCTAssertEqual(host.commands, [])
    }

    /// The proof is for the 10:00 run. The one due at 11:00 is still open, and it is the exit code of a run before that
    /// makes the job failed, not a run that the command could judge.
    func testACommandIsNotRunForAnOlderExitCodeWhileTheNextRunIsOpen() {
        let hourly = Timetable(calendarRules: [.init(minute: 0)])
        let checks = [Check.fileAge(path: backup, maxAge: nil), verify]
        let failedBefore = Scenario.loaded(runs: nil, exit: .code(1), timetable: hourly)
        record = nil
        host.put("/backup/a.tar", modified: "2026-11-14 09:10")
        assess(at: "2026-11-14 09:30", checks, Scenario.loaded(runs: nil, timetable: hourly))
        XCTAssertEqual(assess(at: "2026-11-14 10:31", checks, failedBefore).evaluation.state, .missed)
        let before = host.commands.count

        host.put("/backup/a.tar", modified: "2026-11-14 10:50")
        let assessment = assess(at: "2026-11-14 11:01", checks, failedBefore)

        XCTAssertEqual(assessment.evaluation.state, .failed)
        XCTAssertEqual(assessment.evaluation.reason, "its last run exited with code 1")
        XCTAssertEqual(assessment.evaluation.expectedRun, TestClock.date("2026-11-14 11:00"))
        XCTAssertEqual(host.commands.count, before)
    }

    /// Yesterday's run failed and today's is late. The job is failed all the while, but the command has no new run to
    /// judge yet. A result from before the run must not be taken for the run's own.
    func testACommandWaitsForALateRunAlsoWhenTheLastOneExitedWithAnError() {
        host.answerCommands(with: .success(CommandResult(exitCode: 0)))
        assess(at: "2026-11-14 01:59", [verify], Scenario.loaded(runs: 3, exit: .code(1)))
        let before = host.commands.count

        for moment in ["2026-11-14 02:05", "2026-11-14 02:09"] {
            let assessment = assess(at: moment, [verify], Scenario.loaded(runs: 3, exit: .code(1)))
            XCTAssertEqual(assessment.evaluation.state, .failed, moment)
            XCTAssertEqual(assessment.evaluation.reason, "its last run exited with code 1", moment)
            XCTAssertEqual(assessment.outcomes.map(\.result), [.skipped("it is run once the job has run")], moment)
        }
        XCTAssertEqual(host.commands.count, before)

        // It runs at 02:10 and exits cleanly, but what it left behind is not right.
        host.answerCommands(with: .success(failure))
        for moment in ["2026-11-14 02:11", "2026-11-14 02:12"] {
            let assessment = assess(at: moment, [verify], Scenario.loaded(runs: 4))
            XCTAssertEqual(assessment.evaluation.state, .failed, moment)
            XCTAssertEqual(assessment.evaluation.reason, "/usr/bin/verify exited with code 1", moment)
        }
        XCTAssertEqual(host.commands.count, before + 1)
    }

    /// The same, where a file is what shows the late run: the command is run at that look.
    func testAProofHasTheCommandRunAlsoWhenTheLastRunExitedWithAnError() {
        let checks = [Check.fileAge(path: backup, maxAge: nil), verify]
        host.put("/backup/a.tar", modified: "2026-11-13 02:10")
        assess(at: "2026-11-14 01:59", checks, Scenario.loaded(runs: nil, exit: .code(1)))
        let before = host.commands.count
        assess(at: "2026-11-14 02:05", checks, Scenario.loaded(runs: nil, exit: .code(1)))
        XCTAssertEqual(host.commands.count, before)

        host.answerCommands(with: .success(failure))
        host.put("/backup/a.tar", modified: "2026-11-14 02:10")
        let assessment = assess(at: "2026-11-14 02:11", checks, Scenario.loaded(runs: nil))

        XCTAssertEqual(assessment.evaluation.state, .failed)
        XCTAssertEqual(assessment.outcomes.map(\.result), [.passed, .failed("/usr/bin/verify exited with code 1")])
        XCTAssertEqual(host.commands.count, before + 1)
    }

    /// With no scheduled run open, a failed exit does not hold the command back: it judges the run that failed.
    func testACommandStillJudgesARunThatExitedWithAnError() {
        let assessment = assess(at: "2026-11-14 02:05", [verify], Scenario.loaded(runs: 4, exit: .code(1)))

        XCTAssertEqual(assessment.evaluation.state, .failed)
        XCTAssertEqual(assessment.outcomes.map(\.result), [.passed])
        XCTAssertEqual(host.commands.count, 1)
    }
}
