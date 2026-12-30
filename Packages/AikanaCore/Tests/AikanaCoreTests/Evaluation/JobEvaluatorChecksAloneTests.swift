import AikanaCore
import XCTest

/// Jobs with no scheduler to ask, through sleeps: a sleep gives a run its time, and a wake never takes back a failure.
final class JobEvaluatorChecksAloneTests: XCTestCase {
    private let daily = Schedule.daily(at: TimeOfDay(hour: 2, minute: 0)!) // swiftlint:disable:this force_unwrapping
    private let hourly = Schedule.every(3600)

    // MARK: - Scheduled times

    func testAFailedJobStaysFailedThroughEveryLaterWake() {
        let job = Scenario(source: nil, schedule: daily)
        XCTAssertEqual(look(job, "2026-11-14 02:10", passes: false), .waiting)
        XCTAssertEqual(look(job, "2026-11-14 02:31", passes: false), .failed)

        XCTAssertEqual(look(job, "2026-11-14 08:01", passes: false, awakeSince: "2026-11-14 08:00"), .failed)
        XCTAssertEqual(look(job, "2026-11-14 13:01", passes: false, awakeSince: "2026-11-14 13:00"), .failed)
        XCTAssertEqual(job.record?.transitions.map(\.state), [.failed])

        XCTAssertEqual(look(job, "2026-11-14 13:02", passes: true, awakeSince: "2026-11-14 13:00"), .ok)
    }

    func testARunSleptThroughHasItsGraceFromTheFirstWakeOnly() {
        let job = Scenario(source: nil, schedule: daily)
        XCTAssertEqual(look(job, "2026-11-13 22:59", passes: true), .ok)

        XCTAssertEqual(look(job, "2026-11-14 08:01", passes: false, awakeSince: "2026-11-14 08:00"), .waiting)
        XCTAssertEqual(look(job, "2026-11-14 08:21", passes: false, awakeSince: "2026-11-14 08:20"), .waiting)
        XCTAssertEqual(look(job, "2026-11-14 08:31", passes: false, awakeSince: "2026-11-14 08:20"), .failed)
        // The next scheduled time is a new run.
        XCTAssertEqual(look(job, "2026-11-15 02:01", passes: false, awakeSince: "2026-11-14 08:20"), .waiting)
        XCTAssertEqual(look(job, "2026-11-15 02:31", passes: false, awakeSince: "2026-11-14 08:20"), .failed)
    }

    // MARK: - An interval

    func testAFailedIntervalJobStaysFailedThroughEveryLaterWake() {
        let job = Scenario(source: nil, schedule: hourly)
        XCTAssertEqual(look(job, "2026-11-13 20:00", passes: false), .waiting)
        XCTAssertEqual(look(job, "2026-11-13 21:31", passes: false), .failed)

        XCTAssertEqual(look(job, "2026-11-14 08:01", passes: false, awakeSince: "2026-11-14 08:00"), .failed)
        XCTAssertEqual(look(job, "2026-11-14 13:01", passes: false, awakeSince: "2026-11-14 13:00"), .failed)
    }

    func testAnIntervalJobThatWasFineHasAWholeIntervalAfterASleepButNotAfterEachOne() {
        let job = Scenario(source: nil, schedule: hourly)
        look(job, "2026-11-13 20:00", passes: true)
        XCTAssertEqual(look(job, "2026-11-13 22:59", passes: true), .ok)

        // Its file is as old as the sleep was long. It has until 09:30, awake for one interval and the grace.
        XCTAssertEqual(look(job, "2026-11-14 08:01", passes: false, awakeSince: "2026-11-14 08:00"), .waiting)
        XCTAssertEqual(look(job, "2026-11-14 09:00", passes: false, awakeSince: "2026-11-14 08:00"), .waiting)
        // Asleep from 09:00 to 12:00: half an hour is left.
        XCTAssertEqual(look(job, "2026-11-14 12:29", passes: false, awakeSince: "2026-11-14 12:00"), .waiting)
        XCTAssertEqual(look(job, "2026-11-14 12:31", passes: false, awakeSince: "2026-11-14 12:00"), .failed)
        XCTAssertEqual(look(job, "2026-11-14 15:01", passes: false, awakeSince: "2026-11-14 15:00"), .failed)
    }

    /// Looks that could not reach the machine, or could not carry out the check, do not make a failed job wait again,
    /// nor take the time after a wake from one that was fine.
    func testLooksInVainBeforeTheWakeChangeNothing() {
        for (wasFine, expected) in [(true, JobState.waiting), (false, .failed)] {
            for inVain in [
                Evidence(hostReachable: false, hostProblem: "studio cannot be reached"),
                Evidence(checks: [CheckOutcome(result: .couldNotRun("permission denied"))])
            ] {
                let job = Scenario(source: nil, schedule: hourly)
                look(job, "2026-11-13 20:00", passes: true)
                XCTAssertEqual(look(job, "2026-11-13 22:00", passes: wasFine), wasFine ? .ok : .failed)
                job.evaluate(at: "2026-11-13 22:01", inVain)

                XCTAssertEqual(look(job, "2026-11-14 08:01", passes: false, awakeSince: "2026-11-14 08:00"), expected)
            }
        }
    }

    /// A record from before the start of the stretch was kept: a job that was waiting after a wake goes on waiting.
    func testAWaitUnderWayInAnOlderRecordIsKept() {
        for (state, expected) in [(JobState.waiting, JobState.waiting), (.failed, .failed)] {
            let job = Scenario(source: nil, schedule: hourly)
            job.record = JobRecord(
                watchingSince: TestClock.date("2026-11-10 12:00"),
                timetable: Timetable(schedule: hourly),
                state: state,
                lastEvaluatedAt: TestClock.date("2026-11-14 08:10")
            )
            XCTAssertEqual(look(job, "2026-11-14 08:11", passes: false, awakeSince: "2026-11-14 08:00"), expected)
        }
    }

    /// The same for a scheduled time: the grace that was running from the wake goes on, and runs out when it would have.
    func testAGraceUnderWayInAnOlderRecordIsKept() {
        for (state, expected) in [(JobState.waiting, JobState.waiting), (.ok, .waiting), (.failed, .failed)] {
            let job = Scenario(source: nil, schedule: daily)
            job.record = JobRecord(
                watchingSince: TestClock.date("2026-11-10 12:00"),
                timetable: Timetable(schedule: daily),
                state: state,
                lastEvaluatedAt: TestClock.date("2026-11-14 08:10")
            )
            XCTAssertEqual(look(job, "2026-11-14 08:11", passes: false, awakeSince: "2026-11-14 08:00"), expected, "\(state)")
            XCTAssertEqual(look(job, "2026-11-14 08:30", passes: false, awakeSince: "2026-11-14 08:00"), expected, "\(state)")
            XCTAssertEqual(look(job, "2026-11-14 08:31", passes: false, awakeSince: "2026-11-14 08:00"), .failed, "\(state)")
            XCTAssertEqual(look(job, "2026-11-14 13:01", passes: false, awakeSince: "2026-11-14 13:00"), .failed, "\(state)")
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func look(_ job: Scenario, _ moment: String, passes: Bool, awakeSince: String = "2026-11-13 09:00") -> JobState {
        let check = CheckOutcome(result: passes ? .passed : .failed("the newest report is too old"))
        return job.evaluate(at: moment, Evidence(awakeSince: TestClock.date(awakeSince), checks: [check])).state
    }
}
