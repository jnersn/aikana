import Foundation

/// Looks at every job in a config, on this Mac and on the machines it reaches over SSH.
///
/// This gathers; ``JobAssessor`` judges. Jobs of schedulers that are not read yet are reported as not judged.
public struct JobWatch: Sendable {
    /// The moments a machine last woke and last started, as known at one look.
    public struct Uptime: Sendable, Equatable {
        public var awakeSince: Date?
        public var bootedAt: Date?

        public init(awakeSince: Date?, bootedAt: Date?) {
            self.awakeSince = awakeSince
            self.bootedAt = bootedAt
        }
    }

    /// How far another machine's clock may be from this Mac's. Beyond that, what it says about when things
    /// happened cannot be compared with when they were due.
    public static let clockTolerance: TimeInterval = 120
    /// How often a job is looked at in one look, at most, when this Mac keeps falling asleep meanwhile.
    static let attemptsPerJob = 3

    private let collector: LaunchdCollector
    private let host: any HostAccess
    private let uptime: @Sendable () -> Uptime
    private let remoteShell: @Sendable (_ alias: String) -> RemoteShell
    private let remoteLaunchctlPath: String

    /// - Parameters:
    ///   - collector: Reads launchd on this Mac.
    ///   - host: This Mac, for checks.
    ///   - uptime: This Mac's. Asked again after each job, to notice a sleep in the middle of a look.
    ///   - remoteShell: The shell on the machine an SSH alias names.
    ///   - remoteLaunchctlPath: Where `launchctl` is on other Macs. Tests put a stand-in here.
    public init(
        collector: LaunchdCollector,
        host: any HostAccess,
        uptime: @escaping @Sendable () -> Uptime,
        remoteShell: @escaping @Sendable (_ alias: String) -> RemoteShell,
        remoteLaunchctlPath: String = LaunchdCollector.launchctl
    ) {
        self.collector = collector
        self.host = host
        self.uptime = uptime
        self.remoteShell = remoteShell
        self.remoteLaunchctlPath = remoteLaunchctlPath
    }

    /// The watch from the Mac this runs on, for the user with this home directory.
    ///
    /// - Parameter controlDirectory: A private folder for the sockets that let the scripts sent to one
    ///   machine share a connection. It is created if needed. `nil` means a connection per script.
    public init(homeDirectory: URL, userID: UInt32, controlDirectory: URL?) {
        let runner = ProcessCommandRunner()
        if let controlDirectory {
            // Only the user may use the sockets in it.
            try? FileManager.default.createDirectory(
                at: controlDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        self.init(
            collector: LaunchdCollector(
                runner: runner,
                locations: LaunchdSearchLocation.standard(homeDirectory: homeDirectory, userID: userID)
            ),
            host: LocalHost(homeDirectory: homeDirectory, runner: runner),
            uptime: { Uptime(awakeSince: SystemUptime.awakeSince(), bootedAt: SystemUptime.bootedAt()) },
            remoteShell: { RemoteShell.ssh(alias: $0, runner: runner, controlDirectory: controlDirectory) }
        )
    }

    /// Where the connection sockets are kept, relative to the home directory.
    public static let defaultControlDirectory = "Library/Caches/Aikana/cm"

    // MARK: - Looking

    /// Looks at each job once. Machines are looked at side by side, so one that does not answer holds up
    /// only its own jobs.
    ///
    /// - Parameter history: What was remembered. It is updated with what this look found, and the records of
    ///   jobs that are no longer in the config are dropped.
    /// - Parameter clock: Tells the time. A look can take minutes, so each job is judged at the time its own state
    ///   was read, not at the time the look began. May be asked from several threads at once.
    /// - Returns: One report per job, in the order of the config.
    public func look(at config: Config, history: inout History, clock: @Sendable () -> Date, calendar: Calendar) -> [JobReport] {
        let hosts = config.hosts.filter { host in config.jobs.contains { $0.hostID == host.id } }
        let found = Found()
        let remembered = history
        DispatchQueue.concurrentPerform(iterations: hosts.count) { index in
            var machine = connect(to: hosts[index], clock: clock, calendar: calendar)
            for job in config.jobs where job.hostID == machine.host.id {
                var previous = remembered.jobs[job.id]
                var result = look(at: job, on: machine, previous: previous, clock: clock)
                var attempts = 1
                var earlierAwake: [DateInterval] = []
                while attempts < Self.attemptsPerJob, hasSlept(since: machine) {
                    // Part of what was found is from before the sleep and part from after it, and when the machine
                    // woke is out of date. Neither can be judged with the other, so all of it is asked again.
                    // What the scheduler said before the sleep still tells which runs were before it.
                    previous = result.observed ?? previous
                    if let awakeSince = machine.uptime.awakeSince, awakeSince <= result.began {
                        earlierAwake.append(DateInterval(start: awakeSince, end: result.began))
                    }
                    machine = connect(to: machine.host, clock: clock, calendar: calendar)
                    // One that reaches past the wake that is known now had a sleep in it, so it was not one stretch.
                    let awakeSince = machine.uptime.awakeSince ?? .distantPast
                    earlierAwake.removeAll { $0.end >= awakeSince }
                    result = look(at: job, on: machine, previous: previous, earlierAwake: earlierAwake, clock: clock)
                    attempts += 1
                }
                if result.record != nil, remembered.jobs[job.id] == nil {
                    // The first verdict on a job is news, also when an attempt before it left something to go on from.
                    result.report.changed = true
                }
                found.set(job.id, (result.report, result.record))
            }
        }
        let results = found.all
        for (id, result) in results {
            if let record = result.record {
                history.jobs[id] = record
            }
        }
        history.keepOnly(jobIDs: config.jobs.map(\.id))
        return config.jobs.compactMap { results[$0.id]?.report }
    }

    /// What was found, gathered from several machines at once.
    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [String: (report: JobReport, record: JobRecord?)] = [:]

        func set(_ id: String, _ result: (JobReport, JobRecord?)) {
            lock.withLock { results[id] = result }
        }

        var all: [String: (report: JobReport, record: JobRecord?)] {
            lock.withLock { results }
        }
    }

    /// The end of a log file on the machine a job runs on, to show a person. `nil` when there is no such file.
    public func logTail(of path: String, on host: Host) throws(HostAccessError) -> String? {
        switch host.connection {
        case .local:
            return try LogTail.read(path, on: self.host)
        case let .ssh(alias):
            let shell = remoteShell(alias)
            let facts: RemoteFacts
            do {
                facts = try RemoteHost.probe(shell)
            } catch {
                throw HostAccessError("\(host.id) cannot be reached: \(error.reason)")
            }
            return try LogTail.read(path, on: RemoteHost(name: host.id, shell: shell, facts: facts, launchctlPath: remoteLaunchctlPath))
        }
    }

    // MARK: - Machines

    /// One machine as it was found at the start of a look, or after a sleep in the middle of one.
    private struct Machine {
        var host: Host
        /// For checks and logs. `nil` when the machine cannot be used.
        var access: (any HostAccess)?
        /// `nil` when the machine cannot be used, or is not a Mac.
        var collector: LaunchdCollector?
        var uptime = Uptime(awakeSince: nil, bootedAt: nil)
        /// The calendar its scheduled times are read in: its own time zone.
        var calendar: Calendar
        /// Since when this Mac, not the machine, had been awake when the machine was asked.
        var askedAwakeSince: Date?
        /// Why it could not be reached.
        var offline: String?
        /// Why it could be reached but not used.
        var problem: String?
    }

    /// Whether this Mac has slept since the machine was asked about itself. The time it started is worked out from
    /// its clock, so it moves by a fraction of a second when the clock is corrected; that is not a sleep.
    private func hasSlept(since machine: Machine) -> Bool {
        guard let awakeSince = uptime().awakeSince else { return false }
        return machine.askedAwakeSince.map { awakeSince.timeIntervalSince($0) > 1 } ?? true
    }

    private func connect(to host: Host, clock: () -> Date, calendar: Calendar) -> Machine {
        var machine = Machine(host: host, calendar: calendar)
        let thisMac = uptime()
        machine.askedAwakeSince = thisMac.awakeSince
        switch host.connection {
        case .local:
            machine.access = self.host
            machine.collector = collector
            machine.uptime = thisMac
        case let .ssh(alias):
            let shell = remoteShell(alias).forOneLook()
            let facts: RemoteFacts
            let asked = clock()
            do {
                facts = try RemoteHost.probe(shell)
            } catch {
                switch error {
                case .unreachable, .timedOut: machine.offline = "\(host.id) cannot be reached: \(error.reason)"
                case .broken: machine.problem = "\(host.id) did not answer as expected: \(error.reason)"
                }
                return machine
            }
            // The machine read its clock at some moment between asking and answering, which can be long apart.
            let difference = max(asked.timeIntervalSince(facts.now), facts.now.timeIntervalSince(clock()), 0)
            guard difference <= Self.clockTolerance else {
                machine.problem = "the clock on \(host.id) differs from this Mac's by \(LaunchdJobDefinition.compact(seconds: Int((difference / 60).rounded()) * 60))"
                return machine
            }
            let remote = RemoteHost(name: host.id, shell: shell, facts: facts, launchctlPath: remoteLaunchctlPath)
            machine.access = remote
            machine.uptime = Uptime(awakeSince: facts.awakeSince, bootedAt: facts.bootedAt)
            if let zone = facts.timeZone {
                machine.calendar.timeZone = zone
            }
            if facts.isMac {
                machine.collector = LaunchdCollector(
                    access: remote,
                    locations: LaunchdSearchLocation.standard(homeDirectory: URL(fileURLWithPath: facts.home), userID: facts.userID)
                )
            }
        }
        return machine
    }

    // MARK: - One job

    /// What one attempt at a job came to.
    private struct Attempt {
        var report: JobReport
        /// What to remember. `nil` for a job that is not judged.
        var record: JobRecord?
        var began: Date
        /// When this Mac slept after the job's state was read, during the checks: what that state showed. `nil` when
        /// it did not sleep, or may have slept before the state and its time had both been read.
        var observed: JobRecord?
    }

    private func look(
        at job: Job,
        on machine: Machine,
        previous: JobRecord?,
        earlierAwake: [DateInterval] = [],
        clock: () -> Date
    ) -> Attempt {
        let began = clock()
        var evidence = Self.evidence(of: machine)
        evidence.earlierAwake = earlierAwake
        var report = JobReport(job: job, state: .unknown, reason: "", schedule: job.schedule?.summary ?? "")
        report.hostMayBeOffline = machine.host.mayBeOffline
        var logPaths: [String] = []
        switch job.source {
        case let .launchd(label):
            report.source = "launchd \(label)"
            if let access = machine.access {
                guard let collector = machine.collector else {
                    return Attempt(report: Self.notJudged(job, "\(machine.host.id) is not a Mac, so it has no launchd jobs"), began: began)
                }
                let observation = collector.observe(label: label)
                logPaths = observation.logPaths
                evidence.source = SourceEvidence(launchd: observation, logModified: Self.latestModification(of: logPaths, on: access))
                report.sourceStatus = observation.statusDescription
                report.sourceStatusParts = observation.statusParts
                if job.schedule == nil {
                    report.schedule = observation.scheduleDescription
                }
            }
        case .systemd, .cron:
            return Attempt(report: Self.notJudged(job, "of the schedulers, only launchd is read so far"), began: began)
        case nil:
            break
        }
        // Read after the job's state. A time from before it would date a run that started in between too early,
        // and the scheduled time that run was for would look like one that nobody ran.
        let now = clock()
        let isFromOneStretch = !hasSlept(since: machine)
        let assessment = JobAssessor.assess(
            job: job,
            evidence: evidence,
            // A machine that cannot be used has its checks left alone; the assessment does not run them.
            host: machine.access ?? host,
            defaultLogPaths: logPaths,
            previous: previous,
            now: now,
            calendar: machine.calendar
        )
        Self.take(assessment.evaluation, into: &report)
        report.checks = zip(job.checks, assessment.outcomes).map { JobReport.CheckReport(check: $0, outcome: $1) }
        report.logPaths = Self.unique(logPaths + job.checks.compactMap(\.logPath))
        var record = assessment.evaluation.record
        record.runs = RunLog.note(assessment.evaluation, in: record.runs ?? [])
        report.runs = record.runs ?? []
        var attempt = Attempt(report: report, record: record, began: began)
        if isFromOneStretch, hasSlept(since: machine) {
            attempt.observed = JobAssessor.observe(job: job, evidence: evidence, previous: previous, now: now, calendar: machine.calendar)
        }
        return attempt
    }
}

// MARK: - Parts of a report

private extension JobWatch {
    /// What is known about a job from its machine alone.
    private static func evidence(of machine: Machine) -> Evidence {
        Evidence(
            hostReachable: machine.offline == nil,
            hostProblem: machine.offline ?? machine.problem,
            hostMayBeOffline: machine.host.mayBeOffline,
            awakeSince: machine.uptime.awakeSince,
            bootedAt: machine.uptime.bootedAt
        )
    }

    /// Puts the verdict and the times it rests on into the report.
    static func take(_ evaluation: JobEvaluation, into report: inout JobReport) {
        report.state = evaluation.state
        report.reason = evaluation.reason
        report.lastRun = evaluation.record.lastRun
        report.nextRun = evaluation.nextRun
        report.expectedRun = evaluation.expectedRun
        if let timetable = evaluation.record.timetable, timetable.calendarRules.isEmpty {
            report.repeatInterval = timetable.interval
        }
        report.transitions = evaluation.record.transitions
        report.changed = evaluation.changed
    }

    /// When the newest of some log files was last written. Files that are missing or cannot be looked at are
    /// skipped; `nil` when none could be.
    static func latestModification(of paths: [String], on host: any HostAccess) -> Date? {
        paths.compactMap { path in
            (try? host.file(at: path))?.modified
        }.max()
    }

    static func notJudged(_ job: Job, _ why: String) -> JobReport {
        JobReport(
            job: job,
            state: .unknown,
            reason: "not judged yet: \(why)",
            isJudged: false,
            schedule: job.schedule?.summary ?? ""
        )
    }

    static func unique(_ paths: [String]) -> [String] {
        paths.reduce(into: []) { unique, path in
            if !unique.contains(path) {
                unique.append(path)
            }
        }
    }
}

private extension Check {
    /// The log a `log-pattern` check names itself.
    var logPath: String? {
        if case let .logPattern(path, _, _) = self {
            return path
        }
        return nil
    }
}
