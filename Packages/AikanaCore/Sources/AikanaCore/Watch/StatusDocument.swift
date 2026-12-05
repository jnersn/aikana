import Foundation

/// What `aikana status --json` prints: one look at every job, for another program to read.
///
/// The format is versioned by ``schemaVersion`` and documented in the README under "Status for other programs".
/// A change that removes or renames a field, or changes what a value means, raises the version; new fields may be
/// added without one. Every documented field is always present: a value that is not known is `null`, never left out
/// and never zero.
public struct StatusDocument: Sendable, Equatable, Encodable {
    public static let schemaVersion = 1

    /// Why no job could be looked at.
    public struct Problem: Sendable, Equatable, Encodable {
        /// "config" or "history".
        public var kind: String
        public var path: String
        /// What is wrong, one line each, written for a person.
        public var messages: [String]
    }

    public struct HostEntry: Sendable, Equatable, Encodable {
        public var id: String
        /// "local" or "ssh".
        public var connection: String
        public var mayBeOffline: Bool
    }

    public struct SourceEntry: Sendable, Equatable, Encodable {
        /// "launchd", "systemd" or "cron".
        public var scheduler: String
        /// The launchd label, the systemd unit, or the text that finds the crontab line.
        public var name: String
        /// For systemd: "system" or "user". `null` otherwise.
        public var scope: String?
    }

    public struct CheckEntry: Sendable, Equatable, Encodable {
        public var label: String
        public var kind: String
        public var target: String
        /// "passed", "failed", "could_not_run" or "skipped".
        public var result: String
        /// Why it failed, could not run or was skipped. `null` for a check that passed.
        public var message: String?
        public var provesRunAt: Date?
    }

    public struct JobEntry: Sendable, Equatable, Encodable {
        public var id: String
        public var name: String
        public var host: String
        public var source: SourceEntry?
        /// "ok", "running", "waiting", "failed", "missed", "stale", "unknown" or "host_offline".
        public var state: String
        /// Whether the job was looked at. A job Aikana cannot read yet is listed with `judged: false`.
        public var judged: Bool
        /// Whether the job wants a look without having failed, as the menu bar icon counts it.
        public var needsAttention: Bool
        /// Why, in a sentence that completes "The job is <state>: …".
        public var reason: String
        /// When the job settled on this state. `null` for running, waiting and unknown, which are not recorded.
        public var since: Date?
        public var lastRun: Date?
        /// The scheduled time the verdict is about: for a job that is missed or waiting, the run that is due.
        public var expectedRun: Date?
        public var nextRun: Date?
        /// For a job that repeats on an interval and has no scheduled times: the interval in seconds.
        public var repeatSeconds: Int?
        /// The timetable in plain words, or why there is none to show.
        public var schedule: String
        /// What the scheduler said about the job, in one line. `null` for a job known only through its checks.
        public var status: String?
        public var checks: [CheckEntry]
        public var logPaths: [String]
    }

    public var schema = Self.schemaVersion
    public var aikanaVersion = AikanaCore.version
    public var generatedAt: Date
    public var configPath: String
    public var historyPath: String
    /// "fine", "needs_attention" or "failure", as the menu bar icon shows it. A config or history that cannot be
    /// used needs attention.
    public var overall: String
    /// Why no job could be looked at. `null` when the jobs were looked at; `jobs` is then the full list.
    public var problem: Problem?
    public var hosts: [HostEntry]
    public var jobs: [JobEntry]

    /// The document for one round. The round should not have saved the history (`remember: false`), so that
    /// another program asking does not overwrite what the app is saving at the same moment.
    public init(outcome: WatchSession.Outcome, configPath: String, historyPath: String, generatedAt: Date) {
        self.generatedAt = generatedAt
        self.configPath = configPath
        self.historyPath = historyPath
        switch outcome {
        case let .configProblem(error):
            overall = "needs_attention"
            problem = Problem(kind: "config", path: configPath, messages: error.lines)
            hosts = []
            jobs = []
        case let .historyProblem(error):
            overall = "needs_attention"
            problem = Self.problem(error)
            hosts = []
            jobs = []
        case let .looked(config, reports, _, saveProblem):
            switch OverallStatus(reports: reports) {
            case .allFine: overall = saveProblem == nil ? "fine" : "needs_attention"
            case .needsAttention: overall = "needs_attention"
            case .failure: overall = "failure"
            }
            problem = saveProblem.map(Self.problem)
            hosts = config.hosts.map { host in
                HostEntry(id: host.id, connection: host.connection == .local ? "local" : "ssh", mayBeOffline: host.mayBeOffline)
            }
            jobs = reports.map(Self.entry)
        }
    }

    private static func problem(_ error: HistoryError) -> Problem {
        switch error {
        case let .unreadable(path, reason): Problem(kind: "history", path: path, messages: ["cannot be used as the history: \(reason)"])
        case let .unwritable(path, reason): Problem(kind: "history", path: path, messages: ["the history could not be saved: \(reason)"])
        }
    }

    static func entry(_ report: JobReport) -> JobEntry {
        let job = report.job
        let since = report.transitions.last.flatMap { $0.state == report.state ? $0.date : nil }
        return JobEntry(
            id: job.id,
            name: job.name,
            host: job.hostID,
            source: job.source.map(source),
            state: name(report.state),
            judged: report.isJudged,
            needsAttention: report.needsAttention,
            reason: report.reason,
            since: report.isJudged ? since : nil,
            lastRun: report.lastRun,
            expectedRun: report.expectedRun,
            nextRun: report.nextRun,
            repeatSeconds: report.repeatInterval.map { Int($0) },
            schedule: report.schedule,
            status: report.sourceStatus,
            checks: report.checks.map(check),
            logPaths: report.logPaths
        )
    }

    /// The state as the document names it: lowercase words joined by underscores.
    public static func name(_ state: JobState) -> String {
        state == .hostOffline ? "host_offline" : state.rawValue
    }

    private static func source(_ source: JobSource) -> SourceEntry {
        switch source {
        case let .launchd(label): SourceEntry(scheduler: "launchd", name: label)
        case let .systemd(unit, scope): SourceEntry(scheduler: "systemd", name: unit, scope: scope.rawValue)
        case let .cron(matching): SourceEntry(scheduler: "cron", name: matching)
        }
    }

    private static func check(_ check: JobReport.CheckReport) -> CheckEntry {
        let (result, message): (String, String?) = switch check.outcome.result {
        case .passed: ("passed", nil)
        case let .failed(text): ("failed", text)
        case let .couldNotRun(text): ("could_not_run", text)
        case let .skipped(text): ("skipped", text)
        }
        return CheckEntry(label: check.label, kind: check.kind, target: check.target, result: result, message: message,
                          provesRunAt: check.outcome.provesRunAt)
    }

    /// The document as JSON: keys in snake_case and sorted, times in ISO 8601 UTC, pretty-printed.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schema, forKey: .schema)
        try container.encode(aikanaVersion, forKey: .aikanaVersion)
        try container.encode(generatedAt, forKey: .generatedAt)
        try container.encode(configPath, forKey: .configPath)
        try container.encode(historyPath, forKey: .historyPath)
        try container.encode(overall, forKey: .overall)
        try container.encode(problem, forKey: .problem)
        try container.encode(hosts, forKey: .hosts)
        try container.encode(jobs, forKey: .jobs)
    }

    private enum CodingKeys: String, CodingKey {
        case schema, aikanaVersion, generatedAt, configPath, historyPath, overall, problem, hosts, jobs
    }
}

extension StatusDocument.SourceEntry {
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(scheduler, forKey: .scheduler)
        try container.encode(name, forKey: .name)
        try container.encode(scope, forKey: .scope)
    }

    fileprivate enum CodingKeys: String, CodingKey { case scheduler, name, scope }
}

extension StatusDocument.CheckEntry {
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(label, forKey: .label)
        try container.encode(kind, forKey: .kind)
        try container.encode(target, forKey: .target)
        try container.encode(result, forKey: .result)
        try container.encode(message, forKey: .message)
        try container.encode(provesRunAt, forKey: .provesRunAt)
    }

    fileprivate enum CodingKeys: String, CodingKey { case label, kind, target, result, message, provesRunAt }
}

extension StatusDocument.JobEntry {
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(host, forKey: .host)
        try container.encode(source, forKey: .source)
        try container.encode(state, forKey: .state)
        try container.encode(judged, forKey: .judged)
        try container.encode(needsAttention, forKey: .needsAttention)
        try container.encode(reason, forKey: .reason)
        try container.encode(since, forKey: .since)
        try container.encode(lastRun, forKey: .lastRun)
        try container.encode(expectedRun, forKey: .expectedRun)
        try container.encode(nextRun, forKey: .nextRun)
        try container.encode(repeatSeconds, forKey: .repeatSeconds)
        try container.encode(schedule, forKey: .schedule)
        try container.encode(status, forKey: .status)
        try container.encode(checks, forKey: .checks)
        try container.encode(logPaths, forKey: .logPaths)
    }

    fileprivate enum CodingKeys: String, CodingKey {
        case id, name, host, source, state, judged, needsAttention, reason, since, lastRun, expectedRun, nextRun
        case repeatSeconds, schedule, status, checks, logPaths
    }
}
