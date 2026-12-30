@testable import Aikana
import AikanaCore
import XCTest

@MainActor
final class AikanaTests: XCTestCase {
    func testAppLinksTheEngine() {
        XCTAssertFalse(AikanaCore.version.isEmpty)
    }

    func testTheAppDoesNotWatchWhileItHostsTests() {
        XCTAssertTrue(WatchModel.isHostingTests)
    }

    func testTheAppDoesNotUpdateItselfWhileItHostsTests() {
        XCTAssertNil(Updater.forThisBuild(hostingTests: true))
    }

    #if DEBUG
    func testADebugBuildDoesNotUseTheInstalledAppsHistory() {
        let home = URL(fileURLWithPath: "/Users/example")
        XCTAssertEqual(
            WatchModel.historyFile(environment: [:], homeDirectory: home).url.path,
            "/Users/example/Library/Application Support/Aikana Dev/history.json"
        )
        XCTAssertEqual(
            WatchModel.historyFile(environment: ["AIKANA_HISTORY": "/tmp/h.json"], homeDirectory: home).url.path,
            "/tmp/h.json"
        )
    }

    func testTheRunningAppUsesTheHistoryFileOfItsBuild() {
        let expected = WatchModel.historyFile(
            environment: ProcessInfo.processInfo.environment,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
        XCTAssertEqual(WatchModel.live().historyURL, expected.url)
    }
    #endif

    /// The `aikana` command line tool ships inside the app, at the same version.
    func testTheCommandLineToolShipsInsideTheApp() throws {
        let tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/aikana")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: tool.path), "no tool at \(tool.path)")

        let result = try ProcessCommandRunner().run(tool.path, arguments: ["--version"], timeout: 10)
        let appVersion = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.output, "aikana \(appVersion)\n")
        XCTAssertEqual(appVersion, AikanaCore.version)
    }
}
