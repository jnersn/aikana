import AikanaCore
import XCTest

/// Users keep their history when they update, so every history file an earlier Aikana wrote must still load.
/// If one does not, nothing is watched until the user moves the file aside.
///
/// The fixtures were written by the code of the version they are named after. Never edit them or write them anew
/// with current code. When what is saved changes, add a file written by the last release before the change.
final class HistoryFromEarlierReleasesTests: XCTestCase {
    /// From before runs were kept.
    private static let beforeRuns = "history-before-runs"
    /// 0.3.0 saves the same fields.
    private static let release020 = "history-0.2.0"

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "aikana-old-history-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAHistoryFrom020IsReadInFull() throws {
        let history = try Self.fixture(Self.release020).load()

        XCTAssertEqual(history.jobs.keys.sorted(), ["backup", "just-added"])
        var expected = Self.backup
        expected.runs = [
            RunMark(date: TestClock.date("2026-11-12 02:00"), outcome: .ok),
            RunMark(date: TestClock.date("2026-11-13 02:00"), outcome: .failed),
            RunMark(date: TestClock.date("2026-11-14 02:00"), outcome: .missed)
        ]
        XCTAssertEqual(history.jobs["backup"], expected)
        XCTAssertEqual(history.jobs["just-added"], JobRecord(watchingSince: TestClock.date("2026-11-14 02:40")))
    }

    func testAHistoryFromBeforeRunsWereKeptIsReadInFull() throws {
        let history = try Self.fixture(Self.beforeRuns).load()

        XCTAssertEqual(history.jobs.keys.sorted(), ["backup", "just-added"])
        XCTAssertEqual(history.jobs["backup"], Self.backup)
        XCTAssertNil(history.jobs["backup"]?.runs)
        XCTAssertEqual(history.jobs["just-added"], JobRecord(watchingSince: TestClock.date("2026-11-14 02:40")))
    }

    /// Compares the files themselves, so that a field that was renamed or dropped is noticed too.
    func testSavingAnOldHistoryKeepsEverythingInIt() throws {
        for name in [Self.beforeRuns, Self.release020] {
            let old = Self.fixture(name)
            let saved = HistoryFile(url: directory.appending(path: "\(name).json"))

            try saved.save(old.load())

            XCTAssertEqual(try Self.lost(from: Self.json(old.url), in: Self.json(saved.url)), [], name)
            XCTAssertEqual(try saved.load(), try old.load(), name)
        }
    }

    // MARK: - What the fixtures hold

    private static func fixture(_ name: String) -> HistoryFile {
        HistoryFile(url: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name).json"))
    }

    /// The record of the job `backup`, in which every field is set. No real job has all of them at once.
    private static var backup: JobRecord {
        JobRecord(
            watchingSince: TestClock.date("2026-11-10 08:00"),
            timetable: Timetable(
                calendarRules: [.init(minute: 0, hour: 2, day: 1, weekday: 1, month: 11), .init(minute: 30, hour: 14)],
                interval: 900
            ),
            lastObservedAt: TestClock.date("2026-11-14 02:40"),
            lastRunCount: 4,
            lastRun: TestClock.date("2026-11-13 02:01"),
            unreadableSince: TestClock.date("2026-11-14 01:00"),
            unavailableSince: TestClock.date("2026-11-13 09:00"),
            openRun: TestClock.date("2026-11-14 02:00"),
            openRunGraceFrom: TestClock.date("2026-11-14 02:05"),
            intervalFrom: TestClock.date("2026-11-14 01:45"),
            stateBeforeUnreadable: .ok,
            extraRunSeenAt: TestClock.date("2026-11-13 11:20"),
            checkState: checkState,
            alerted: .missed,
            offlineSince: TestClock.date("2026-11-14 00:30"),
            state: .missed,
            reason: "there is no sign of the run that was due at 2026-11-14 02:00",
            stateSince: TestClock.date("2026-11-14 02:36"),
            lastEvaluatedAt: TestClock.date("2026-11-14 02:40"),
            transitions: [
                .init(date: TestClock.date("2026-11-12 02:01"), state: .ok, reason: "the run due at 2026-11-12 02:00 happened"),
                .init(
                    date: TestClock.date("2026-11-14 02:36"),
                    state: .missed,
                    reason: "there is no sign of the run that was due at 2026-11-14 02:00"
                )
            ]
        )
    }

    private static var checkState: CheckState {
        let log = "/Users/example/logs/backup.log"
        let run = TestClock.date("2026-11-14 02:00")
        let lastLook = TestClock.date("2026-11-14 02:40")
        return CheckState(
            logMarks: [log: .init(
                position: .init(offset: 2048, identity: 1_234_567, tail: Data("done\n".utf8), noted: lastLook),
                date: lastLook
            )],
            logBaselines: [log: .init(
                since: run,
                position: .init(
                    offset: 1024, identity: 1_234_567, tail: Data("start\n".utf8), noted: TestClock.date("2026-11-13 02:40")
                )
            )],
            commands: [
                "/usr/local/bin/verify": .init(
                    since: run,
                    checkedAt: TestClock.date("2026-11-14 02:36"),
                    outcome: CheckOutcome(result: .failed("it exited with 1"), detail: "2 files differ")
                ),
                "/usr/local/bin/count": .init(
                    since: nil,
                    checkedAt: TestClock.date("2026-11-14 02:37"),
                    outcome: CheckOutcome(result: .passed, provesRunAt: TestClock.date("2026-11-13 02:01"))
                ),
                "/usr/local/bin/absent": .init(
                    since: nil,
                    checkedAt: TestClock.date("2026-11-14 02:38"),
                    outcome: CheckOutcome(result: .couldNotRun("there is no such program"))
                ),
                "/usr/local/bin/later": .init(
                    since: nil,
                    checkedAt: TestClock.date("2026-11-14 02:39"),
                    outcome: CheckOutcome(result: .skipped("the run still has time"))
                )
            ]
        )
    }

    // MARK: - Comparing files

    private static func json(_ url: URL) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }

    /// The places in `old` whose value is gone or different in `new`. What `new` has on top is fine.
    private static func lost(from old: Any, in new: Any?, at path: String = "") -> [String] {
        if let old = old as? [String: Any], let new = new as? [String: Any] {
            return old.keys.sorted().flatMap { lost(from: old[$0] as Any, in: new[$0], at: "\(path).\($0)") }
        }
        if let old = old as? [Any], let new = new as? [Any], old.count == new.count {
            return old.indices.flatMap { lost(from: old[$0], in: new[$0], at: "\(path)[\($0)]") }
        }
        return (old as? NSObject) == (new as? NSObject) ? [] : [path]
    }
}
