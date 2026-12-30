@testable import Aikana
import AikanaCore
import XCTest

/// When the model looks by itself: on its timer and after a wake, and not twice for one wake.
@MainActor
final class WatchModelTimingTests: WatchModelTestCase {
    func testAWakeCausesALook() async {
        let rounds = Rounds([looked()])
        let model = model(rounds: rounds)
        await model.refresh()

        wake.value = Date()
        await model.refreshAfterWake()

        let count = await rounds.count
        XCTAssertEqual(count, 2)
    }

    /// The timer ran out during the sleep, so its look began right after the wake and before the wake was told.
    func testAWakeCausesNoSecondLookWhenTheTimerHasLookedSince() async {
        let rounds = Rounds([looked()])
        let model = model(rounds: rounds)
        await model.refresh()

        wake.value = Date()
        await rounds.holdNext()
        let byTimer = Task { await model.refresh() }
        while await rounds.count < 2 {
            await Task.yield()
        }
        await model.refreshAfterWake()
        await rounds.release()
        await byTimer.value
        await model.refreshAfterWake()

        let count = await rounds.count
        XCTAssertEqual(count, 2)
    }

    /// Part of what that look found is from before the sleep.
    func testAWakeDuringALookFromBeforeTheSleepCausesOneMore() async {
        let rounds = Rounds([looked()])
        let model = model(rounds: rounds)
        await rounds.holdNext()
        let before = Task { await model.refresh() }
        while await rounds.count < 1 {
            await Task.yield()
        }

        wake.value = Date()
        await model.refreshAfterWake()
        await rounds.release()
        await before.value

        let count = await rounds.count
        XCTAssertEqual(count, 2)
    }

    /// The time this Mac started must not stand in for a wake that is not known: every look began after it.
    func testTheTimeOfTheLastWakeIsNeverTheTimeTheMacStarted() throws {
        let bootedAt = try XCTUnwrap(SystemUptime.bootedAt())

        XCTAssertNotEqual(WatchModel.lastWake(), bootedAt)
    }

    func testAWakeCausesALookWhenItsTimeIsNotKnown() async {
        let rounds = Rounds([looked()])
        let model = model(rounds: rounds)
        await model.refresh()

        await model.refreshAfterWake()

        let count = await rounds.count
        XCTAssertEqual(count, 2)
    }

    func testTheTimerCountsFromTheEndOfTheLatestLook() async {
        let rounds = Rounds([looked()])
        let model = model(rounds: rounds)
        XCTAssertEqual(model.timeUntilNextLook(), .zero)

        let before = ContinuousClock.now
        await model.refresh()
        let after = ContinuousClock.now

        // Any look counts, also one after a wake: the timer then waits for a whole interval again.
        XCTAssertGreaterThan(model.timeUntilNextLook(now: before.advanced(by: .seconds(59))), .zero)
        XCTAssertLessThanOrEqual(model.timeUntilNextLook(now: after), WatchModel.lookInterval)
        XCTAssertEqual(model.timeUntilNextLook(now: after.advanced(by: .seconds(60))), .zero)
        XCTAssertEqual(model.timeUntilNextLook(now: after.advanced(by: .seconds(8 * 3600))), .zero)
    }

    func testTheTimerDoesNotAskForALookWhileOneIsUnderWay() async {
        let rounds = Rounds([looked()])
        let model = model(rounds: rounds)
        await rounds.holdNext()
        let slow = Task { await model.refresh() }
        while await rounds.count < 1 {
            await Task.yield()
        }

        XCTAssertEqual(model.timeUntilNextLook(now: .now.advanced(by: .seconds(600))), WatchModel.busyInterval)

        await rounds.release()
        await slow.value
    }

    /// The loops themselves: the first look comes at once, and a wake told twice is looked at once.
    func testStartedItLooksAtOnceAndOnceMoreAfterAWake() async {
        let rounds = Rounds([looked()])
        let model = model(rounds: rounds)
        let (wakes, told) = AsyncStream<Void>.makeStream()
        model.start(wakes: wakes)
        while model.lastLooked == nil || model.isLooking {
            await Task.yield()
        }

        wake.value = Date()
        told.yield()
        told.yield()
        while await rounds.count < 2 || model.isLooking {
            await Task.yield()
        }
        for _ in 0..<100 {
            await Task.yield()
        }

        let count = await rounds.count
        XCTAssertEqual(count, 2)
    }
}
