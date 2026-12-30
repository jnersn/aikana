import AikanaCore
import XCTest

/// The run count was read by a look that sleeps cut into pieces, so runs from several waking stretches come at once.
final class JobEvaluatorWakingStretchTests: XCTestCase {
    /// The count was read by a look that a sleep cut in two. Runs belong to the times before the sleep first.
    func testRunsAreCountedOffAgainstWhatWasScheduledBeforeTheSleepFirst() {
        // Daily at 02:00. Awake over Friday's time, asleep over Saturday's.
        for (runs, state, lastRun) in [(5, JobState.waiting, nil), (6, .waiting, "2026-11-13 02:00"), (7, .ok, "2026-11-14 07:59")] {
            let job = Scenario()
            job.evaluate(at: "2026-11-13 01:50", Scenario.loaded(runs: 5, awakeSince: "2026-11-12 08:00"))
            var evidence = Scenario.loaded(runs: runs, awakeSince: "2026-11-14 07:59")
            evidence.earlierAwake = [Self.awake("2026-11-12 08:00", "2026-11-13 02:01")]

            XCTAssertEqual(job.evaluate(at: "2026-11-14 08:00", evidence).state, state, "\(runs) runs")
            XCTAssertEqual(job.record?.lastRun, lastRun.map { TestClock.date($0) }, "\(runs) runs")
        }
    }

    /// Nothing was scheduled before the sleep, so the run is the one made up for after it.
    func testARunIsForTheTimeSleptThroughWhenNothingWasScheduledBeforeTheSleep() {
        let job = Scenario()
        job.evaluate(at: "2026-11-13 22:59", Scenario.loaded(runs: 5, awakeSince: "2026-11-13 08:00"))
        var evidence = Scenario.loaded(runs: 6, awakeSince: "2026-11-14 07:59")
        evidence.earlierAwake = [Self.awake("2026-11-13 08:00", "2026-11-13 23:00")]

        XCTAssertEqual(job.evaluate(at: "2026-11-14 08:00", evidence).state, .ok)
    }

    /// What the machine did over one night at 02:00.
    private enum Night: CaseIterable {
        /// Awake.
        case awake
        /// Asleep, and awake again at 07:59.
        case asleep
        /// Asleep, and still so the next evening.
        case away
    }

    /// Every pattern of three nights, with the runs a scheduler starts: one for each time that passed while awake, and
    /// one after each sleep that had any in it. With all of them the job is fine; without the last it is not.
    func testEveryPatternOfNightsIsCountedOffRight() {
        for first in Night.allCases {
            for second in Night.allCases {
                for third in [Night.awake, .asleep] {
                    let nights = [first, second, third]
                    var stretches: [DateInterval] = []
                    var awakeSince = "2026-11-13 08:00"
                    var isAway = false
                    var runs = 0
                    for (index, night) in nights.enumerated() {
                        let (eve, day) = ("2026-11-\(13 + index)", "2026-11-\(14 + index)")
                        if isAway, night == .awake {
                            // It woke in the evening, made up for what it slept through, and stayed awake.
                            awakeSince = "\(eve) 20:00"
                            runs += 1
                            isAway = false
                        }
                        if night != .awake, !isAway {
                            stretches.append(Self.awake(awakeSince, "\(eve) 23:00"))
                            isAway = true
                        }
                        if night == .asleep {
                            awakeSince = "\(day) 07:59"
                            isAway = false
                        }
                        runs += night == .away ? 0 : 1
                    }

                    for (missing, isFine) in [(0, true), (1, false)] {
                        let job = Scenario()
                        job.evaluate(at: "2026-11-13 22:00", Scenario.loaded(runs: 5, awakeSince: "2026-11-13 08:00"))
                        var evidence = Scenario.loaded(runs: 5 + runs - missing, awakeSince: awakeSince)
                        evidence.earlierAwake = stretches
                        let state = job.evaluate(at: "2026-11-16 08:00", evidence).state
                        XCTAssertEqual(state == .ok, isFine, "\(nights), \(runs) runs, \(missing) missing: \(state)")
                    }
                }
            }
        }
    }

    private static func awake(_ from: String, _ until: String) -> DateInterval {
        DateInterval(start: TestClock.date(from), end: TestClock.date(until))
    }
}
