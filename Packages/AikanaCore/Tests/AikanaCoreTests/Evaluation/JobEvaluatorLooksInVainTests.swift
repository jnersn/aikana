import AikanaCore
import XCTest

/// Looks that did not reach the machine. They say nothing about it, so they do not show that it was awake.
final class JobEvaluatorLooksInVainTests: XCTestCase {
    private func offline(mayBeOffline: Bool = false) -> Evidence {
        Evidence(hostReachable: false, hostProblem: "tower cannot be reached: no route to host", hostMayBeOffline: mayBeOffline)
    }

    private func loaded(runs: Int, mayBeOffline: Bool = false, timetable: Timetable? = Scenario.daily0200, awakeSince: String) -> Evidence {
        var evidence = Scenario.loaded(runs: runs, timetable: timetable, awakeSince: awakeSince)
        evidence.hostMayBeOffline = mayBeOffline
        return evidence
    }

    func testAScheduledTimeSleptThroughWhileLookingInVainGetsItsGraceFromTheWake() {
        func afterANightAsleep() -> Scenario {
            let job = Scenario.watchedSinceYesterday()
            for moment in ["2026-11-14 01:00", "2026-11-14 02:01", "2026-11-14 05:00", "2026-11-14 08:54"] {
                job.evaluate(at: moment, offline())
            }
            return job
        }
        let woke = "2026-11-14 08:55"

        let caughtUp = afterANightAsleep()
        let back = caughtUp.evaluate(at: "2026-11-14 08:56", loaded(runs: 3, awakeSince: woke))
        XCTAssertEqual(back.state, .waiting)
        XCTAssertEqual(back.reason, "the run due at 2026-11-14 02:00 has not been seen yet; it has until 2026-11-14 09:25")
        XCTAssertEqual(caughtUp.evaluate(at: "2026-11-14 08:57", loaded(runs: 4, awakeSince: woke)).state, .ok)

        // The grace is given once: being out of reach and waking again does not start it over.
        let neverRan = afterANightAsleep()
        neverRan.evaluate(at: "2026-11-14 08:56", loaded(runs: 3, awakeSince: woke))
        XCTAssertEqual(neverRan.evaluate(at: "2026-11-14 09:26", loaded(runs: 3, awakeSince: woke)).state, .missed)
        neverRan.evaluate(at: "2026-11-14 11:00", offline())
        XCTAssertEqual(neverRan.evaluate(at: "2026-11-14 12:01", loaded(runs: 3, awakeSince: "2026-11-14 12:00")).state, .missed)
    }

    func testAJobFirstLookedAtInVainGetsItsGraceFromTheWakeToo() {
        let job = Scenario()
        job.evaluate(at: "2026-11-13 23:00", offline())
        job.evaluate(at: "2026-11-14 08:54", offline())

        XCTAssertEqual(job.evaluate(at: "2026-11-14 08:56", loaded(runs: 3, awakeSince: "2026-11-14 08:55")).state, .waiting)
        XCTAssertEqual(job.evaluate(at: "2026-11-14 09:26", loaded(runs: 3, awakeSince: "2026-11-14 08:55")).state, .missed)
    }

    /// Hourly, with 30 minutes of grace. The machine sleeps from about 01:00 to 08:55, with looks in vain all along.
    func testAnIntervalDoesNotCountTheSleepOfAMachineThatWasLookedForInVain() {
        let hourly = Timetable(interval: 3600)
        for mayBeOffline in [false, true] {
            let job = Scenario()
            job.evaluate(at: "2026-11-14 00:00", loaded(runs: 5, mayBeOffline: mayBeOffline, timetable: hourly, awakeSince: "2026-11-13 08:00"))
            job.evaluate(at: "2026-11-14 00:50", loaded(runs: 6, mayBeOffline: mayBeOffline, timetable: hourly, awakeSince: "2026-11-13 08:00"))
            for moment in ["2026-11-14 01:00", "2026-11-14 05:00", "2026-11-14 08:54"] {
                job.evaluate(at: moment, offline(mayBeOffline: mayBeOffline))
            }

            let states = ["2026-11-14 08:56", "2026-11-14 10:25", "2026-11-14 10:26"].map {
                job.evaluate(at: $0, loaded(runs: 6, mayBeOffline: mayBeOffline, timetable: hourly, awakeSince: "2026-11-14 08:55")).state
            }
            XCTAssertEqual(states, [.ok, .ok, .missed], "mayBeOffline: \(mayBeOffline)")
        }
    }

    /// Awake all along: nothing is forgiven, however many looks were in vain.
    func testAnIntervalCountsTheTimeAnAwakeMachineWasOutOfReach() {
        let hourly = Timetable(interval: 3600)
        let job = Scenario()
        job.evaluate(at: "2026-11-14 00:50", loaded(runs: 6, timetable: hourly, awakeSince: "2026-11-13 08:00"))
        job.evaluate(at: "2026-11-14 01:00", offline())
        job.evaluate(at: "2026-11-14 08:54", offline())

        XCTAssertEqual(job.evaluate(at: "2026-11-14 08:56", loaded(runs: 6, timetable: hourly, awakeSince: "2026-11-13 08:00")).state, .missed)
    }

    /// A record from before `lastReadAt` was kept, saved while the machine was away. It says when that began.
    func testARecordSavedByAnEarlierVersionWhileTheMachineWasAwayIsReadRight() {
        let hourly = Timetable(interval: 3600)
        let job = Scenario()
        job.evaluate(at: "2026-11-14 00:00", loaded(runs: 5, mayBeOffline: true, timetable: hourly, awakeSince: "2026-11-13 08:00"))
        job.evaluate(at: "2026-11-14 00:50", loaded(runs: 6, mayBeOffline: true, timetable: hourly, awakeSince: "2026-11-13 08:00"))
        job.evaluate(at: "2026-11-14 01:00", offline(mayBeOffline: true))
        job.evaluate(at: "2026-11-14 08:54", offline(mayBeOffline: true))
        job.record?.lastReadAt = nil

        let back = loaded(runs: 6, mayBeOffline: true, timetable: hourly, awakeSince: "2026-11-14 08:55")
        XCTAssertEqual(job.evaluate(at: "2026-11-14 08:56", back).state, .ok)
    }
}
