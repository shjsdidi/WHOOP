/// The light-sleep detector for the smart wake window (#207) — PURE, the Swift twin of Android's
/// `com.noop.alarm.SleepWindowWatcher`. Same defaults, same decisions, same diagnostics; the tests in
/// `SleepWindowWatcherTests` are a line-for-line copy of the Kotlin `SleepWindowWatcherTest`.
///
/// It never touches the strap itself; it only DECIDES whether the current overnight HR pattern looks like
/// a lighter sleep phase (or an arousal) within the wake window. The caller feeds it the live heart rate
/// once it's inside the window and, if `shouldWake` returns true, wakes the user EARLIER than the strap's
/// firmware alarm. The firmware alarm at the end of the window is untouched, so this detector is advisory
/// only: the hard deadline remains the floor of safety.
///
/// HONEST signal, no over-claiming: during deep sleep heart rate sits near its nightly trough and is
/// steady; in lighter sleep / on an arousal it lifts above that trough. We track the lowest HR seen in the
/// window (the trough proxy) and fire when the current HR rises a meaningful margin above it AND is itself
/// not at the floor. This is a coarse "you're stirring" heuristic — it is NOT a sleep stage classifier and
/// makes no clinical claim. If the strap streams nothing (BLE down, not worn), the detector simply never
/// fires and the firmware alarm wakes the user.
public final class SleepWindowWatcher {
    /// How far above the nightly trough (bpm) counts as "lighter / stirring".
    private let riseBpm: Int
    /// Don't trust the trough until we've seen at least this many samples this night.
    private let minSamples: Int
    /// Ignore obviously-awake-high HR as a trough candidate (e.g. the user got up briefly).
    private let troughCeilingBpm: Int

    private var troughBpm: Int = Int.max
    private var sampleCount: Int = 0
    /// Set once we've fired so we don't keep re-firing every sample.
    private var fired: Bool = false

    public init(riseBpm: Int = 6, minSamples: Int = 30, troughCeilingBpm: Int = 90) {
        self.riseBpm = riseBpm
        self.minSamples = minSamples
        self.troughCeilingBpm = troughCeilingBpm
    }

    /// The trough established so far, or nil while no reading has qualified as a candidate. READ-ONLY
    /// diagnostics (#1858) — the detector's own decisions do not consult it. Nil means no reading has ever
    /// been at or below `troughCeilingBpm`: the user was awake for the whole window.
    public var trough: Int? { troughBpm == Int.max ? nil : troughBpm }

    /// Readings folded in since `reset()`. READ-ONLY diagnostics: distinguishes "no live HR" from
    /// "HR arrived but the heuristic never fired".
    public var samples: Int { sampleCount }

    /// Whether the detector has already fired this window. READ-ONLY diagnostics.
    public var hasFired: Bool { fired }

    /// Reset for a fresh night (called when the watcher (re)enters a window).
    public func reset() {
        troughBpm = Int.max
        sampleCount = 0
        fired = false
    }

    /// Feed one HR reading. Returns true exactly once — when the reading first looks like a lighter phase
    /// inside the window — so the caller wakes the user a single time. All later calls return false until
    /// `reset()`. A non-positive HR (no live data) is ignored.
    public func shouldWake(_ bpm: Int) -> Bool {
        if bpm <= 0 { return false }
        sampleCount += 1
        if bpm <= troughCeilingBpm && bpm < troughBpm { troughBpm = bpm }
        if fired { return false }
        if sampleCount < minSamples || troughBpm == Int.max { return false }
        // Rise of >= riseBpm above the trough, and the current reading itself is off the floor.
        if bpm >= troughBpm + riseBpm && bpm > troughBpm {
            fired = true
            return true
        }
        return false
    }
}
