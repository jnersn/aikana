import Foundation

/// Looks at one job from start to finish: what its scheduler says, what its checks find, and the verdict.
///
/// The checks ask "since the last expected run", and which run that is depends on the evaluation. So the job is
/// evaluated once without its checks to learn that, the checks are run, and it is evaluated again with what
/// they found. When that shows a run some checks were still waiting for, those are run too, and the job is evaluated
/// once more. Every evaluation starts from the same record; only the last is kept.
public enum JobAssessor {
    public struct Assessment: Sendable, Equatable {
        public var evaluation: JobEvaluation
        /// One outcome per check of the job, in order. Empty when the checks were not run.
        public var outcomes: [CheckOutcome]
    }

    // Each parameter is a separate thing the caller has in hand; bundling them would only add a type to unpack.
    // swiftlint:disable function_parameter_count

    /// - Parameters:
    ///   - evidence: What is known about the job, without check outcomes; those are produced here.
    ///   - host: The machine the job runs on.
    ///   - defaultLogPaths: The job's own log files, for a `log-pattern` check that names none.
    public static func assess(
        job: Job,
        evidence: Evidence,
        host: any HostAccess,
        defaultLogPaths: [String] = [],
        previous: JobRecord?,
        now: Date,
        calendar: Calendar
    ) -> Assessment {
        var evidence = evidence
        evidence.checks = []
        let first = JobEvaluator.evaluate(job: job, evidence: evidence, previous: previous, now: now, calendar: calendar)
        guard !job.checks.isEmpty, checksApply(first, evidence) else {
            return Assessment(evaluation: first, outcomes: [])
        }
        func context(for evaluation: JobEvaluation) -> CheckContext {
            CheckContext(
                now: now,
                since: evaluation.checksSince,
                outputSince: evaluation.outputSince,
                // A job on an interval has no scheduled time for a log line to be newer than.
                logProvesRun: evaluation.expectedRun != nil,
                // For a job with a scheduler, a run that has not been seen yet is waited for or missed. While the last
                // run's exit code makes the job failed, only the open scheduled time tells.
                runIsOpen: evidence.source != nil
                    && ([.waiting, .missed].contains(evaluation.state) || evaluation.record.openRun != nil),
                runBefore: evaluation.runBeforeExpected,
                commandsFreshFrom: evaluation.checksFreshFrom,
                defaultLogPaths: defaultLogPaths,
                calendar: calendar
            )
        }
        var (outcomes, state) = CheckRunner.run(job.checks, on: host, context: context(for: first), state: previous?.checkState)
        evidence.checks = outcomes
        var evaluation = JobEvaluator.evaluate(job: job, evidence: evidence, previous: previous, now: now, calendar: calendar)
        // With the checks' results the evaluation may date the same run differently, for instance by the time
        // of the file that proves it. What was noted for the run is kept under the date it will be asked by.
        state.move(from: first.outputSince, to: evaluation.outputSince)
        let proven = context(for: evaluation)
        if !proven.runIsOpen, checksProvedTheRun(evaluation, unlike: first), outcomes.contains(where: \.isSkipped) {
            // A check has just shown that the run happened. The commands that were waiting for it are run now: a
            // verdict without them could call a job fine that they are about to fail.
            (outcomes, state) = CheckRunner.runSkipped(of: job.checks, in: outcomes, on: host, context: proven, state: state)
            evidence.checks = outcomes
            let before = evaluation.outputSince
            evaluation = JobEvaluator.evaluate(job: job, evidence: evidence, previous: previous, now: now, calendar: calendar)
            state.move(from: before, to: evaluation.outputSince)
        }
        evaluation.record.checkState = state
        return Assessment(evaluation: evaluation, outcomes: outcomes)
    }

    /// What a look learnt about a job's runs before it was cut off, for the look that takes its place.
    ///
    /// The scheduler's answer still holds, so the runs it shows are noted at the time they were seen. A verdict would
    /// need the checks, which were not finished: that part of the record stays as it was.
    /// For a job never looked at before, the watch begins here.
    ///
    /// - Returns: The record to go on from.
    public static func observe(job: Job, evidence: Evidence, previous: JobRecord?, now: Date, calendar: Calendar) -> JobRecord {
        var evidence = evidence
        evidence.checks = []
        var record = JobEvaluator.evaluate(job: job, evidence: evidence, previous: previous, now: now, calendar: calendar).record
        let verdict = previous ?? JobRecord(watchingSince: now)
        record.state = verdict.state
        record.reason = verdict.reason
        record.stateSince = verdict.stateSince
        record.stateBeforeUnreadable = verdict.stateBeforeUnreadable
        record.transitions = verdict.transitions
        return record
    }

    // swiftlint:enable function_parameter_count

    /// Whether the checks showed a run that was not known without them. The state does not tell: a check that fails
    /// makes a job failed without any new run.
    private static func checksProvedTheRun(_ evaluation: JobEvaluation, unlike first: JobEvaluation) -> Bool {
        guard let run = evaluation.record.lastRun else { return false }
        return first.record.lastRun.map { run > $0 } ?? true
    }

    /// Whether there is any point in running the checks now.
    private static func checksApply(_ evaluation: JobEvaluation, _ evidence: Evidence) -> Bool {
        // A job that is running has not produced its result yet, and one that cannot be looked at or cannot
        // run has no result to check.
        if evaluation.state == .running || evaluation.state.isUnreadable {
            return false
        }
        switch evidence.source?.availability {
        case .available, nil: return true
        case .notLoaded, .missing, .unknown: return false
        }
    }
}

extension Check {
    /// The check in a few words, as it is written in the config: "file-age ~/Reports/*.md".
    public var label: String {
        switch self {
        case let .fileAge(path, _): "file-age \(path)"
        case let .fileSize(path, _): "file-size \(path)"
        case let .command(arguments, _): "command \(arguments.first ?? "")"
        case let .logPattern(path, _, _): "log-pattern \(path ?? "(the job's log)")"
        }
    }
}

extension Check {
    /// The type of check, as it is written in the config.
    public var kind: String {
        switch self {
        case .fileAge: "file-age"
        case .fileSize: "file-size"
        case .command: "command"
        case .logPattern: "log-pattern"
        }
    }

    /// What the check looks at: a path, the program it runs, or "the job's log".
    public var target: String {
        switch self {
        case let .fileAge(path, _), let .fileSize(path, _): path
        case let .command(arguments, _): arguments.first ?? ""
        case let .logPattern(path, _, _): path ?? "the job's log"
        }
    }
}

extension CheckOutcome {
    /// Whether the check was left for later.
    var isSkipped: Bool {
        if case .skipped = result {
            return true
        }
        return false
    }

    /// The result in one line: "passed", "failed: …" or "could not be carried out: …".
    public var summary: String {
        switch result {
        case .passed: "passed"
        case let .failed(message): "failed: \(message)"
        case let .couldNotRun(message): "could not be carried out: \(message)"
        case let .skipped(message): "not run yet: \(message)"
        }
    }
}
