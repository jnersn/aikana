@testable import AikanaCore
import XCTest

final class SystemUptimeTests: XCTestCase {
    /// The kernel says zero for a wake that never happened. That is no time at all, not 1970.
    func testAZeroFromTheKernelIsNoTime() {
        XCTAssertNil(SystemUptime.date(of: timeval(tv_sec: 0, tv_usec: 0)))
        XCTAssertEqual(SystemUptime.date(of: timeval(tv_sec: 100, tv_usec: 500_000)), Date(timeIntervalSince1970: 100.5))
    }

    /// The start stands in for an unknown wake only where the question is since when the Mac has been awake.
    func testOnlyAwakeSinceFallsBackToTheStart() throws {
        let bootedAt = try XCTUnwrap(SystemUptime.bootedAt())

        XCTAssertNotEqual(SystemUptime.wokeAt(), bootedAt)
        XCTAssertEqual(SystemUptime.awakeSince(), max(SystemUptime.wokeAt() ?? bootedAt, bootedAt))
    }
}
