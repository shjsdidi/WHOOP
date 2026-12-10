import StrandDesign
import SwiftUI

/// Alarms screen card for the iPhone smart wake (Whoop maison fork). Observes `SmartWakeController`,
/// which publishes only settings and the last night's result — never the 1 Hz heart rate — so the alarm
/// screen does not re-render on every beat.
struct SmartWakeCard: View {
    @ObservedObject private var wake = SmartWakeController.shared
    /// Observed so the readiness line follows the strap alarm's on/time/weekdays as they are edited.
    @EnvironmentObject private var behavior: BehaviorStore

    var body: some View {
        StrandCard(padding: 20, tint: wake.enabled ? StrandPalette.restColor : nil) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Light-sleep window").strandOverline()
                    HStack(spacing: 10) {
                        Image(systemName: "waveform.path.ecg")
                            .foregroundStyle(StrandPalette.restColor)
                            .accessibilityHidden(true)
                        Text("Smart wake")
                            .font(StrandFont.title2)
                            .foregroundStyle(StrandPalette.textPrimary)
                    }
                }

                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wake me earlier in light sleep")
                            .font(StrandFont.body)
                            .foregroundStyle(StrandPalette.textPrimary)
                        Text("In the window before your strap alarm, the strap buzzes as soon as your heart rate lifts off its low for the night, a sign of lighter sleep. If that never happens, the strap alarm wakes you at its usual time.")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: $wake.enabled)
                        .labelsHidden().toggleStyle(.switch).tint(StrandPalette.accent)
                        .accessibilityLabel("Wake me earlier in light sleep")
                }
                .frame(minHeight: 42)

                if wake.enabled {
                    Divider().overlay(StrandPalette.hairline)
                    HStack {
                        Text("Window").font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary)
                        Spacer()
                        Picker("", selection: $wake.windowMinutes) {
                            ForEach(SmartWakeController.windowChoices, id: \.self) { minutes in
                                Text("\(minutes) min").tag(minutes)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).tint(StrandPalette.accent)
                        .accessibilityLabel("Smart wake window")
                    }
                    .frame(minHeight: 42)
                    Divider().overlay(StrandPalette.hairline)
                    readiness
                    if let result = wake.lastResult {
                        lastNight(result)
                    }
                    note("Up to three buzzes, 30 seconds apart. Opening NOOP stops them. Keep a backup alarm for anything you can't miss.")
                }
            }
        }
    }

    // MARK: - What the next window needs

    @ViewBuilder private var readiness: some View {
        switch wake.readiness() {
        case .noStrapAlarm:
            note("Turn on the strap wake-alarm above: the window ends at its time.", warning: true)
        case .streamOff:
            note("Your phone only receives heart rate all night with Continuous HRV capture on. Without it, the smart wake can't see your sleep.", warning: true)
            Button {
                wake.turnOnContinuousCapture()
            } label: {
                Text("Turn on Continuous HRV capture")
            }
            .buttonStyle(NoopButtonStyle(.secondary, fullWidth: true))
            note("Uses more battery: the strap streams heart rate all night.")
        case let .streamStopsEarly(captureEnd, alarm):
            note("Overnight capture stops at \(Self.clock(minutes: captureEnd)), before your alarm at \(Self.clock(alarm)). Turn off “Overnight only” in Settings → Advanced → HRV, or set an earlier alarm.", warning: true)
        case let .ready(start, alarm):
            note("Next window: \(Self.clock(start)) to \(Self.clock(alarm)). The strap alarm stays your guaranteed wake.")
        }
    }

    // MARK: - What happened last time

    @ViewBuilder private func lastNight(_ r: SmartWakeResult) -> some View {
        let day = r.alarmAt.formatted(.dateTime.weekday(.abbreviated).day())
        switch r.outcome {
        case .wokeEarly:
            let fired = r.firedAt ?? r.alarmAt
            let early = max(0, Int((r.alarmAt.timeIntervalSince(fired) / 60).rounded()))
            note("Last window (\(day)): buzzed you at \(Self.clock(fired)), \(early) min before the alarm.")
        case .noLightSleep:
            note("Last window (\(day)): your heart rate never lifted off its low, so the strap alarm woke you.")
        case .noHeartRate:
            note("Last window (\(day)): no heart rate reached the phone, so the strap alarm woke you. Check Continuous HRV capture.", warning: true)
        }
    }

    private func note(_ text: LocalizedStringKey, warning: Bool = false) -> some View {
        Text(text)
            .font(StrandFont.footnote)
            .foregroundStyle(warning ? StrandPalette.statusWarning : StrandPalette.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private static func clock(minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}
