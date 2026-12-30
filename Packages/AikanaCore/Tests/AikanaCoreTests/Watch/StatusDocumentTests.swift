import AikanaCore
import XCTest

final class StatusDocumentTests: WatchTestCase {
    private var configURL: URL { root.appending(path: "config.json5") }
    private var historyURL: URL { root.appending(path: "state/history.json") }
    private let now = TestClock.date("2026-11-14 09:00")

    // MARK: - A round that does not remember

    func testARoundThatDoesNotRememberSavesNothing() throws {
        try addFailingAgent()
        try writeConfig(Self.configText(jobs: Self.failingAgentJob))

        guard case let .looked(_, reports, alerts, saveProblem) = round(remember: false) else {
            return XCTFail("Expected the jobs to be looked at")
        }

        XCTAssertEqual(reports.map(\.state), [.failed])
        XCTAssertEqual(alerts, [])
        XCTAssertNil(saveProblem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyURL.path))
    }

    func testARoundThatDoesNotRememberLeavesAnExistingHistoryAsItWas() throws {
        try addFailingAgent()
        try writeConfig(Self.configText(jobs: Self.failingAgentJob))
        _ = round(remember: true)
        let saved = try Data(contentsOf: historyURL)

        _ = round(remember: false, at: now.addingTimeInterval(3600))

        XCTAssertEqual(try Data(contentsOf: historyURL), saved)
    }

    func testARoundThatDoesNotRememberJudgesAsOneThatDoes() throws {
        try addFailingAgent()
        try writeConfig(Self.configText(jobs: Self.failingAgentJob))

        XCTAssertEqual(reports(round(remember: false)), reports(round(remember: true)))
    }

    // MARK: - The document

    func testAJobIsDescribedWithEveryFieldAndUnknownValuesAsNull() throws {
        try addFailingAgent()
        try writeConfig(Self.configText(jobs: Self.failingAgentJob))

        let json = try document(round(remember: false))

        XCTAssertEqual(json["schema"] as? Int, 1)
        XCTAssertEqual(json["aikana_version"] as? String, AikanaCore.version)
        XCTAssertEqual(json["generated_at"] as? String, "2026-11-14T09:00:00Z")
        XCTAssertEqual(json["config_path"] as? String, configURL.path)
        XCTAssertEqual(json["history_path"] as? String, historyURL.path)
        XCTAssertEqual(json["overall"] as? String, "failure")
        XCTAssertTrue(json["problem"] is NSNull)
        XCTAssertEqual(json["hosts"] as? [[String: AnyHashable]], [["id": "local", "connection": "local", "may_be_offline": false]])

        let jobs = try XCTUnwrap(json["jobs"] as? [[String: Any]])
        let job = try XCTUnwrap(jobs.first)
        XCTAssertEqual(Set(job.keys), [
            "id", "name", "host", "source", "state", "judged", "needs_attention", "reason", "since", "last_run",
            "expected_run", "next_run", "repeat_seconds", "schedule", "status", "checks", "log_paths"
        ])
        XCTAssertEqual(job["id"] as? String, "report")
        XCTAssertEqual(job["name"] as? String, "Nightly report")
        XCTAssertEqual(job["host"] as? String, "local")
        XCTAssertEqual(job["source"] as? [String: AnyHashable], ["scheduler": "launchd", "name": "com.example.exit-3", "scope": NSNull()])
        XCTAssertEqual(job["state"] as? String, "failed")
        XCTAssertEqual(job["judged"] as? Bool, true)
        XCTAssertEqual(job["needs_attention"] as? Bool, false)
        XCTAssertEqual(job["reason"] as? String, "its last run exited with code 3")
        XCTAssertEqual(job["since"] as? String, "2026-11-14T09:00:00Z")
        XCTAssertTrue(job["repeat_seconds"] is NSNull)
        XCTAssertNotNil(job["status"] as? String)
        XCTAssertEqual((job["checks"] as? [Any])?.count, 0)
    }

    func testSinceIsWhenTheJobFirstSettledOnItsState() throws {
        try addFailingAgent()
        try writeConfig(Self.configText(jobs: Self.failingAgentJob))
        _ = round(remember: true)

        let later = now.addingTimeInterval(2 * 3600)
        let job = try XCTUnwrap((try document(round(remember: false, at: later), at: later)["jobs"] as? [[String: Any]])?.first)

        XCTAssertEqual(job["since"] as? String, "2026-11-14T09:00:00Z")
    }

    func testAConfigThatCannotBeUsedIsReportedInsideTheDocument() throws {
        try writeConfig("{ version: 1, jobs: [ { id: 'a', colour: 'red' } ] }")

        let json = try document(round(remember: false))

        XCTAssertEqual(json["overall"] as? String, "needs_attention")
        XCTAssertEqual((json["jobs"] as? [Any])?.count, 0)
        let problem = try XCTUnwrap(json["problem"] as? [String: Any])
        XCTAssertEqual(problem["kind"] as? String, "config")
        XCTAssertEqual(problem["path"] as? String, configURL.path)
        XCTAssertFalse((problem["messages"] as? [String] ?? []).isEmpty)
    }

    func testAHistoryThatCannotBeReadIsReportedInsideTheDocument() throws {
        try addFailingAgent()
        try writeConfig(Self.configText(jobs: Self.failingAgentJob))
        try FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a history".utf8).write(to: historyURL)

        let problem = try XCTUnwrap(try document(round(remember: false))["problem"] as? [String: AnyHashable])

        XCTAssertEqual(problem, [
            "kind": "history", "path": historyURL.path,
            "messages": ["cannot be used as the history: it is not a valid history file"]
        ])
    }

    func testStateNamesAreSnakeCase() {
        XCTAssertEqual(JobState.allCases.map(StatusDocument.name), [
            "ok", "running", "waiting", "failed", "missed", "stale", "unknown", "host_offline"
        ])
    }

    func testChecksAreDescribedWithTheirResult() throws {
        let job = Job(id: "j", name: "J", hostID: "local", source: nil, schedule: nil, grace: 0, notify: true, checks: [])
        var report = JobReport(job: job, state: .ok, reason: "the report is there")
        let proof = TestClock.date("2026-11-14 02:10")
        report.checks = [
            .init(label: "report written", kind: "file-age", target: "/data/report-*", outcome: CheckOutcome(result: .passed, provesRunAt: proof)),
            .init(label: "log clean", kind: "log-pattern", target: "the job's log", outcome: CheckOutcome(result: .failed("found 'ERROR'"))),
            .init(label: "disk", kind: "command", target: "/usr/bin/true", outcome: CheckOutcome(result: .couldNotRun("timed out")))
        ]
        let outcome = WatchSession.Outcome.looked(config: try config(), reports: [report], alerts: [], saveProblem: nil)

        let entry = try XCTUnwrap((try document(outcome)["jobs"] as? [[String: Any]])?.first)
        let checks = try XCTUnwrap(entry["checks"] as? [[String: AnyHashable]])

        XCTAssertEqual(checks.map { $0["result"] }, ["passed", "failed", "could_not_run"])
        XCTAssertEqual(checks.map { $0["message"] }, [NSNull(), "found 'ERROR'", "timed out"])
        XCTAssertEqual(checks[0]["proves_run_at"], "2026-11-14T02:10:00Z")
        XCTAssertTrue(entry["source"] is NSNull)
        XCTAssertTrue(entry["since"] is NSNull)
    }

    // MARK: - Helpers

    private func round(remember: Bool, at time: Date? = nil) -> WatchSession.Outcome {
        let moment = time ?? now
        return WatchSession(configURL: configURL, historyFile: HistoryFile(url: historyURL), watch: watch)
            .round(clock: { moment }, calendar: calendar, remember: remember)
    }

    private func reports(_ outcome: WatchSession.Outcome) -> [JobReport]? {
        if case let .looked(_, reports, _, _) = outcome {
            return reports
        }
        return nil
    }

    private func document(_ outcome: WatchSession.Outcome, at time: Date? = nil) throws -> [String: Any] {
        let data = try StatusDocument(outcome: outcome, configPath: configURL.path, historyPath: historyURL.path,
                                      generatedAt: time ?? now).encoded()
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func config() throws -> Config {
        try writeConfig(Self.configText(jobs: "{ id: 'j', schedule: { every: '1h' }, checks: [ { type: 'file-age', path: '/data/report-*' } ] }"))
        return try ConfigLoader.load(contentsOf: configURL)
    }

    private func writeConfig(_ text: String) throws {
        try Data(text.utf8).write(to: configURL)
    }
}
