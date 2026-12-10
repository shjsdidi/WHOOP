import Foundation

/// Whoop maison fork — fifteen extra personal readings built only from data NOOP already stores (heart-rate
/// buckets, sleep sessions and their stages, nightly HRV, Charge, workouts, the journal, the caffeine log).
///
/// PURE: no store, no clock, no calendar. The caller resolves local time (wake weekday, clock minutes) and
/// passes plain values, so every function here is testable with literals. Every result is descriptive and
/// personal — compared with the user's own history, never a medical claim — and every function returns nil
/// rather than a guess when it has too little to go on.
public enum MyIndicators {

    // MARK: - Inputs

    /// One heart-rate reading: a bucket mean at `ts` (unix seconds).
    public struct HRPoint: Equatable, Sendable {
        public let ts: Int
        public let bpm: Double
        public init(ts: Int, bpm: Double) { self.ts = ts; self.bpm = bpm }
    }

    /// One main sleep, as the caller assembled it from a `CachedSleepSession`.
    public struct Night: Equatable, Sendable {
        /// Wake day, YYYY-MM-DD (local), the same key as `DailyMetric.day`.
        public let day: String
        /// In-bed start (the session's effective start) and end, unix seconds.
        public let start: Int
        public let end: Int
        /// Decoded stage timeline (`wake` / `light` / `deep` / `rem`), possibly empty.
        public let stages: [StageSegment]
        /// Night heart rate, one point per bucket (5 min in the app), between start and end.
        public let hr: [HRPoint]
        /// Heart rate around the wake (1 min buckets, from 15 min before to 20 min after `end`).
        public let wakeHr: [HRPoint]
        public init(day: String, start: Int, end: Int, stages: [StageSegment],
                    hr: [HRPoint], wakeHr: [HRPoint]) {
            self.day = day; self.start = start; self.end = end
            self.stages = stages; self.hr = hr; self.wakeHr = wakeHr
        }
    }

    // MARK: - Small helpers

    public static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        let n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    public static func mean(_ v: [Double]) -> Double? {
        v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }

    /// Mean of the points in [t, t + 30 min) for each point: the lowest such mean, and where it starts.
    /// Windows with fewer than 3 points are ignored, so one stray low bucket can't be the floor.
    static func lowestRollingMean(_ hr: [HRPoint], window: Int = 1800) -> (ts: Int, bpm: Double)? {
        let pts = hr.sorted { $0.ts < $1.ts }
        var best: (ts: Int, bpm: Double)?
        for i in pts.indices {
            var sum = 0.0
            var n = 0
            var j = i
            while j < pts.count && pts[j].ts < pts[i].ts + window {
                sum += pts[j].bpm; n += 1; j += 1
            }
            guard n >= 3 else { continue }
            let m = sum / Double(n)
            if best == nil || m < best!.bpm { best = (pts[i].ts, m) }
        }
        return best
    }

    /// First moment of sleep: start of the first non-wake stage, or the in-bed start without stages.
    static func sleepOnset(_ night: Night) -> Int {
        night.stages.sorted { $0.start < $1.start }.first { $0.stage != "wake" }?.start ?? night.start
    }

    // MARK: - 1. Night heart-rate floor timing

    /// Where in the night the heart rate bottoms out (lowest 30-min mean), as a fraction of the night
    /// (0 = bedtime, 1 = wake). Early is a body that settled quickly; late often follows a late meal,
    /// alcohol, late training or stress.
    public static func floorTiming(_ night: Night) -> (fraction: Double, ts: Int)? {
        guard night.end > night.start, night.hr.count >= 12,
              let low = lowestRollingMean(night.hr) else { return nil }
        let f = Double(low.ts - night.start) / Double(night.end - night.start)
        return (min(1, max(0, f)), low.ts)
    }

    // MARK: - 2. Settling speed after falling asleep

    /// Time constant τ (minutes) of the heart rate's descent after sleep onset: HR(t) ≈ floor + A·e^(−t/τ),
    /// fitted as a straight line through ln(HR − floor) over the first 2 hours. Small τ = you unwind fast.
    public static func settlingTau(_ night: Night) -> Double? {
        guard let floor = lowestRollingMean(night.hr)?.bpm else { return nil }
        let onset = sleepOnset(night)
        var xs: [Double] = []
        var ys: [Double] = []
        for p in night.hr where p.ts >= onset && p.ts <= onset + 7200 {
            let excess = p.bpm - floor
            guard excess >= 1.5 else { continue }
            xs.append(Double(p.ts - onset) / 60)
            ys.append(log(excess))
        }
        guard xs.count >= 5, let mx = mean(xs), let my = mean(ys) else { return nil }
        var sxy = 0.0
        var sxx = 0.0
        for i in xs.indices {
            sxy += (xs[i] - mx) * (ys[i] - my)
            sxx += (xs[i] - mx) * (xs[i] - mx)
        }
        guard sxx > 0 else { return nil }
        let slope = sxy / sxx
        guard slope < 0 else { return nil }
        let tau = -1 / slope
        return (5...300).contains(tau) ? tau : nil
    }

    // MARK: - 3. Heart-rate rise at wake

    /// How much the heart rate jumps when you wake: highest 1-min mean in the 15 min after the end of
    /// sleep, minus the mean of the last 10 min of sleep. Read against your own usual rise.
    public static func wakeRise(_ night: Night) -> Double? {
        let before = night.wakeHr.filter { $0.ts >= night.end - 600 && $0.ts < night.end }.map(\.bpm)
        let after = night.wakeHr.filter { $0.ts >= night.end && $0.ts <= night.end + 900 }.map(\.bpm)
        guard before.count >= 3, after.count >= 3, let lying = mean(before), let peak = after.max() else { return nil }
        return peak - lying
    }

    // MARK: - 11. Time to fall asleep, 12. Time to first REM

    /// Minutes from getting into bed to the first sleep stage. Nil without a stage timeline.
    public static func sleepLatency(_ night: Night) -> Double? {
        guard night.stages.contains(where: { $0.stage != "wake" }) else { return nil }
        return max(0, Double(sleepOnset(night) - night.start) / 60)
    }

    /// Minutes from falling asleep to the first REM stage. Short (under ~60 min) suggests sleep pressure.
    public static func remLatency(_ night: Night) -> Double? {
        guard let rem = night.stages.sorted(by: { $0.start < $1.start }).first(where: { $0.stage == "rem" })
        else { return nil }
        return max(0, Double(rem.start - sleepOnset(night)) / 60)
    }

    // MARK: - 6. Social jet lag

    /// One night's timing, local: the wake weekday (Calendar: 1 = Sunday … 7 = Saturday) and the
    /// mid-sleep clock time in minutes since local midnight.
    public struct NightTiming: Equatable, Sendable {
        public let wakeWeekday: Int
        public let midsleepMinute: Int
        public init(wakeWeekday: Int, midsleepMinute: Int) {
            self.wakeWeekday = wakeWeekday; self.midsleepMinute = midsleepMinute
        }
    }

    /// Hours between the mid-sleep of free nights (waking Saturday or Sunday) and work nights (waking
    /// Monday to Friday). Above ~1 h, every Monday is a small jet lag.
    public static func socialJetLag(_ nights: [NightTiming]) -> Double? {
        // Minutes after noon, so a mid-sleep around midnight never wraps.
        func afterNoon(_ m: Int) -> Double { Double(((m - 720) % 1440 + 1440) % 1440) }
        let free = nights.filter { $0.wakeWeekday == 1 || $0.wakeWeekday == 7 }.map { afterNoon($0.midsleepMinute) }
        let work = nights.filter { (2...6).contains($0.wakeWeekday) }.map { afterNoon($0.midsleepMinute) }
        guard free.count >= 2, work.count >= 3, let f = median(free), let w = median(work) else { return nil }
        return abs(f - w) / 60
    }

    // MARK: - 7. Sleep Regularity Index

    /// Sleep Regularity Index (Phillips et al. 2017): the chance of being in the same state (asleep or
    /// awake) at the same minute 24 h apart, scaled to −100…100. `asleep` are the asleep spans (unix s);
    /// the grid runs minute by minute from `from` to `to`, which must span at least 3 days.
    public static func sleepRegularityIndex(asleep: [(start: Int, end: Int)], from: Int, to: Int) -> Double? {
        let minutes = (to - from) / 60
        guard minutes >= 3 * 1440 else { return nil }
        var state = [Bool](repeating: false, count: minutes)
        for span in asleep {
            let a = max(0, (span.start - from) / 60)
            let b = min(minutes, (span.end - from) / 60)
            if a < b { for i in a..<b { state[i] = true } }
        }
        let pairs = minutes - 1440
        var same = 0
        for i in 0..<pairs where state[i] == state[i + 1440] { same += 1 }
        return -100 + 200 * Double(same) / Double(pairs)
    }

    // MARK: - 8. Today's alertness curve (three-process model)

    /// One day of the simplified three-process alertness model (Åkerstedt & Folkard): homeostatic S
    /// (falls while awake, recovers while asleep), circadian C (peak in the afternoon, shifted with your
    /// mid-sleep, plus a small post-lunch dip) and sleep inertia W just after waking. Higher = more alert.
    public struct AlertnessDay: Equatable, Sendable {
        /// Alertness every hour from the wake (index 0) to 17 h later.
        public let hourly: [Double]
        /// Best 2-hour window, in hours after waking (its start).
        public let bestStartHour: Int
        /// Lowest point between 4 h and 9 h after waking when it is a real dip, else nil.
        public let dipHour: Int?
    }

    static let sAwakeFloor = 2.4, sAwakeRate = 0.0353, sSleepCeiling = 14.3, sSleepRate = 0.381

    /// - Parameters:
    ///   - sleeps: the recent sleeps (unix s), any order; the last one is the night just ended.
    ///   - wakeClockHour: local clock hour of the last wake (e.g. 7.25 for 07:15).
    ///   - midsleepHour: usual local mid-sleep clock hour (e.g. 3.5), which shifts the circadian peak.
    public static func alertness(sleeps: [(start: Int, end: Int)], wakeClockHour: Double,
                                 midsleepHour: Double) -> AlertnessDay? {
        let ordered = sleeps.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        guard !ordered.isEmpty else { return nil }
        // Run S across the recent sleeps so the morning value reflects the last few nights, not a guess.
        var s = 12.0
        var previousEnd: Int?
        for sl in ordered {
            if let pe = previousEnd, sl.start > pe {
                let awakeH = Double(sl.start - pe) / 3600
                s = sAwakeFloor + (s - sAwakeFloor) * exp(-sAwakeRate * awakeH)
            }
            let asleepH = Double(sl.end - sl.start) / 3600
            s = sSleepCeiling - (sSleepCeiling - s) * exp(-sSleepRate * asleepH)
            previousEnd = sl.end
        }
        let peak = 16.8 + (midsleepHour - 3.5)
        var hourly: [Double] = []
        for h in 0...17 {
            let t = Double(h)
            let sNow = sAwakeFloor + (s - sAwakeFloor) * exp(-sAwakeRate * t)
            let clock = wakeClockHour + t
            let c = 2.5 * cos(2 * Double.pi * (clock - peak) / 24)
                + 0.5 * cos(4 * Double.pi * (clock - (peak + 2.7)) / 24)
            let w = -5 * exp(-1.5 * t)
            hourly.append(sNow + c + w)
        }
        var bestStart = 1
        var bestValue = -Double.infinity
        for h in 1...14 {
            let v = (hourly[h] + hourly[h + 1] + hourly[h + 2]) / 3
            if v > bestValue { bestValue = v; bestStart = h }
        }
        var dip: Int?
        for h in 4...9 where hourly[h] < hourly[h - 1] && hourly[h] < hourly[h + 1] {
            if dip == nil || hourly[h] < hourly[dip!] { dip = h }
        }
        return AlertnessDay(hourly: hourly, bestStartHour: bestStart, dipHour: dip)
    }

    // MARK: - 9. Training polarisation

    /// Share of effort minutes (HR ≥ 60 % of max) spent easy (< 82 %), around threshold (82–89 %) and hard
    /// (≥ 89 %), from 1-min buckets. The classic reference is about 80 % easy.
    public static func polarisation(_ hr: [HRPoint], hrMax: Double) -> (easy: Double, threshold: Double, hard: Double)? {
        guard hrMax > 0 else { return nil }
        var easy = 0.0, threshold = 0.0, hard = 0.0
        for p in hr {
            let f = p.bpm / hrMax
            if f >= 0.89 { hard += 1 } else if f >= 0.82 { threshold += 1 } else if f >= 0.60 { easy += 1 }
        }
        let total = easy + threshold + hard
        guard total >= 30 else { return nil }
        return (easy / total, threshold / total, hard / total)
    }

    // MARK: - 10. HRV stability

    /// Coefficient of variation (%) of ln(HRV) over the last 7 nights (at least 5). A rising value while the
    /// average barely moves is a common sign that load is piling up.
    public static func hrvStability(_ nightlyHrv: [Double]) -> Double? {
        let last = Array(nightlyHrv.filter { $0 > 0 }.suffix(7))
        guard last.count >= 5 else { return nil }
        let logs = last.map { log($0) }
        guard let m = mean(logs), m > 0 else { return nil }
        let variance = logs.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(logs.count - 1)
        return sqrt(variance) / m * 100
    }

    /// The same value night after night (each over the 7 nights ending there), for a sparkline.
    public static func hrvStabilitySeries(_ nightlyHrv: [Double]) -> [Double] {
        let v = nightlyHrv.filter { $0 > 0 }
        guard v.count >= 5 else { return [] }
        return (5...v.count).compactMap { hrvStability(Array(v.prefix($0))) }
    }

    // MARK: - 15. Caffeine sensitivity

    /// Heart-rate change after one logged caffeine intake at `at` (unix s): median of the 1-min buckets
    /// 30–90 min after, minus the median of the 30 min before. Nil when either side is thin or when you
    /// were clearly moving (any bucket ≥ 110 bpm), since exercise would swamp the effect.
    public static func caffeineResponse(at: Int, hr: [HRPoint]) -> Double? {
        let before = hr.filter { $0.ts >= at - 1800 && $0.ts < at }.map(\.bpm)
        let after = hr.filter { $0.ts >= at + 1800 && $0.ts <= at + 5400 }.map(\.bpm)
        guard before.count >= 10, after.count >= 20,
              !(before + after).contains(where: { $0 >= 110 }),
              let b = median(before), let a = median(after) else { return nil }
        return a - b
    }

    /// Your usual response: the median over intakes that could be read (at least 3).
    public static func caffeineSensitivity(_ responses: [Double]) -> Double? {
        responses.count >= 3 ? median(responses) : nil
    }

    // MARK: - 16. Latest workout hour that leaves the night alone

    /// One workout and the night after it: the local hour it ended and that night's resting HR minus
    /// your usual resting HR (bpm).
    public struct WorkoutNight: Equatable, Sendable {
        public let endHour: Int
        public let restingHrDelta: Double
        public init(endHour: Int, restingHrDelta: Double) { self.endHour = endHour; self.restingHrDelta = restingHrDelta }
    }

    /// The earliest end hour H (16…22) from which workouts ending at H or later raise the next night's
    /// resting HR by 2 bpm or more on average, while workouts ending earlier do not. Nil when no such
    /// cut-off shows in your data (or too few workouts on either side: 2 at least).
    public static func workoutCutoffHour(_ workouts: [WorkoutNight]) -> Int? {
        for h in 16...22 {
            let late = workouts.filter { $0.endHour >= h }.map(\.restingHrDelta)
            let early = workouts.filter { $0.endHour < h }.map(\.restingHrDelta)
            guard late.count >= 2, early.count >= 2, let ml = mean(late), let me = mean(early) else { continue }
            if ml >= 2 && me < 2 { return h }
        }
        return nil
    }

    // MARK: - 17. Weekend cost

    /// Mean Charge on Monday and Tuesday mornings minus Wednesday to Friday (Calendar weekday 2…6). Below
    /// zero, the weekend costs you recovery. At least 4 days on each side.
    public static func weekendCost(_ days: [(weekday: Int, charge: Double)]) -> Double? {
        let monTue = days.filter { $0.weekday == 2 || $0.weekday == 3 }.map(\.charge)
        let wedFri = days.filter { (4...6).contains($0.weekday) }.map(\.charge)
        guard monTue.count >= 4, wedFri.count >= 4, let a = mean(monTue), let b = mean(wedFri) else { return nil }
        return a - b
    }

    // MARK: - 19. Sleep and your own results

    /// Spearman rank correlation, ties averaged. Nil below 8 pairs or when one side never varies.
    public static func spearman(_ x: [Double], _ y: [Double]) -> Double? {
        guard x.count == y.count, x.count >= 8 else { return nil }
        func ranks(_ v: [Double]) -> [Double] {
            let order = v.indices.sorted { v[$0] < v[$1] }
            var r = [Double](repeating: 0, count: v.count)
            var i = 0
            while i < order.count {
                var j = i
                while j + 1 < order.count && v[order[j + 1]] == v[order[i]] { j += 1 }
                let avg = Double(i + j) / 2 + 1
                for k in i...j { r[order[k]] = avg }
                i = j + 1
            }
            return r
        }
        let rx = ranks(x), ry = ranks(y)
        guard let mx = mean(rx), let my = mean(ry) else { return nil }
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in rx.indices {
            sxy += (rx[i] - mx) * (ry[i] - my)
            sxx += (rx[i] - mx) * (rx[i] - mx)
            syy += (ry[i] - my) * (ry[i] - my)
        }
        guard sxx > 0, syy > 0 else { return nil }
        return sxy / sqrt(sxx * syy)
    }

    /// For one numeric journal item (concentration, a grade…): its link with the night before.
    public struct ResultLink: Equatable, Sendable {
        public let item: String
        public let days: Int
        /// Spearman correlation with sleep duration, and with Charge.
        public let withSleep: Double?
        public let withCharge: Double?
    }

    /// The numeric journal item most linked to sleep or Charge. `values[item][day]` is the logged value;
    /// `sleepMinutes[day]` and `charge[day]` describe the night ending that morning.
    public static func strongestResultLink(values: [String: [String: Double]],
                                           sleepMinutes: [String: Double],
                                           charge: [String: Double]) -> ResultLink? {
        var best: ResultLink?
        for (item, byDay) in values {
            let days = byDay.keys.filter { sleepMinutes[$0] != nil }.sorted()
            let ys = days.map { byDay[$0]! }
            let rSleep = spearman(days.map { sleepMinutes[$0]! }, ys)
            let chargeDays = byDay.keys.filter { charge[$0] != nil }.sorted()
            let rCharge = spearman(chargeDays.map { charge[$0]! }, chargeDays.map { byDay[$0]! })
            let strength = max(abs(rSleep ?? 0), abs(rCharge ?? 0))
            guard rSleep != nil || rCharge != nil else { continue }
            let link = ResultLink(item: item, days: max(days.count, chargeDays.count), withSleep: rSleep, withCharge: rCharge)
            if let b = best {
                if strength > max(abs(b.withSleep ?? 0), abs(b.withCharge ?? 0)) { best = link }
            } else {
                best = link
            }
        }
        return best
    }

    // MARK: - 20. Habits and falling asleep

    /// What one yes/no journal habit does to the night that follows: differences "with" minus "without".
    public struct HabitEffect: Equatable, Sendable {
        public let habit: String
        public let withDays: Int
        public let withoutDays: Int
        /// Minutes to fall asleep, fraction-of-night floor timing (×100 = points), settling τ (min).
        public let latencyDelta: Double?
        public let floorDelta: Double?
        public let tauDelta: Double?
    }

    /// One night's sleep-onset readings, keyed by wake day.
    public struct OnsetReadings: Equatable, Sendable {
        public let latency: Double?
        public let floorFraction: Double?
        public let tau: Double?
        public init(latency: Double?, floorFraction: Double?, tau: Double?) {
            self.latency = latency; self.floorFraction = floorFraction; self.tau = tau
        }
    }

    /// Each habit with at least 3 nights with and 3 without, ordered by the size of its effect on the
    /// time to fall asleep (then on the floor timing).
    public static func habitEffects(answers: [String: [String: Bool]],
                                    nights: [String: OnsetReadings]) -> [HabitEffect] {
        func delta(_ yes: [Double], _ no: [Double]) -> Double? {
            guard yes.count >= 3, no.count >= 3, let a = mean(yes), let b = mean(no) else { return nil }
            return a - b
        }
        var out: [HabitEffect] = []
        for (habit, byDay) in answers {
            let withN = byDay.filter { $0.value && nights[$0.key] != nil }.map { nights[$0.key]! }
            let withoutN = byDay.filter { !$0.value && nights[$0.key] != nil }.map { nights[$0.key]! }
            guard withN.count >= 3, withoutN.count >= 3 else { continue }
            out.append(HabitEffect(
                habit: habit, withDays: withN.count, withoutDays: withoutN.count,
                latencyDelta: delta(withN.compactMap(\.latency), withoutN.compactMap(\.latency)),
                floorDelta: delta(withN.compactMap(\.floorFraction), withoutN.compactMap(\.floorFraction)),
                tauDelta: delta(withN.compactMap(\.tau), withoutN.compactMap(\.tau))))
        }
        return out.sorted {
            let a = abs($0.latencyDelta ?? 0) + 30 * abs($0.floorDelta ?? 0)
            let b = abs($1.latencyDelta ?? 0) + 30 * abs($1.floorDelta ?? 0)
            return a == b ? $0.habit < $1.habit : a > b
        }
    }
}
