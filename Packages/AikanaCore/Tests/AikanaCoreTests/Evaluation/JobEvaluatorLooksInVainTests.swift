import AikanaCore
import XCTest

/// Looks that did not reach the machine. They say nothing about it, so they do not show that it was awake.
final class JobEvaluatorLooksInVainTests: XCTestCase {
    private func offline(mayBeOffline: Bool = false) -> Evidence {
        Evidence(hostReachable: false, hostProblem: "tower cannot be reached: no route to host", hostMayBeOffline: mayBeOffline)
    }

    private func loaded(runs: Int, mayBeOffline: Bool = false, timetable: Timetable? = Scenario.daily0200, awakeSince: String?) -> Evidence {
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

    /// The look that found the machine again could tell neither when it woke nor how the job was. It gave the job
    /// the whole time away; the next look, which knows of the wake, must not give it that time once more.
    func testTheTimeAwayIsGivenToAnIntervalJobOnlyOnce() {
        let hourly = Timetable(interval: 3600)
        func afterComingBack(lastRunAt lastLook: String) -> Scenario {
            let job = Scenario()
            job.evaluate(at: "2026-11-14 00:00", loaded(runs: 5, mayBeOffline: true, timetable: hourly, awakeSince: "2026-11-13 08:00"))
            let runs = lastLook == "2026-11-14 00:50" ? 6 : 5
            job.evaluate(at: lastLook, loaded(runs: runs, mayBeOffline: true, timetable: hourly, awakeSince: "2026-11-13 08:00"))
            job.evaluate(at: "2026-11-14 03:00", offline(mayBeOffline: true))
            let unreadable = Evidence(hostMayBeOffline: true, source: SourceEvidence(availability: .unknown(reason: "launchctl did not answer")))
            XCTAssertEqual(job.evaluate(at: "2026-11-14 08:00", unreadable).state, .unknown)
            return job
        }
        func state(of job: Scenario, at moment: String, awakeSince: String = "2026-11-14 07:59") -> JobState {
            job.evaluate(at: moment, loaded(runs: job.record?.lastRunCount ?? 0, mayBeOffline: true, timetable: hourly, awakeSince: awakeSince)).state
        }

        // Already missed when the machine went away: it stays missed.
        let missed = afterComingBack(lastRunAt: "2026-11-14 02:00")
        XCTAssertEqual(state(of: missed, at: "2026-11-14 08:01"), .missed)

        // Fine when the machine went away: it has what was left of its interval and grace, and no more.
        let fine = afterComingBack(lastRunAt: "2026-11-14 00:50")
        XCTAssertEqual(state(of: fine, at: "2026-11-14 08:01"), .ok)
        XCTAssertEqual(state(of: fine, at: "2026-11-14 09:30"), .ok)
        XCTAssertEqual(state(of: fine, at: "2026-11-14 09:31"), .missed)

        // A sleep after that look is a new one, and does not count either.
        let sleptAgain = afterComingBack(lastRunAt: "2026-11-14 00:50")
        XCTAssertEqual(state(of: sleptAgain, at: "2026-11-14 10:01", awakeSince: "2026-11-14 10:00"), .ok)
        XCTAssertEqual(state(of: sleptAgain, at: "2026-11-14 11:30", awakeSince: "2026-11-14 10:00"), .ok)
        XCTAssertEqual(state(of: sleptAgain, at: "2026-11-14 11:31", awakeSince: "2026-11-14 10:00"), .missed)
    }

    /// The machine is back, and each of the first three looks may or may not know when it woke, and may or may not
    /// read the job. Whatever the order, the sleep is left out of the interval once: not twice, and not never.
    func testTheSleepIsLeftOutOnceWhateverTheFirstLooksCouldTell() {
        let hourly = Timetable(interval: 3600)
        let woke = "2026-11-14 07:59"
        for combination in 0..<64 {
            let looks = (0..<3).map { look in
                (moment: "2026-11-14 08:0\(look)", knowsWake: combination >> (2 * look) & 1 == 1, readsJob: combination >> (2 * look + 1) & 1 == 1)
            }
            // Hourly with 30 minutes of grace: one job ran at 00:50, the other had been missed since 01:31.
            for (lastLook, runs, expected) in [("2026-11-14 00:50", 6, JobState.ok), ("2026-11-14 02:00", 5, .missed)] {
                let job = Scenario()
                job.evaluate(at: "2026-11-14 00:00", loaded(runs: 5, mayBeOffline: true, timetable: hourly, awakeSince: "2026-11-13 08:00"))
                job.evaluate(at: lastLook, loaded(runs: runs, mayBeOffline: true, timetable: hourly, awakeSince: "2026-11-13 08:00"))
                job.evaluate(at: "2026-11-14 07:58", offline(mayBeOffline: true))
                for look in looks {
                    var evidence = loaded(runs: runs, mayBeOffline: true, timetable: hourly, awakeSince: look.knowsWake ? woke : nil)
                    if !look.readsJob {
                        evidence.source = SourceEvidence(availability: .unknown(reason: "launchctl did not answer"))
                    }
                    XCTAssertEqual(job.evaluate(at: look.moment, evidence).state, look.readsJob ? expected : .unknown, "\(looks), \(look.moment)")
                }
                let later = loaded(runs: runs, mayBeOffline: true, timetable: hourly, awakeSince: woke)
                XCTAssertEqual(job.evaluate(at: "2026-11-14 09:29", later).state, expected, "\(looks)")
                XCTAssertEqual(job.evaluate(at: "2026-11-14 09:31", later).state, .missed, "\(looks)")
            }
        }
    }

    /// The look that knew of the wake could not read the job, and the one that read it did not know of the wake.
    func testAWakeIsNotForgottenWhenTheJobCouldNotBeReadThen() {
        for timetable in [Scenario.daily0200, Timetable(interval: 3600)] {
            let job = Scenario()
            job.evaluate(at: "2026-11-13 01:59", loaded(runs: 5, timetable: timetable, awakeSince: "2026-11-12 08:00"))
            job.evaluate(at: "2026-11-13 02:01", loaded(runs: 6, timetable: timetable, awakeSince: "2026-11-12 08:00"))
            job.evaluate(at: "2026-11-14 07:58", offline())
            let unreadable = SourceEvidence(availability: .unknown(reason: "launchctl did not answer"))
            job.evaluate(at: "2026-11-14 08:00", Evidence(source: unreadable, awakeSince: TestClock.date("2026-11-14 07:59")))

            let state = job.evaluate(at: "2026-11-14 08:01", loaded(runs: 6, timetable: timetable, awakeSince: nil)).state
            XCTAssertEqual(state, timetable.interval == nil ? .waiting : .ok)
            XCTAssertEqual(job.evaluate(at: "2026-11-14 09:31", loaded(runs: 6, timetable: timetable, awakeSince: nil)).state, .missed)
        }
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
