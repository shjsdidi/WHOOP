import XCTest
@testable import StrandAnalytics

/// Pins the Whoop maison indicators. Expected values for the non-trivial fixtures come from a Python twin of
/// `MyIndicators` (the same oracle idea as the Swift ↔ Kotlin parity tests): tau 40, SRI 77.78, alertness
/// best window at +8 h, HRV CV 0.6925 %, Spearman with ties 0.40923.
final class MyIndicatorsTests: XCTestCase {

    private typealias MI = MyIndicators

    private func night(start: Int = 0, end: Int = 28_800, stages: [StageSegment] = [],
                       hr: [MI.HRPoint] = [], wakeHr: [MI.HRPoint] = []) -> MI.Night {
        MI.Night(day: "2026-12-10", start: start, end: end, stages: stages, hr: hr, wakeHr: wakeHr)
    }

    // MARK: 1. Floor timing

    func testFloorTimingFindsTheLowHalfHour() {
        // 60 bpm all night, 48 bpm from 6 h to 6 h 30 → the floor starts at 6 h = 0.75 of an 8 h night.
        let hr = stride(from: 0, to: 28_800, by: 300).map { MI.HRPoint(ts: $0, bpm: (21_600..<23_400).contains($0) ? 48 : 60) }
        let r = MI.floorTiming(night(hr: hr))
        XCTAssertEqual(r?.ts, 21_600)
        XCTAssertEqual(r?.fraction ?? -1, 0.75, accuracy: 1e-9)
    }

    func testFloorTimingNeedsAnHourOfData() {
        let hr = stride(from: 0, to: 3_000, by: 300).map { MI.HRPoint(ts: $0, bpm: 55) }
        XCTAssertNil(MI.floorTiming(night(hr: hr)))
    }

    // MARK: 2. Settling tau

    func testSettlingTauRecoversTheTimeConstant() {
        // HR = 50 + 20·e^(−t/40 min) for 4 h, then exactly 50: the fit must give τ = 40 min.
        let hr = stride(from: 0, to: 28_800, by: 300).map { t -> MI.HRPoint in
            MI.HRPoint(ts: t, bpm: t <= 14_400 ? 50 + 20 * exp(-(Double(t) / 60) / 40) : 50)
        }
        XCTAssertEqual(MI.settlingTau(night(hr: hr)) ?? -1, 40, accuracy: 1e-6)
    }

    func testSettlingTauNilOnAFlatNight() {
        let hr = stride(from: 0, to: 28_800, by: 300).map { MI.HRPoint(ts: $0, bpm: 55) }
        XCTAssertNil(MI.settlingTau(night(hr: hr)))
    }

    // MARK: 3. Wake rise

    func testWakeRiseIsPeakMinusLastTenMinutes() {
        let end = 28_800
        var pts = stride(from: end - 600, to: end, by: 60).map { MI.HRPoint(ts: $0, bpm: 52) }
        pts += stride(from: end, through: end + 900, by: 60).map { t -> MI.HRPoint in
            MI.HRPoint(ts: t, bpm: t == end + 300 ? 75 : 64)
        }
        XCTAssertEqual(MI.wakeRise(night(end: end, wakeHr: pts)) ?? -1, 23, accuracy: 1e-9)
    }

    // MARK: 11–12. Latencies

    func testLatenciesFromStages() {
        let stages = [StageSegment(start: 0, end: 900, stage: "wake"),
                      StageSegment(start: 900, end: 3_600, stage: "light"),
                      StageSegment(start: 3_600, end: 5_400, stage: "deep"),
                      StageSegment(start: 5_400, end: 6_000, stage: "rem")]
        let n = night(stages: stages)
        XCTAssertEqual(MI.sleepLatency(n) ?? -1, 15, accuracy: 1e-9)
        XCTAssertEqual(MI.remLatency(n) ?? -1, 75, accuracy: 1e-9)
        XCTAssertNil(MI.sleepLatency(night()))
        XCTAssertNil(MI.remLatency(night(stages: Array(stages.prefix(3)))))
    }

    // MARK: 6. Social jet lag

    func testSocialJetLag() {
        let work = (2...6).map { MI.NightTiming(wakeWeekday: $0, midsleepMinute: 180) }   // 03:00
        let free = [1, 7].map { MI.NightTiming(wakeWeekday: $0, midsleepMinute: 300) }   // 05:00
        XCTAssertEqual(MI.socialJetLag(work + free) ?? -1, 2, accuracy: 1e-9)
        // Across midnight: 23:30 on work nights, 00:30 on free nights = 1 h, not 23 h.
        let w2 = (2...6).map { MI.NightTiming(wakeWeekday: $0, midsleepMinute: 1_410) }
        let f2 = [1, 7].map { MI.NightTiming(wakeWeekday: $0, midsleepMinute: 30) }
        XCTAssertEqual(MI.socialJetLag(w2 + f2) ?? -1, 1, accuracy: 1e-9)
        XCTAssertNil(MI.socialJetLag(work))
    }

    // MARK: 7. Sleep Regularity Index

    func testSleepRegularityIndex() {
        let from = 12 * 3_600, to = from + 7 * 86_400
        let regular = (0..<7).map { (start: $0 * 86_400 + 23 * 3_600, end: $0 * 86_400 + 31 * 3_600) }
        XCTAssertEqual(MI.sleepRegularityIndex(asleep: regular, from: from, to: to) ?? -1, 100, accuracy: 1e-9)
        let shifted = (0..<7).map { d -> (start: Int, end: Int) in
            let late = d == 2 || d == 5
            return (start: d * 86_400 + (late ? 25 : 23) * 3_600, end: d * 86_400 + (late ? 33 : 31) * 3_600)
        }
        XCTAssertEqual(MI.sleepRegularityIndex(asleep: shifted, from: from, to: to) ?? -1, 77.7777777778, accuracy: 1e-6)
        XCTAssertNil(MI.sleepRegularityIndex(asleep: regular, from: from, to: from + 2 * 86_400))
    }

    // MARK: 8. Alertness

    func testAlertnessCurveShape() {
        let sleeps = (0..<5).map { (start: $0 * 86_400 + 23 * 3_600, end: $0 * 86_400 + 31 * 3_600) }
        let day = MI.alertness(sleeps: sleeps, wakeClockHour: 7, midsleepHour: 3)
        XCTAssertEqual(day?.hourly.count, 18)
        XCTAssertEqual(day?.bestStartHour, 8)            // 15:00–17:00 for a 07:00 wake
        XCTAssertNil(day?.dipHour)
        XCTAssertEqual(day?.hourly[0] ?? -1, 7.649, accuracy: 1e-3)   // sleep inertia right after waking
        XCTAssertEqual(day?.hourly[9] ?? -1, 13.371, accuracy: 1e-3)  // the afternoon peak
        XCTAssertNil(MI.alertness(sleeps: [], wakeClockHour: 7, midsleepHour: 3))
    }

    // MARK: 9. Polarisation

    func testPolarisation() {
        var hr = (0..<60).map { MI.HRPoint(ts: $0 * 60, bpm: 140) }      // 70 % of 200: easy
        hr += (60..<80).map { MI.HRPoint(ts: $0 * 60, bpm: 170) }        // 85 %: threshold
        hr += (80..<100).map { MI.HRPoint(ts: $0 * 60, bpm: 184) }       // 92 %: hard
        hr += (100..<400).map { MI.HRPoint(ts: $0 * 60, bpm: 70) }       // daily life, not counted
        let p = MI.polarisation(hr, hrMax: 200)
        XCTAssertEqual(p?.easy ?? -1, 0.6, accuracy: 1e-9)
        XCTAssertEqual(p?.threshold ?? -1, 0.2, accuracy: 1e-9)
        XCTAssertEqual(p?.hard ?? -1, 0.2, accuracy: 1e-9)
        XCTAssertNil(MI.polarisation(Array(hr.suffix(300)), hrMax: 200))
    }

    // MARK: 10. HRV stability

    func testHrvStability() {
        XCTAssertEqual(MI.hrvStability([60, 62, 58, 61, 59, 63, 60]) ?? -1, 0.6925180846, accuracy: 1e-8)
        XCTAssertNil(MI.hrvStability([60, 62, 58, 61]))
        XCTAssertEqual(MI.hrvStabilitySeries([60, 62, 58, 61, 59, 63, 60]).count, 3)
    }

    // MARK: 15. Caffeine

    func testCaffeineResponse() {
        let at = 36_000
        var hr = stride(from: at - 1_800, to: at, by: 60).map { MI.HRPoint(ts: $0, bpm: 60) }
        hr += stride(from: at + 1_800, through: at + 5_400, by: 60).map { MI.HRPoint(ts: $0, bpm: 64) }
        XCTAssertEqual(MI.caffeineResponse(at: at, hr: hr) ?? -1, 4, accuracy: 1e-9)
        hr.append(MI.HRPoint(ts: at + 3_000, bpm: 115))   // moving: unreadable
        XCTAssertNil(MI.caffeineResponse(at: at, hr: hr))
        XCTAssertEqual(MI.caffeineSensitivity([4, 2, 6]) ?? -1, 4, accuracy: 1e-9)
        XCTAssertNil(MI.caffeineSensitivity([4, 2]))
    }

    // MARK: 16. Workout cut-off

    func testWorkoutCutoffHour() {
        let w = [MI.WorkoutNight(endHour: 17, restingHrDelta: 0.5), MI.WorkoutNight(endHour: 18, restingHrDelta: 1),
                 MI.WorkoutNight(endHour: 21, restingHrDelta: 3), MI.WorkoutNight(endHour: 22, restingHrDelta: 4)]
        XCTAssertEqual(MI.workoutCutoffHour(w), 19)
        let none = w.map { MI.WorkoutNight(endHour: $0.endHour, restingHrDelta: 0.5) }
        XCTAssertNil(MI.workoutCutoffHour(none))
    }

    // MARK: 17. Weekend cost

    func testWeekendCost() {
        let days = Array(repeating: (weekday: 2, charge: 50.0), count: 2) + Array(repeating: (weekday: 3, charge: 50.0), count: 2)
            + Array(repeating: (weekday: 4, charge: 60.0), count: 4)
        XCTAssertEqual(MI.weekendCost(days) ?? 0, -10, accuracy: 1e-9)
        XCTAssertNil(MI.weekendCost(Array(days.prefix(3))))
    }

    // MARK: 19. Sleep and results

    func testSpearman() {
        let x = (1...10).map(Double.init)
        XCTAssertEqual(MI.spearman(x, x.map { 2 * $0 }) ?? 0, 1, accuracy: 1e-12)
        XCTAssertEqual(MI.spearman(x, x.reversed()) ?? 0, -1, accuracy: 1e-12)
        XCTAssertEqual(MI.spearman([1, 2, 2, 3, 4, 5, 5, 6, 7, 8], [3, 1, 4, 1, 5, 9, 2, 6, 5, 3]) ?? 0,
                       0.4092327064, accuracy: 1e-9)
        XCTAssertNil(MI.spearman(Array(x.prefix(7)), Array(x.prefix(7))))
    }

    func testStrongestResultLinkPicksTheTrackingItem() {
        var sleep: [String: Double] = [:], charge: [String: Double] = [:]
        var focus: [String: Double] = [:], noise: [String: Double] = [:]
        let pattern: [Double] = [3, 1, 4, 1, 5, 9, 2, 6, 5, 3]
        for i in 0..<10 {
            let day = String(format: "2026-11-%02d", i + 1)
            sleep[day] = 360 + Double(i) * 15
            charge[day] = 40 + Double(i) * 3
            focus[day] = 1 + Double(i) / 2          // rises with sleep: ρ = 1
            noise[day] = pattern[i]
        }
        let link = MI.strongestResultLink(values: ["Concentration": focus, "Bruit": noise],
                                          sleepMinutes: sleep, charge: charge)
        XCTAssertEqual(link?.item, "Concentration")
        XCTAssertEqual(link?.withSleep ?? 0, 1, accuracy: 1e-12)
        XCTAssertEqual(link?.days, 10)
    }

    // MARK: 20. Habits

    func testHabitEffects() {
        var nights: [String: MI.OnsetReadings] = [:]
        var screen: [String: Bool] = [:]
        for i in 0..<6 {
            let day = "2026-11-0\(i + 1)"
            let late = i < 3
            screen[day] = late
            nights[day] = MI.OnsetReadings(latency: late ? 30 : 10, floorFraction: late ? 0.6 : 0.4, tau: nil)
        }
        let effects = MI.habitEffects(answers: ["Écran le soir": screen], nights: nights)
        XCTAssertEqual(effects.count, 1)
        XCTAssertEqual(effects.first?.latencyDelta ?? 0, 20, accuracy: 1e-9)
        XCTAssertEqual(effects.first?.floorDelta ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertNil(effects.first?.tauDelta)
        XCTAssertTrue(MI.habitEffects(answers: ["Rare": ["2026-11-01": true]], nights: nights).isEmpty)
    }
}
