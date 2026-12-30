import AikanaCore
import XCTest

/// Runs the `aikana` tool that ships in the app, as a script would, and holds it to what the README promises:
/// the exit codes, what goes to which stream, and which commands save anything.
///
/// Everything it reads and writes is in a scratch folder, its home folder included. The jobs have no scheduler,
/// only a check, so no other program is run.
final class CommandLineToolTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private var home: URL { folder.appending(path: "home") }
    private var config: URL { folder.appending(path: "config.json5") }
    private var history: URL { folder.appending(path: "history.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "AikanaToolTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try write("a", to: folder.appending(path: "a.txt"))
        try writeConfig(to: config, jobs: ["a"])
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    // MARK: - validate

    func testValidateAcceptsAUsableFile() throws {
        let result = try aikana("validate")

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.output, "\(config.path): OK, 1 jobs on 1 hosts\n")
        XCTAssertEqual(result.errorOutput, "")
    }

    func testValidateReportsEveryBrokenRule() throws {
        try write("{ version: 1, colour: 'red', size: 2, jobs: [] }", to: config)

        let result = try aikana("validate")

        XCTAssertEqual(result.exitCode, 1)
        XCTAssertEqual(result.output, "")
        XCTAssertTrue(result.errorOutput.hasPrefix("\(config.path): not usable\n"), result.errorOutput)
        XCTAssertTrue(result.errorOutput.contains("colour"), result.errorOutput)
        XCTAssertTrue(result.errorOutput.contains("size"), result.errorOutput)
    }

    func testValidateTellsAFileItCannotReadApart() throws {
        let absent = folder.appending(path: "absent.json5")

        let result = try aikana("validate", "--config", absent.path)

        XCTAssertEqual(result.exitCode, 66)
        XCTAssertEqual(result.output, "")
        XCTAssertTrue(result.errorOutput.hasPrefix("\(absent.path): not usable\n"), result.errorOutput)
    }

    // MARK: - status

    func testStatusShowsTheVerdictAndRemembersIt() throws {
        let result = try aikana("status")

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.hasPrefix("a\n"), result.output)
        XCTAssertTrue(result.output.contains("  verdict:  ok: "), result.output)
        XCTAssertEqual(result.errorOutput, "")
        XCTAssertEqual(try HistoryFile(url: history).load().jobs.keys.sorted(), ["a"])
    }

    /// The exit code is about the look, not about the jobs.
    func testStatusExitsCleanlyWhenAJobHasFailed() throws {
        try FileManager.default.removeItem(at: folder.appending(path: "a.txt"))

        let result = try aikana("status")

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("  verdict:  failed: "), result.output)
    }

    func testStatusStopsAtAConfigItCannotUse() throws {
        try write("{ version: 1, colour: 'red', jobs: [] }", to: config)
        XCTAssertEqual(try aikana("status").exitCode, 1)

        try FileManager.default.removeItem(at: config)
        XCTAssertEqual(try aikana("status").exitCode, 66)

        XCTAssertFalse(FileManager.default.fileExists(atPath: history.path))
    }

    func testStatusStopsAtAHistoryItCannotReadAndLeavesIt() throws {
        try write("not a history", to: history)

        let result = try aikana("status")

        XCTAssertEqual(result.exitCode, 74)
        XCTAssertEqual(result.output, "")
        XCTAssertTrue(result.errorOutput.hasPrefix("\(history.path): cannot be used as the history: "), result.errorOutput)
        XCTAssertEqual(try String(contentsOf: history, encoding: .utf8), "not a history")
    }

    /// Nothing may be written in the history's folder. The verdicts are shown all the same.
    func testStatusShowsTheVerdictsWhenTheHistoryCannotBeSaved() throws {
        let locked = folder.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        let unsaved = locked.appending(path: "history.json")

        let result = try aikana("status", history: unsaved)

        XCTAssertEqual(result.exitCode, 74)
        XCTAssertTrue(result.output.contains("  verdict:  ok: "), result.output)
        XCTAssertTrue(result.errorOutput.hasPrefix("\(unsaved.path): the history could not be saved: "), result.errorOutput)
    }

    // MARK: - status --json

    func testStatusAsJSONSavesNothing() throws {
        XCTAssertEqual(try document(aikana("status", "--json"))["overall"] as? String, "fine")
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.path), "it started a history")

        XCTAssertEqual(try aikana("status").exitCode, 0)
        let before = try Data(contentsOf: history)
        let written = try modified(history)
        try FileManager.default.removeItem(at: folder.appending(path: "a.txt"))

        // The job has failed since, which a look that saves would write down.
        XCTAssertEqual(try document(aikana("status", "--json"))["overall"] as? String, "failure")
        XCTAssertEqual(try Data(contentsOf: history), before)
        XCTAssertEqual(try modified(history), written)
    }

    func testStatusAsJSONReportsAConfigProblemInTheDocument() throws {
        try write("{ version: 1, colour: 'red', jobs: [] }", to: config)

        let problem = try problem(in: aikana("status", "--json"))

        XCTAssertEqual(problem["kind"] as? String, "config")
        XCTAssertEqual(problem["path"] as? String, config.path)
    }

    func testStatusAsJSONReportsAHistoryProblemInTheDocument() throws {
        try write("not a history", to: history)

        let problem = try problem(in: aikana("status", "--json"))

        XCTAssertEqual(problem["kind"] as? String, "history")
        XCTAssertEqual(problem["path"] as? String, history.path)
        XCTAssertEqual(try String(contentsOf: history, encoding: .utf8), "not a history")
    }

    // MARK: - Arguments

    /// `--config` wins over the environment, and `--json` may come before or after it.
    func testTheConfigNamedInTheArgumentsIsUsed() throws {
        let other = folder.appending(path: "other.json5")
        try writeConfig(to: other, jobs: ["b", "c"])

        XCTAssertEqual(try aikana("validate", "--config", other.path).output, "\(other.path): OK, 2 jobs on 1 hosts\n")
        for arguments in [["--json", "--config", other.path], ["--config", other.path, "--json"]] {
            let document = try document(aikana(["status"] + arguments))
            XCTAssertEqual(document["config_path"] as? String, other.path, "\(arguments)")
            let jobs = try XCTUnwrap(document["jobs"] as? [[String: Any]])
            XCTAssertEqual(jobs.map { $0["id"] as? String }, ["b", "c"], "\(arguments)")
        }
        XCTAssertEqual(try aikana("status", "--config", other.path).exitCode, 0)
        XCTAssertEqual(try HistoryFile(url: history).load().jobs.keys.sorted(), ["b", "c"])
    }

    func testWrongArgumentsAreAUsageErrorWithNothingOnStandardOutput() throws {
        let wrong = [
            ["stats"], ["--json"],
            ["validate", "--config"], ["validate", "--json"], ["validate", "config.json5"],
            ["status", "--config"], ["status", "now"], ["status", "--config", config.path, "now"],
            ["status", "--json", "--config"], ["status", "--json", "now"]
        ]
        for arguments in wrong {
            let result = try aikana(arguments)
            XCTAssertEqual(result.exitCode, 64, "\(arguments)")
            XCTAssertEqual(result.output, "", "\(arguments)")
            XCTAssertTrue(result.errorOutput.hasPrefix("aikana: "), "\(arguments): \(result.errorOutput)")
            XCTAssertTrue(result.errorOutput.contains("Usage:"), "\(arguments): \(result.errorOutput)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.path))
    }

    func testHelpIsShownWhenAskedForAndWithoutArguments() throws {
        for arguments in [[], ["--help"], ["-h"]] {
            let result = try aikana(arguments)
            XCTAssertEqual(result.exitCode, 0, "\(arguments)")
            XCTAssertTrue(result.output.hasPrefix("Usage:\n"), "\(arguments): \(result.output)")
        }
    }

    // MARK: - Running it

    private func aikana(_ arguments: String..., history: URL? = nil) throws -> CommandResult {
        try aikana(arguments, history: history)
    }

    /// `env` sets what the tool is to see, on top of what this process has.
    private func aikana(_ arguments: [String], history: URL? = nil) throws -> CommandResult {
        let tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/aikana")
        let variables = [
            "CFFIXED_USER_HOME=\(home.path)",
            "\(ConfigLocation.environmentVariable)=\(config.path)",
            "\(HistoryFile.environmentVariable)=\((history ?? self.history).path)"
        ]
        return try ProcessCommandRunner().run("/usr/bin/env", arguments: variables + [tool.path] + arguments, timeout: 30)
    }

    private func document(_ result: CommandResult) throws -> [String: Any] {
        XCTAssertEqual(result.exitCode, 0, result.errorOutput)
        XCTAssertEqual(result.errorOutput, "")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: result.outputData) as? [String: Any])
    }

    private func problem(in result: CommandResult) throws -> [String: Any] {
        let document = try document(result)
        XCTAssertEqual(document["overall"] as? String, "needs_attention")
        return try XCTUnwrap(document["problem"] as? [String: Any])
    }

    // MARK: - Files

    /// A config of jobs known only by a file, all of them the one that `setUp` makes. They are due half a day from
    /// now, so no scheduled time passes during a test and the file alone decides.
    private func writeConfig(to url: URL, jobs: [String]) throws {
        let file = folder.appending(path: "a.txt").path
        let due = Calendar.current.dateComponents([.hour, .minute], from: Date().addingTimeInterval(12 * 3600))
        let time = String(format: "%02d:%02d", due.hour ?? 0, due.minute ?? 0)
        let check = "{ type: 'file-age', path: '\(file)', maxAge: '1d' }"
        let entries = jobs.map { "{ id: '\($0)', schedule: { daily: '\(time)' }, checks: [\(check)] }" }
        try write("{ version: 1, jobs: [\(entries.joined(separator: ", "))] }", to: url)
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func modified(_ url: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }
}
