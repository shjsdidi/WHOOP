import XCTest
@testable import StrandAnalytics

/// Pins the smart-wake light-sleep detector (#207). The oracle is the Android `SleepWindowWatcherTest`:
/// same fixtures, same expectations, so the two platforms cannot drift. The detector only ADVISES an
/// earlier wake — it can never cancel the strap's firmware alarm — so these tests assert the heuristic
/// fires once on a real HR rise and stays quiet otherwise.
final class SleepWindowWatcherTests: XCTestCase {

    private func watcher() -> SleepWindowWatcher {
        SleepWindowWatcher(riseBpm: 6, minSamples: 5, troughCeilingBpm: 90)
    }

    func testStaysQuietBeforeEnoughSamples() {
        let w = watcher()
        // Even a spike before the warm-up sample count is reached must not fire.
        for _ in 0..<4 { XCTAssertFalse(w.shouldWake(80)) }
    }

    func testFiresOnceOnRiseAboveTrough() {
        let w = watcher()
        // Settle near a trough of 50 bpm over the warm-up window.
        for _ in 0..<6 { XCTAssertFalse(w.shouldWake(50)) }
        // A clear rise of >= 6 bpm above the trough = lighter phase → fire exactly once.
        XCTAssertTrue(w.shouldWake(58))
        // No re-fire on subsequent readings.
        XCTAssertFalse(w.shouldWake(60))
        XCTAssertFalse(w.shouldWake(58))
    }

    func testSmallWobbleDoesNotFire() {
        let w = watcher()
        for _ in 0..<6 { XCTAssertFalse(w.shouldWake(52)) }
        // +4 is below the 6 bpm threshold.
        XCTAssertFalse(w.shouldWake(56))
    }

    func testIgnoresNonPositiveHr() {
        let w = watcher()
        for _ in 0..<6 { XCTAssertFalse(w.shouldWake(50)) }
        // No live HR (0) must never trip the wake — that's the BLE-down case where the firmware alarm
        // is the only thing that should wake the user.
        XCTAssertFalse(w.shouldWake(0))
        XCTAssertFalse(w.shouldWake(-1))
    }

    func testHighBriefSpikeDoesNotPoisonTheTrough() {
        let w = watcher()
        // A brief got-up-to-the-bathroom spike above the ceiling must not be recorded as the trough,
        // so the later genuine trough still anchors the rise detection.
        XCTAssertFalse(w.shouldWake(120))
        for _ in 0..<6 { XCTAssertFalse(w.shouldWake(48)) }
        XCTAssertTrue(w.shouldWake(55))   // 55 is +7 over the real trough of 48
    }

    func testDiagnosticsReportWhatTheDetectorActuallySaw() {
        // #1858: the accessors REPORT state, never change a decision.
        let w = watcher()
        XCTAssertNil(w.trough)
        XCTAssertEqual(w.samples, 0)
        XCTAssertFalse(w.hasFired)

        // Awake for the whole window, every reading above the ceiling: no trough is ever established.
        for _ in 0..<6 { XCTAssertFalse(w.shouldWake(110)) }
        XCTAssertNil(w.trough)
        XCTAssertEqual(w.samples, 6)      // HR WAS arriving - the log must be able to say so
        XCTAssertFalse(w.hasFired)

        // A sleeping feed establishes a trough and fires; the accessors follow.
        let w2 = watcher()
        for _ in 0..<6 { _ = w2.shouldWake(50) }
        XCTAssertEqual(w2.trough, 50)
        XCTAssertTrue(w2.shouldWake(58))
        XCTAssertTrue(w2.hasFired)
    }

    func testResetClearsState() {
        let w = watcher()
        for _ in 0..<6 { _ = w.shouldWake(50) }
        XCTAssertTrue(w.shouldWake(58))
        w.reset()
        // After reset the warm-up gate applies again.
        XCTAssertFalse(w.shouldWake(58))
    }

    func testDefaultsMatchAndroid() {
        // Android's production defaults: riseBpm 6, minSamples 30, ceiling 90.
        let early = SleepWindowWatcher()
        for _ in 0..<28 { XCTAssertFalse(early.shouldWake(50)) }
        XCTAssertFalse(early.shouldWake(56))   // 29th sample: still warming up
        let w = SleepWindowWatcher()
        for _ in 0..<29 { XCTAssertFalse(w.shouldWake(50)) }
        XCTAssertTrue(w.shouldWake(56))        // 30th sample: warm-up done, +6 over the trough of 50
        let ceiling = SleepWindowWatcher()
        XCTAssertFalse(ceiling.shouldWake(91)) // above the 90 bpm ceiling: never a trough candidate
        XCTAssertNil(ceiling.trough)
    }
}
