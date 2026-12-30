import AikanaCore
import AppKit
import Foundation

extension WatchModel {
    /// The model for the real thing: this Mac, the user's config and history files.
    ///
    /// With `hostingTests` it leaves the disk alone and does not listen for clicked notifications.
    static func live(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        hostingTests: Bool = isHostingTests
    ) -> WatchModel {
        let variables = ProcessInfo.processInfo.environment
        let configURL = ConfigLocation.resolve(explicitPath: nil, environment: variables, homeDirectory: home)
        let historyFile = historyFile(environment: variables, homeDirectory: home)
        let watch = JobWatch(
            homeDirectory: home,
            userID: getuid(),
            // The folder is made at once, so a test run goes without.
            controlDirectory: hostingTests ? nil : home.appending(path: JobWatch.defaultControlDirectory)
        )
        let session = WatchSession(configURL: configURL, historyFile: historyFile, watch: watch)
        let notifier = SystemNotifier()
        let model = WatchModel(environment: Environment(
            configURL: configURL,
            historyURL: historyFile.url,
            round: {
                // Looking runs programs and reads files; it stays off the main thread.
                await Task.detached { session.round(clock: { Date() }, calendar: .current, announce: true) }.value
            },
            configFingerprint: { fingerprint(of: configURL) },
            readLog: { path, host in
                await Task.detached { readLog(path, on: host, watch: watch) }.value
            },
            deliver: { await notifier.deliver($0) },
            requestNotificationPermission: { await notifier.requestPermission() },
            readSwitch: { UserDefaults.standard.object(forKey: $0) as? Bool },
            writeSwitch: { UserDefaults.standard.set($1, forKey: $0) },
            wokeAt: lastWake
        ))
        notifier.onOpen = { [weak model] jobID in
            model?.showJob(withID: jobID)
            PanelOpener.open()
        }
        if !hostingTests {
            notifier.activate()
        }
        return model
    }

    /// The history file this build uses. A Debug build has its own: sharing the installed app's would use up the
    /// notifications that app has yet to give, and could leave it a history it cannot read.
    nonisolated static func historyFile(environment: [String: String], homeDirectory: URL) -> HistoryFile {
        #if DEBUG
        let defaultPath = "Library/Application Support/Aikana Dev/history.json"
        #else
        let defaultPath = HistoryFile.defaultRelativePath
        #endif
        return HistoryFile(environment: environment, homeDirectory: homeDirectory, defaultPath: defaultPath)
    }

    nonisolated static func readLog(_ path: String, on host: WatchedHost, watch: JobWatch) -> LogText {
        do throws(HostAccessError) {
            return try watch.logTail(of: path, on: host).map(LogText.text) ?? .missing
        } catch {
            return .unreadable(error.message)
        }
    }

    /// The file's identity, size and time of writing, following links. Saving a file in any way changes one.
    nonisolated static func fingerprint(of url: URL) -> String {
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            return "absent"
        }
        return "\(info.st_ino) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    /// When this Mac last woke, for telling whether a look is from before the wake.
    nonisolated static let lastWake: @Sendable () -> Date? = { SystemUptime.wokeAt() }

    /// Yields each time the Mac wakes from sleep.
    static func systemWakes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let center = NSWorkspace.shared.notificationCenter
            let observer = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                continuation.yield()
            }
            // The observer is only ever handed back to the notification center.
            nonisolated(unsafe) let token = observer
            continuation.onTermination = { _ in
                center.removeObserver(token)
            }
        }
    }

    /// Whether this process is a test run. The app is launched to host the tests, and must not then look at
    /// the user's jobs or write the user's history.
    static var isHostingTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
