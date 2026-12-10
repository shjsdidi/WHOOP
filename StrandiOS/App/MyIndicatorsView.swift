import StrandAnalytics
import StrandDesign
import SwiftUI
import WhoopStore

// MARK: - The numbers

/// Everything the screen shows, computed once per load from the Repository (Whoop maison fork).
struct MyIndicatorsSnapshot {
    var floorFraction: Double?, floorClock: String?, floorUsual: Double?, floorSeries: [Double] = []
    var tau: Double?, tauUsual: Double?, tauSeries: [Double] = []
    var latency: Double?, latencyUsual: Double?, latencySeries: [Double] = []
    var remLatency: Double?, remUsual: Double?, remSeries: [Double] = []
    var wakeRise: Double?, wakeRiseUsual: Double?, wakeRiseSeries: [Double] = []
    var socialJetLag: Double?
    var sri: Double?
    var weekendCost: Double?
    var alertness: MyIndicators.AlertnessDay?
    var wakeClockHour: Double?
    var caffeine: Double?, caffeineCount = 0
    var hrvStability: Double?, hrvStabilitySeries: [Double] = []
    var polarisation: (easy: Double, threshold: Double, hard: Double)?
    var workoutCutoff: Int?, workoutCount = 0
    var resultLink: MyIndicators.ResultLink?
    var habits: [MyIndicators.HabitEffect] = []
}

@MainActor
final class MyIndicatorsModel: ObservableObject {
    @Published private(set) var snapshot: MyIndicatorsSnapshot?
    @Published private(set) var loading = false

    private typealias MI = MyIndicators

    func load(repo: Repository, hrMax: Int) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        var s = MyIndicatorsSnapshot()
        let cal = Calendar.current
        let now = Int(Date().timeIntervalSince1970)

        // Main sleeps of the last 60 days (3 h or more), oldest first, overlaps dropped.
        var mains: [CachedSleepSession] = []
        let sessions = await repo.allSleepSessions(days: 60).sorted { $0.endTs < $1.endTs }
        for c in sessions where c.endTs - c.effectiveStartTs >= 3 * 3_600 {
            if let last = mains.last, c.effectiveStartTs < last.endTs { continue }
            mains.append(c)
        }

        // The last 30 nights with their heart rate.
        var nights: [MI.Night] = []
        for c in mains.suffix(30) {
            let start = c.effectiveStartTs, end = c.endTs
            let hr = await repo.hrBuckets(from: start, to: end, bucketSeconds: 300).map { MI.HRPoint(ts: $0.ts, bpm: $0.bpm) }
            let wake = await repo.hrBuckets(from: end - 900, to: end + 1_200, bucketSeconds: 60).map { MI.HRPoint(ts: $0.ts, bpm: $0.bpm) }
            nights.append(MI.Night(day: Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval(end))),
                                   start: start, end: end, stages: AnalyticsEngine.decodeStages(c.stagesJSON),
                                   hr: hr, wakeHr: wake))
        }

        // 1, 2, 3, 11, 12 — per night, the latest value against the median of the nights before.
        func perNight(_ f: (MI.Night) -> Double?) -> (last: Double?, usual: Double?, series: [Double]) {
            let values = nights.map(f)
            let series = values.compactMap { $0 }
            let usual = MI.median(Array(values.dropLast().compactMap { $0 }))
            return (values.last ?? nil, usual, Array(series.suffix(14)))
        }
        (s.floorFraction, s.floorUsual, s.floorSeries) = perNight { MI.floorTiming($0)?.fraction }
        if let n = nights.last, let ft = MI.floorTiming(n) { s.floorClock = Self.clock(ft.ts) }
        (s.tau, s.tauUsual, s.tauSeries) = perNight { MI.settlingTau($0) }
        (s.latency, s.latencyUsual, s.latencySeries) = perNight { MI.sleepLatency($0) }
        (s.remLatency, s.remUsual, s.remSeries) = perNight { MI.remLatency($0) }
        (s.wakeRise, s.wakeRiseUsual, s.wakeRiseSeries) = perNight { MI.wakeRise($0) }

        // 6. Social jet lag, over the last 4 weeks.
        let recent = mains.filter { $0.endTs >= now - 28 * 86_400 }
        let timings = recent.map { c -> MI.NightTiming in
            let mid = Date(timeIntervalSince1970: TimeInterval((c.effectiveStartTs + c.endTs) / 2))
            let comps = cal.dateComponents([.hour, .minute], from: mid)
            return MI.NightTiming(wakeWeekday: cal.component(.weekday, from: Date(timeIntervalSince1970: TimeInterval(c.endTs))),
                                  midsleepMinute: (comps.hour ?? 0) * 60 + (comps.minute ?? 0))
        }
        s.socialJetLag = MI.socialJetLag(timings)

        // 7. Sleep Regularity Index over the last 14 days (asleep = every non-wake stage).
        var asleep: [(start: Int, end: Int)] = []
        for c in mains where c.endTs >= now - 14 * 86_400 {
            let stages = AnalyticsEngine.decodeStages(c.stagesJSON).filter { $0.stage != "wake" }
            if stages.isEmpty { asleep.append((start: c.effectiveStartTs, end: c.endTs)) }
            for st in stages { asleep.append((start: st.start, end: st.end)) }
        }
        s.sri = MI.sleepRegularityIndex(asleep: asleep, from: now - 14 * 86_400, to: now)

        // 8. Today's alertness, from the last week of sleep and your usual mid-sleep.
        if let last = mains.last {
            let wake = Date(timeIntervalSince1970: TimeInterval(last.endTs))
            let wc = cal.dateComponents([.hour, .minute], from: wake)
            let wakeHour = Double(wc.hour ?? 7) + Double(wc.minute ?? 0) / 60
            let mids = timings.map { m -> Double in
                let h = Double(m.midsleepMinute) / 60
                return h > 12 ? h - 24 : h       // 23:30 → −0.5 so the median doesn't jump across midnight
            }
            s.alertness = MI.alertness(sleeps: mains.suffix(7).map { (start: $0.effectiveStartTs, end: $0.endTs) },
                                       wakeClockHour: wakeHour, midsleepHour: MI.median(mids) ?? 3.5)
            s.wakeClockHour = wakeHour
        }

        // 9. Polarisation over 14 days of 1-min heart rate.
        let twoWeeks = await repo.hrBuckets(from: now - 14 * 86_400, to: now, bucketSeconds: 60)
        s.polarisation = MI.polarisation(twoWeeks.map { MI.HRPoint(ts: $0.ts, bpm: $0.bpm) }, hrMax: Double(hrMax))

        // 10. HRV stability, and the daily rows the next readings need.
        let days = repo.days.sorted { $0.day < $1.day }
        let hrv = days.compactMap { $0.avgHrv }
        s.hrvStability = MI.hrvStability(hrv)
        s.hrvStabilitySeries = Array(MI.hrvStabilitySeries(Array(hrv.suffix(40))).suffix(30))

        // 17. Weekend cost, last 8 weeks.
        let dayParser = DateFormatter()
        dayParser.calendar = cal
        dayParser.locale = Locale(identifier: "en_US_POSIX")
        dayParser.timeZone = .current
        dayParser.dateFormat = "yyyy-MM-dd"
        let weekly: [(weekday: Int, charge: Double)] = days.suffix(56).compactMap { (d: DailyMetric) -> (weekday: Int, charge: Double)? in
            guard let charge = d.recovery, let date = dayParser.date(from: d.day) else { return nil }
            return (weekday: cal.component(.weekday, from: date), charge: charge)
        }
        s.weekendCost = MI.weekendCost(weekly)

        // 15. Caffeine sensitivity, intakes of the last 60 days.
        var responses: [Double] = []
        for intake in CaffeineLogStore.shared.intakes {
            let at = Int(intake.at.timeIntervalSince1970)
            guard at >= now - 60 * 86_400, at <= now - 5_400 else { continue }
            let hr = await repo.hrBuckets(from: at - 1_800, to: at + 5_400, bucketSeconds: 60)
            if let r = MI.caffeineResponse(at: at, hr: hr.map { MI.HRPoint(ts: $0.ts, bpm: $0.bpm) }) { responses.append(r) }
        }
        s.caffeine = MI.caffeineSensitivity(responses)
        s.caffeineCount = responses.count

        // 16. Workout cut-off: each workout of 20 min or more against the next night's resting HR.
        var restingByDay: [String: Double] = [:]
        for d in days { if let r = d.restingHr { restingByDay[d.day] = Double(r) } }
        let usualRhr = MI.median(Array(restingByDay.values))
        var workoutNights: [MI.WorkoutNight] = []
        let workouts = await repo.workoutRows(days: 90)
        for w in workouts where w.endTs - w.startTs >= 1_200 {
            guard let usual = usualRhr,
                  let next = mains.first(where: { $0.effectiveStartTs > w.endTs && $0.effectiveStartTs - w.endTs < 16 * 3_600 }),
                  let rhr = restingByDay[Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval(next.endTs)))]
            else { continue }
            let hour = cal.component(.hour, from: Date(timeIntervalSince1970: TimeInterval(w.endTs)))
            workoutNights.append(MI.WorkoutNight(endHour: hour, restingHrDelta: rhr - usual))
        }
        s.workoutCutoff = MI.workoutCutoffHour(workoutNights)
        s.workoutCount = workoutNights.count

        // 19. Sleep and your own results (numeric journal items).
        var sleepMinutes: [String: Double] = [:], charge: [String: Double] = [:]
        for d in days {
            if let m = d.totalSleepMin { sleepMinutes[d.day] = m }
            if let c = d.recovery { charge[d.day] = c }
        }
        let numeric = await repo.numericJournalSeries()
        s.resultLink = MI.strongestResultLink(values: numeric, sleepMinutes: sleepMinutes, charge: charge)

        // 20. Yes/no habits against how the night started.
        var answers: [String: [String: Bool]] = [:]
        let entries = await repo.journalEntries(days: 90)
        for e in entries where e.numericValue == nil {
            answers[e.question, default: [:]][e.day] = e.answeredYes
        }
        var onsets: [String: MI.OnsetReadings] = [:]
        for n in nights {
            onsets[n.day] = MI.OnsetReadings(latency: MI.sleepLatency(n), floorFraction: MI.floorTiming(n)?.fraction,
                                             tau: MI.settlingTau(n))
        }
        s.habits = Array(MI.habitEffects(answers: answers, nights: onsets).prefix(4))

        snapshot = s
    }

    static func clock(_ ts: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(ts)).formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - The screen

/// "My indicators" (Whoop maison fork): the fifteen extra readings, laid out with NOOP's own pieces
/// (ScreenScaffold, SectionHeader, StatTile, StrandCard) so the screen reads like the rest of the app.
struct MyIndicatorsView: View {
    @EnvironmentObject private var repo: Repository
    @EnvironmentObject private var profile: ProfileStore
    @StateObject private var model = MyIndicatorsModel()
    @State private var explained: MyIndicator?

    private let columns = [GridItem(.adaptive(minimum: 158), spacing: NoopMetrics.gap)]

    var body: some View {
        ScreenScaffold(title: "My indicators", subtitle: "Fifteen extra readings from your own data",
                       onRefresh: { await model.load(repo: repo, hrMax: profile.hrMax) }) {
            VStack(alignment: .leading, spacing: NoopMetrics.sectionGap) {
                if let s = model.snapshot {
                    content(s)
                } else {
                    StrandCard(padding: 20) {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Reading your nights…")
                                .font(StrandFont.body)
                                .foregroundStyle(StrandPalette.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .task { await model.load(repo: repo, hrMax: profile.hrMax) }
        .sheet(item: $explained) { indicator in
            MyIndicatorSheet(indicator: indicator)
        }
    }

    @ViewBuilder private func content(_ s: MyIndicatorsSnapshot) -> some View {
        // Night
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Night", overline: "Sleep")
            LazyVGrid(columns: columns, alignment: .leading, spacing: NoopMetrics.gap) {
                tile(.floor, value: s.floorFraction.map(Self.percent),
                     caption: s.floorClock.map { clock in
                         String(localized: "at \(clock) · usual \(s.floorUsual.map(Self.percent) ?? "–")")
                     },
                     accent: StrandPalette.restColor, series: s.floorSeries)
                tile(.settling, value: s.tau.map(Self.minutes), caption: Self.usual(s.tauUsual.map(Self.minutes)),
                     accent: StrandPalette.restColor, series: s.tauSeries)
                tile(.latency, value: s.latency.map(Self.minutes), caption: Self.usual(s.latencyUsual.map(Self.minutes)),
                     accent: StrandPalette.restColor, series: s.latencySeries)
                tile(.remLatency, value: s.remLatency.map(Self.minutes), caption: Self.usual(s.remUsual.map(Self.minutes)),
                     accent: StrandPalette.metricPurple, series: s.remSeries)
            }
        }

        // Rhythm
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Rhythm", overline: "Regularity")
            LazyVGrid(columns: columns, alignment: .leading, spacing: NoopMetrics.gap) {
                tile(.wakeRise, value: s.wakeRise.map(Self.signedBpm), caption: Self.usual(s.wakeRiseUsual.map(Self.signedBpm)),
                     accent: StrandPalette.metricRose, series: s.wakeRiseSeries)
                tile(.jetLag, value: s.socialJetLag.map(Self.hours),
                     caption: String(localized: "weekend vs school nights"), accent: StrandPalette.metricPurple)
                tile(.sri, value: s.sri.map { String(Int($0.rounded())) },
                     caption: String(localized: "out of 100 · 14 days"), accent: StrandPalette.metricPurple)
                tile(.weekendCost, value: s.weekendCost.map(Self.signed),
                     caption: String(localized: "Charge Mon–Tue vs Wed–Fri"),
                     accent: (s.weekendCost ?? 0) < -3 ? StrandPalette.statusWarning : StrandPalette.chargeColor)
            }
        }

        // Today
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Today", overline: "Focus")
            alertnessCard(s)
            LazyVGrid(columns: columns, alignment: .leading, spacing: NoopMetrics.gap) {
                tile(.caffeine, value: s.caffeine.map(Self.signedBpm),
                     caption: String(localized: "\(s.caffeineCount) coffees read"), accent: StrandPalette.metricAmber)
                tile(.results, value: (s.resultLink?.withSleep ?? s.resultLink?.withCharge).map { "ρ " + Self.decimal($0) },
                     caption: s.resultLink.map { String(localized: "\($0.item) · \($0.days) days") },
                     accent: StrandPalette.accent)
            }
        }

        // Training
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Training", overline: "Effort")
            LazyVGrid(columns: columns, alignment: .leading, spacing: NoopMetrics.gap) {
                tile(.hrvStability, value: s.hrvStability.map { Self.decimal($0) + " %" },
                     caption: String(localized: "ln HRV · last 7 nights"), accent: StrandPalette.chargeColor,
                     series: s.hrvStabilitySeries)
                tile(.polarisation, value: s.polarisation.map { p in
                         "\(Int((p.easy * 100).rounded())) / \(Int((p.threshold * 100).rounded())) / \(Int((p.hard * 100).rounded()))"
                     },
                     caption: String(localized: "easy / threshold / hard · 14 days"), accent: StrandPalette.effortColor)
                tile(.workoutCutoff, value: s.workoutCutoff.map { String(format: "%02d:00", $0) }
                         ?? (s.workoutCount >= 4 ? String(localized: "None") : nil),
                     caption: String(localized: "\(s.workoutCount) workouts read"), accent: StrandPalette.effortColor)
            }
        }

        // Habits
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Your habits", overline: "Journal")
            habitsCard(s.habits)
        }

        Text("Personal readings compared with your own history. Not a medical device.")
            .font(StrandFont.footnote)
            .foregroundStyle(StrandPalette.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Pieces

    private func tile(_ indicator: MyIndicator, value: String?, caption: String?, accent: Color,
                      series: [Double] = []) -> some View {
        StatTile(label: indicator.title, value: value ?? "–",
                 caption: value == nil ? String(localized: "Not enough data yet") : caption,
                 accent: accent, sparkline: series.count > 1 ? series : nil, sparkColor: accent) {
            Button { explained = indicator } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(StrandPalette.textTertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("About this reading"))
        }
    }

    private func alertnessCard(_ s: MyIndicatorsSnapshot) -> some View {
        StrandCard(padding: 20, tint: StrandPalette.stressColor) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Text("Alertness today").strandOverline()
                    Spacer()
                    Button { explained = .alertness } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("About this reading"))
                }
                if let day = s.alertness, let wake = s.wakeClockHour {
                    let start = Self.clock(hour: wake + Double(day.bestStartHour))
                    let end = Self.clock(hour: wake + Double(day.bestStartHour + 2))
                    Text("Best focus window: \(start) – \(end)")
                        .font(StrandFont.title2)
                        .foregroundStyle(StrandPalette.textPrimary)
                    if let dip = day.dipHour {
                        Text("A dip around \(Self.clock(hour: wake + Double(dip))).")
                            .font(StrandFont.subhead)
                            .foregroundStyle(StrandPalette.textSecondary)
                    }
                    Sparkline(values: day.hourly,
                              gradient: Gradient(colors: [StrandPalette.stressColor.opacity(0.5), StrandPalette.stressColor]))
                        .frame(height: 56)
                        .accessibilityHidden(true)
                    HStack {
                        Text(Self.clock(hour: wake))
                        Spacer()
                        Text(Self.clock(hour: wake + 17))
                    }
                    .font(StrandFont.caption)
                    .foregroundStyle(StrandPalette.textTertiary)
                } else {
                    Text("Not enough data yet")
                        .font(StrandFont.body)
                        .foregroundStyle(StrandPalette.textSecondary)
                }
            }
        }
    }

    private func habitsCard(_ habits: [MyIndicators.HabitEffect]) -> some View {
        StrandCard(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Text("Habits and falling asleep").font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
                    Spacer()
                    Button { explained = .habits } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("About this reading"))
                }
                if habits.isEmpty {
                    Text("Answer yes or no to the same journal question on at least 3 nights each, and its effect on how you fall asleep shows here.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(habits, id: \.habit) { h in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(h.habit).font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary)
                            Text(Self.habitLine(h))
                                .font(StrandFont.footnote)
                                .foregroundStyle(StrandPalette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Divider().overlay(StrandPalette.hairline)
                    }
                }
            }
        }
    }

    // MARK: Formatting

    static func percent(_ x: Double) -> String { "\(Int((x * 100).rounded())) %" }
    static func minutes(_ x: Double) -> String { "\(Int(x.rounded())) min" }
    static func signedBpm(_ x: Double) -> String { signed(x) + " bpm" }
    static func signed(_ x: Double) -> String {
        let r = Int(x.rounded())
        return r > 0 ? "+\(r)" : r < 0 ? "−\(-r)" : "0"
    }
    static func decimal(_ x: Double) -> String { x.formatted(.number.precision(.fractionLength(2))) }
    static func hours(_ x: Double) -> String {
        let total = Int((x * 60).rounded())
        return "\(total / 60) h \(String(format: "%02d", total % 60))"
    }
    static func clock(hour: Double) -> String {
        let total = (Int((hour * 60).rounded()) % 1_440 + 1_440) % 1_440
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
    static func usual(_ value: String?) -> String? {
        value.map { String(localized: "usual \($0)") }
    }
    static func habitLine(_ h: MyIndicators.HabitEffect) -> String {
        var parts: [String] = []
        if let l = h.latencyDelta { parts.append(String(localized: "\(signed(l)) min to fall asleep")) }
        if let f = h.floorDelta { parts.append(String(localized: "heart-rate floor \(signed(f * 100)) pts later")) }
        if let t = h.tauDelta { parts.append(String(localized: "settling \(signed(t)) min")) }
        parts.append(String(localized: "\(h.withDays) nights with, \(h.withoutDays) without"))
        return parts.joined(separator: " · ")
    }
}

// MARK: - What each reading means

enum MyIndicator: String, Identifiable, CaseIterable {
    case floor, settling, latency, remLatency, wakeRise, jetLag, sri, weekendCost
    case alertness, caffeine, results, hrvStability, polarisation, workoutCutoff, habits

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .floor: return "Heart-rate floor"
        case .settling: return "Settling speed"
        case .latency: return "Time to fall asleep"
        case .remLatency: return "Time to first REM"
        case .wakeRise: return "Rise at wake"
        case .jetLag: return "Social jet lag"
        case .sri: return "Sleep regularity"
        case .weekendCost: return "Weekend cost"
        case .alertness: return "Alertness today"
        case .caffeine: return "Caffeine sensitivity"
        case .results: return "Sleep and results"
        case .hrvStability: return "HRV stability"
        case .polarisation: return "Polarisation"
        case .workoutCutoff: return "Latest workout"
        case .habits: return "Habits and falling asleep"
        }
    }

    var explanation: LocalizedStringKey {
        switch self {
        case .floor:
            return "Where in the night your heart rate reaches its lowest half hour, as a share of the night. Early means your body settled quickly. Late often follows a late meal, alcohol, a late workout or stress."
        case .settling:
            return "How fast your heart rate comes down after you fall asleep: the time constant of the descent towards your night floor, fitted over the first two hours. Smaller is faster."
        case .latency:
            return "Minutes between getting into bed and the first sleep stage, from NOOP's estimated stages."
        case .remLatency:
            return "Minutes between falling asleep and your first REM sleep. Much shorter than usual (under about an hour) often means you were short on sleep. Stages are estimated, so read the trend rather than one night."
        case .wakeRise:
            return "How much your heart rate jumps when you wake: the highest minute in the 15 minutes after waking, minus the last 10 minutes of sleep. A bigger jump than usual often comes with fatigue, dehydration or the start of an illness."
        case .jetLag:
            return "The gap between the middle of your sleep on nights before a free day and before a school day. Above about an hour, every Monday is a small jet lag."
        case .sri:
            return "Sleep Regularity Index: the chance of being in the same state, asleep or awake, at the same minute 24 hours apart, from −100 to 100. It sees bedtimes, wake times, night wakings and naps. Days without the strap count as awake."
        case .weekendCost:
            return "Your average Charge on Monday and Tuesday mornings minus Wednesday to Friday, over the last 8 weeks. Below zero, your weekends cost you recovery."
        case .alertness:
            return "A simplified three-process model of alertness (Åkerstedt and Folkard): sleep pressure that builds while you're awake and clears while you sleep, your body clock, set from your usual mid-sleep, and grogginess right after waking. It gives the 2-hour window where you should be sharpest today. A model, not a measurement."
        case .caffeine:
            return "How much your resting heart rate rises 30 to 90 minutes after a coffee you logged, compared with the 30 minutes before. Only coffees taken while still are read, never during exercise."
        case .results:
            return "Log a number in the journal, like your focus from 1 to 5 or a test grade. This shows the item most linked to the sleep and Charge of the night before (Spearman correlation, at least 8 days). A link is not a cause."
        case .hrvStability:
            return "How much your nightly HRV swings over the last 7 nights (coefficient of variation of ln HRV). Rising while your average barely moves is a common sign that load is piling up."
        case .polarisation:
            return "Over 14 days, how your effort minutes (heart rate at 60 % of max or more) split between easy (under 82 %), around threshold (82 to 89 %) and hard (89 % or more). The classic reference is about 80 % easy."
        case .workoutCutoff:
            return "From your own workouts: the end time after which the next night's resting heart rate rises by 2 bpm or more. Finish before it. None means no effect showed in your data."
        case .habits:
            return "For each yes/no question in your journal: how nights after a yes differ from nights after a no, in time to fall asleep, heart-rate floor timing and settling speed."
        }
    }
}

private struct MyIndicatorSheet: View {
    let indicator: MyIndicator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(indicator.title).font(StrandFont.title2).foregroundStyle(StrandPalette.textPrimary)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(StrandPalette.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
            }
            Text(indicator.explanation)
                .font(StrandFont.body)
                .foregroundStyle(StrandPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(24)
        .background(StrandPalette.surfaceBase.ignoresSafeArea())
        .presentationDetents([.medium])
    }
}
