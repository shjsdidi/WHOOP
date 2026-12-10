import Combine
import Foundation
import StrandAnalytics
import UIKit
import UserNotifications

/// What happened in the last smart-wake window. Persisted so the Alarms screen can say, the morning after,
/// whether the early wake fired or why it did not — a night is never a silent mystery.
struct SmartWakeResult: Codable, Equatable {
    enum Outcome: String, Codable {
        /// The detector fired: the strap buzzed before the alarm.
        case wokeEarly
        /// Heart rate flowed through the window but never lifted off its low: the strap alarm woke you.
        case noLightSleep
        /// No heart rate reached the phone inside the window: the strap alarm woke you.
        case noHeartRate
    }

    var outcome: Outcome
    /// The strap alarm the window led up to.
    var alarmAt: Date
    /// When the early buzz went out (wokeEarly only).
    var firedAt: Date?
    var samples: Int
    var trough: Int?
}

/// Smart wake for iPhone (Whoop maison fork): the light-sleep wake NOOP ships on Android (#207), brought to
/// iOS by buzzing the STRAP rather than sounding the phone.
///
/// How it works, and its honest limits:
/// - The strap's own firmware alarm (Alarms → Strap wake-alarm) stays the guaranteed wake at the END of the
///   window. Nothing here disarms, moves or re-arms it.
/// - Inside the window [alarm − N min, alarm), every live heart-rate reading the phone receives is fed to the
///   same detector as Android (`SleepWindowWatcher`, same defaults). When it fires, the strap gets the
///   hardware-confirmed one-shot buzz (`AppModel.buzzStrapOnce`, the Live screen's "Buzz strap"), repeated
///   twice more 30 s apart, and a notification is posted. No new BLE command is introduced.
/// - iOS suspends a background app between Bluetooth events and runs no timers meanwhile, so everything here
///   is driven by the heart-rate readings themselves. Those only flow all night with Continuous HRV capture
///   on (Settings → Advanced → HRV). No stream in the window → no early wake, the firmware alarm wakes you, and the
///   result says so.
@MainActor
final class SmartWakeController: ObservableObject {
    static let shared = SmartWakeController()

    /// Window lengths offered, in minutes before the strap alarm.
    static let windowChoices = [15, 20, 30, 45]
    /// Buzzes after the first one, each at least `buzzSpacing` after the previous.
    private static let extraBuzzes = 2
    private static let buzzSpacing: TimeInterval = 30
    private static let notificationId = "whoop-maison.smart-wake"

    private enum K {
        static let enabled = "whoopMaison.smartWake.enabled"
        static let window = "whoopMaison.smartWake.windowMinutes"
        static let lastResult = "whoopMaison.smartWake.lastResult"
    }

    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: K.enabled)
            if !enabled { abandonWindow() }
        }
    }
    @Published var windowMinutes: Int {
        didSet { defaults.set(windowMinutes, forKey: K.window) }
    }
    @Published private(set) var lastResult: SmartWakeResult?

    private let defaults = UserDefaults.standard
    private let watcher = SleepWindowWatcher()
    private weak var model: AppModel?
    private var cancellables: Set<AnyCancellable> = []
    /// The strap alarm whose window is open, nil outside a window.
    private var openAlarm: Date?
    private var firedAt: Date?
    private var buzzesLeft = 0
    private var lastBuzzAt = Date.distantPast
    private var loggedFirstReading = false

    private init() {
        // A local handle: `self.defaults` can't be read before every stored property is initialised.
        let d = UserDefaults.standard
        enabled = d.bool(forKey: K.enabled)
        let saved = d.integer(forKey: K.window)
        windowMinutes = Self.windowChoices.contains(saved) ? saved : 30
        if let data = d.data(forKey: K.lastResult) {
            lastResult = try? JSONDecoder().decode(SmartWakeResult.self, from: data)
        }
    }

    /// Wired once from `StrandiOSApp.init`, like the other live-state followers.
    func attach(to model: AppModel) {
        self.model = model
        model.live.$heartRate
            .receive(on: DispatchQueue.main)
            .sink { [weak self] bpm in self?.handle(bpm: bpm ?? 0, now: Date()) }
            .store(in: &cancellables)
        // Opening the app after an early wake means you're up: stop the follow-up buzzes.
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.buzzesLeft = 0 }
            .store(in: &cancellables)
    }

    // MARK: - The strap alarm the window leads up to

    /// The next strap alarm, from the SAME funnel `AppModel.applySmartAlarm` arms the strap with (same gate,
    /// same weekdays, same per-day overrides), so the window can never end at a time the strap isn't armed for.
    func nextStrapAlarm(after now: Date = Date()) -> Date? {
        guard let model, model.behavior.smartAlarmEnabled,
              !(model.whoop5Detected && !PuffinExperiment.isEnabled) else { return nil }
        return AppModel.nextSmartAlarmDate(minutes: model.behavior.smartAlarmMinutes,
                                           weekdays: model.behavior.smartAlarmWeekdays,
                                           overrides: WindDownNudge.perDayWakeOverrides,
                                           from: now)
    }

    // MARK: - Readiness, for the Alarms screen

    enum Readiness: Equatable {
        /// No strap alarm armed: there is no window to watch.
        case noStrapAlarm
        /// Continuous HRV capture is off, so heart rate does not flow all night.
        case streamOff
        /// Overnight-only capture stops before the end of the window. Associated: capture end, alarm.
        case streamStopsEarly(captureEnd: Int, alarm: Date)
        /// Everything needed is in place. Associated: window start, alarm.
        case ready(windowStart: Date, alarm: Date)
    }

    func readiness(now: Date = Date()) -> Readiness {
        guard let alarm = nextStrapAlarm(after: now) else { return .noStrapAlarm }
        guard PuffinExperiment.keepRealtimeForDataEnabled else { return .streamOff }
        let start = alarm.addingTimeInterval(-Double(windowMinutes) * 60)
        if PuffinExperiment.continuousHrvOvernightOnlyEnabled {
            let captureStart = defaults.object(forKey: ContinuousHrvSchedule.quietStartKey) as? Int
                ?? ContinuousHrvSchedule.defaultStartMinutes
            let captureEnd = defaults.object(forKey: ContinuousHrvSchedule.quietEndKey) as? Int
                ?? ContinuousHrvSchedule.defaultEndMinutes
            let covered = [start, alarm.addingTimeInterval(-60)].allSatisfy { date in
                ContinuousHrvSchedule.windowContains(Self.minuteOfDay(date),
                                                     startMin: captureStart, endMin: captureEnd)
            }
            if !covered { return .streamStopsEarly(captureEnd: captureEnd, alarm: alarm) }
        }
        return .ready(windowStart: start, alarm: alarm)
    }

    /// The same switch as Settings → Advanced → HRV → Continuous HRV capture (Overnight only stays as it is).
    func turnOnContinuousCapture() {
        defaults.set(true, forKey: PuffinExperiment.keepRealtimeForDataKey)
        model?.ble.setKeepRealtimeForData(true)
        objectWillChange.send()
    }

    // MARK: - The window itself

    func handle(bpm: Int, now: Date) {
        guard let model else { return }
        // Follow-up buzzes after a fire, paced by the readings that keep a backgrounded app awake.
        if buzzesLeft > 0, now.timeIntervalSince(lastBuzzAt) >= Self.buzzSpacing {
            buzzesLeft -= 1
            lastBuzzAt = now
            model.buzzStrapOnce()
        }
        guard enabled, let alarm = nextStrapAlarm(after: now) else {
            abandonWindow()
            return
        }
        // Once the alarm time passes, the next alarm is tomorrow's: the open window is over.
        if let open = openAlarm, open != alarm { closeWindow(alarm: open) }
        guard now >= alarm.addingTimeInterval(-Double(windowMinutes) * 60) else { return }
        if openAlarm == nil { openWindow(alarm: alarm, now: now) }
        if bpm > 0 && !loggedFirstReading {
            loggedFirstReading = true
            log("in the wake window with live HR \(bpm) bpm, strap alarm in \(Int(alarm.timeIntervalSince(now) / 60)) min")
        }
        if watcher.shouldWake(bpm) { fire(now: now, alarm: alarm, bpm: bpm) }
    }

    private func openWindow(alarm: Date, now: Date) {
        openAlarm = alarm
        firedAt = nil
        loggedFirstReading = false
        watcher.reset()
        log("wake window opened, \(windowMinutes) min before the strap alarm")
    }

    private func fire(now: Date, alarm: Date, bpm: Int) {
        guard let model else { return }
        firedAt = now
        buzzesLeft = Self.extraBuzzes
        lastBuzzAt = now
        model.buzzStrapOnce()
        log("detector fired, buzzing the strap - HR \(bpm) bpm vs trough \(watcher.trough.map { String($0) } ?? "none") "
            + "after \(watcher.samples) readings, \(Int(alarm.timeIntervalSince(now) / 60)) min before the alarm")
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Smart wake")
        content.body = String(localized: "Lighter sleep detected: a good moment to get up.")
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self.notificationId, content: content, trigger: nil))
    }

    /// Records the outcome of the window that just ended.
    private func closeWindow(alarm: Date) {
        let outcome: SmartWakeResult.Outcome =
            firedAt != nil ? .wokeEarly : watcher.samples == 0 ? .noHeartRate : .noLightSleep
        let result = SmartWakeResult(outcome: outcome, alarmAt: alarm, firedAt: firedAt,
                                     samples: watcher.samples, trough: watcher.trough)
        lastResult = result
        if let data = try? JSONEncoder().encode(result) { defaults.set(data, forKey: K.lastResult) }
        log("wake window ended: \(outcome.rawValue), \(watcher.samples) readings, "
            + "trough \(watcher.trough.map { "\($0) bpm" } ?? "never established")")
        openAlarm = nil
        firedAt = nil
    }

    /// Turned off, or the strap alarm was disarmed, mid-window: drop the window without a verdict.
    private func abandonWindow() {
        guard openAlarm != nil else { return }
        log("wake window dropped: smart wake or the strap alarm was turned off")
        openAlarm = nil
        firedAt = nil
        buzzesLeft = 0
    }

    private func log(_ line: String) {
        model?.live.append(log: AppModel.stamped("Smart wake: " + line))
    }

    static func minuteOfDay(_ date: Date, calendar: Calendar = .current) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}
