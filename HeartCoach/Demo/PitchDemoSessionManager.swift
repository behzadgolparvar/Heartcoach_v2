import Foundation
import HeartRateCoachCore

/// Drives the pitch demo ("Watch Your Heart Follow Your Effort").
///
/// It is deliberately standalone: it only *consumes* the existing HR pipeline
/// (Watch bridge, voice, HealthKit) and never touches the program, onboarding,
/// progression, or scoring. The Watch start/stop sequence mirrors
/// `FoundationSessionManager` exactly so the Watch finalises cleanly.
///
/// Spec: `pitch-demo-script-2-5-min.md`. Timing/threshold constants are kept
/// explicit so they can be piloted on-device (spec §7, §5.2).
@Observable
@MainActor
final class PitchDemoSessionManager {

    enum Phase: Equatable {
        case connecting        // waiting for the first HR reading
        case baseline          // reading resting HR
        case settling          // starting HR too high, wait then re-read (spec §5.3)
        case level(Int)        // 1, 2, 3
        case wrapUp            // slow down + breathe
        case results
        case safetyStopped
    }

    /// One point of the live HR trace. `second` is demo time: it holds while the
    /// Watch signal is lost, so the curve never stretches over a gap.
    struct TracePoint: Equatable {
        let second: Int
        let hr: Int
    }

    // MARK: - Config (placeholders — pilot before the conference, spec §7)
    static let baselineSec = 15
    static let levelSec = 45
    static let wrapUpSec = 20
    static let totalSec = baselineSec + 3 * levelSec + wrapUpSec
    static let multipliers: [Double] = [1.20, 1.30, 1.40]
    /// Targets stay at least this far below the safety stop.
    static let safetyMarginBPM = 8
    /// Smallest baseline-to-top-target climb worth demonstrating.
    static let minimumClimbBPM = 15
    static let settleSec = 30
    /// Middle ground between the pitch-demo spec's 5–10s window and the main app's
    /// 20s banner: responsive enough to reassure, but tolerant of brief high-knees
    /// wrist jitter so a prospective customer isn't interrupted mid-demo.
    static let signalLostSec = 15
    /// After this long without a first reading, offer help and a retry.
    static let slowConnectSec = 20
    /// A level can't be "reached" before its spoken intro has finished.
    static let minReachSec = 6
    /// Speak an encouraging nudge if still below target this far into a level.
    private let nudgeAtSec = 25
    /// Resting HR above this at the start triggers the "let's wait" step (spec §5.3).
    private let elevatedStartBPM = 100

    // MARK: - Published state
    private(set) var phase: Phase = .connecting
    private(set) var currentHR: Int = 0
    private(set) var baselineHR: Int = 0
    private(set) var peakHR: Int = 0
    private(set) var targetHR: Int = 0
    /// All three level targets; empty until the baseline is known.
    private(set) var targets: [Int] = []
    private(set) var stageRemaining: Int = 0
    private(set) var levelsReached: [Bool] = [false, false, false]
    private(set) var reachedCurrent: Bool = false
    private(set) var trace: [TracePoint] = []
    /// Most recent spoken line, mirrored on screen for a noisy room.
    private(set) var lastCue: String = ""
    private(set) var signalLost = false
    private(set) var connectionSlow = false

    let age: Int
    /// Conservative demo stop, below the full-app HRmax stop (spec §5.2).
    let stopThreshold: Int
    /// The wearer tapped End on the Watch.
    @ObservationIgnored var onEndRequested: (() -> Void)?

    // MARK: - Dependencies
    private let voice: VoiceFeedbackServiceProtocol
    private let watch: WatchBridgeProtocol
    private let healthKit: HealthKitServiceProtocol

    // MARK: - Internals
    private let zones: HRZones
    private var tickTask: Task<Void, Never>?
    private var recentHR: [Int] = []
    private var baselineSamples: [Int] = []
    private var secondsInPhase = 0
    private var demoSeconds = 0
    private var secondsSinceReading = 0
    private var nudgedThisLevel = false
    private var hasHR = false
    private var hasSettled = false
    private var stopped = false
    private let wasMuted: Bool
    /// Monotonic 1 Hz counter, drives the Watch keepalive heartbeat.
    private var tickCount = 0

    init(age: Int,
         voice: VoiceFeedbackServiceProtocol,
         watch: WatchBridgeProtocol,
         healthKit: HealthKitServiceProtocol) {
        self.age = age
        self.stopThreshold = Int((Double(ZoneCalculator.maxHR(for: age)) * 0.85).rounded())
        // The phone is the demo screen; the Watch just streams HR. Plausible zones
        // keep its own workout UI sane (resting assumed 70).
        self.zones = (try? ZoneCalculator.calculate(age: age, restingHR: 70).zones) ?? Self.fallbackZones
        self.voice = voice
        self.watch = watch
        self.healthKit = healthKit
        self.wasMuted = voice.isMuted    // so stop() before start() restores it too
    }

    // MARK: - Targets

    /// Baseline × 1.2 / 1.3 / 1.4, compressed in the same proportions when the top
    /// target would come too close to the safety stop. Without this, an older or
    /// nervous participant is coached straight into a stop (age 60, baseline 98:
    /// target 137, stop 136). Returns nil when there isn't enough room to climb.
    static func targets(baseline: Int, stopThreshold: Int) -> [Int]? {
        let ideal = multipliers.map { Int((Double(baseline) * $0).rounded()) }
        let ceiling = stopThreshold - safetyMarginBPM
        guard let top = ideal.last, let topMultiplier = multipliers.last else { return nil }
        if top <= ceiling { return ideal }
        let room = ceiling - baseline
        guard room >= minimumClimbBPM else { return nil }
        return multipliers.map { m in
            baseline + Int((Double(room) * (m - 1) / (topMultiplier - 1)).rounded())
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard !stopped else { return }
        voice.isMuted = false            // demo always speaks; restored in stop()
        voice.configureAudioSession()
        watch.onHRReceived = { [weak self] reading in
            Task { @MainActor in self?.ingest(reading) }
        }
        watch.onWatchControl = { [weak self] control in
            guard control == "end" else { return }
            Task { @MainActor in self?.onEndRequested?() }
        }
        phase = .connecting
        secondsInPhase = 0
        startTick()
        // A full-session (or earlier) demo may still own a Watch workout; the Watch
        // rejects a second one while the first tears down (→ brief "No signal" at the
        // start). Clear it, let it settle, then launch fresh.
        watch.sendCommand("workoutStopped")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !stopped else { return }
            launchWatch()
        }
    }

    /// Ask the Watch to start again, e.g. after it was put on late.
    func retryConnection() {
        guard phase == .connecting, !stopped else { return }
        secondsInPhase = 0
        connectionSlow = false
        launchWatch()
    }

    /// Stop everything and finalise the Watch (early exit or when done).
    /// `keepSpeaking` lets a line that was just started play to its end.
    func stop(keepSpeaking: Bool = false) {
        guard !stopped else { return }
        stopped = true
        tickTask?.cancel(); tickTask = nil
        if !keepSpeaking { voice.stopSpeaking() }
        voice.isMuted = wasMuted
        watch.sendCommand("workoutStopped")
        watch.onWatchControl = nil
        watch.deactivate()
    }

    private func launchWatch() {
        watch.sendWorkoutStart(zones: zones, restingHR: 70)
        healthKit.startWatchWorkout()
    }

    // MARK: - HR intake

    func ingest(_ reading: HRReading) {
        guard !stopped else { return }   // a late reading must not restart speech
        if signalLost { recentHR.removeAll() }   // don't average across a gap
        signalLost = false
        secondsSinceReading = 0
        currentHR = reading.value
        recentHR.append(reading.value)
        if recentHR.count > 3 { recentHR.removeFirst() }
        hasHR = true
        // Safety stop is live in every phase (spec §5.2).
        if reading.value >= stopThreshold { triggerSafetyStop() }
    }

    /// 2–3 reading average so one noisy spike never decides a target (spec §5.7).
    private var smoothedHR: Int {
        guard !recentHR.isEmpty else { return currentHR }
        return Int((Double(recentHR.reduce(0, +)) / Double(recentHR.count)).rounded())
    }

    // MARK: - Tick loop

    private func startTick() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                self?.tick()
            }
        }
    }

    /// One second of demo time. Internal so tests can step it without waiting.
    func tick() {
        guard !stopped else { return }
        // Heartbeat the Watch every 5s so its 25s phone-gone watchdog never fires and
        // ends the session mid-demo (any inbound message resets it).
        tickCount += 1
        if tickCount % 5 == 0 {
            watch.sendPaused(false)
            if hasHR { sendWatchState(cue: nil) }
        }

        if hasHR {
            secondsSinceReading += 1
            if secondsSinceReading >= Self.signalLostSec, !signalLost { loseSignal() }
            // The safety stop is blind without readings, so hold the demo clock
            // rather than push someone against a frozen number.
            if signalLost { return }
        }

        switch phase {
        case .connecting:
            secondsInPhase += 1
            connectionSlow = secondsInPhase >= Self.slowConnectSec
            if hasHR { enterBaseline() }

        case .baseline:
            advanceClock(of: Self.baselineSec)
            if secondsInPhase > Self.baselineSec - 10 { baselineSamples.append(smoothedHR) } // last ~10s
            if secondsInPhase >= Self.baselineSec { finishBaseline() }

        case .settling:
            secondsInPhase += 1
            stageRemaining = max(0, Self.settleSec - secondsInPhase)
            if secondsInPhase >= Self.settleSec { enterBaseline() }

        case .level(let n):
            advanceClock(of: Self.levelSec)
            if !reachedCurrent, secondsInPhase >= Self.minReachSec, smoothedHR >= targetHR {
                reachedCurrent = true
                levelsReached[n - 1] = true
                say(Self.reachedLine(n), haptic: .doubleTap)
            } else if !reachedCurrent, !nudgedThisLevel, secondsInPhase >= nudgeAtSec {
                nudgedThisLevel = true
                say(Self.nudgeLine(n), haptic: .short)
            }
            if secondsInPhase >= Self.levelSec { advance(from: n) }

        case .wrapUp:
            advanceClock(of: Self.wrapUpSec)
            if secondsInPhase >= Self.wrapUpSec { finish() }

        case .results, .safetyStopped:
            break
        }
    }

    private func advanceClock(of duration: Int) {
        secondsInPhase += 1
        demoSeconds += 1
        stageRemaining = max(0, duration - secondsInPhase)
        trace.append(TracePoint(second: demoSeconds, hr: currentHR))
        peakHR = max(peakHR, currentHR)
    }

    // MARK: - Transitions

    private func enterBaseline() {
        phase = .baseline
        connectionSlow = false
        secondsInPhase = 0
        demoSeconds = 0
        trace = []
        peakHR = 0
        baselineSamples = []
        stageRemaining = Self.baselineSec
        say("Stand tall. Just breathe. I'm getting your starting point.")
    }

    private func finishBaseline() {
        let samples = baselineSamples.isEmpty ? [smoothedHR] : baselineSamples
        let measured = max(40, Int((Double(samples.reduce(0, +)) / Double(samples.count)).rounded()))
        // An elevated start gets one wait. After that, go ahead as long as the
        // targets still fit under the safety stop; otherwise keep waiting.
        guard let safeTargets = Self.targets(baseline: measured, stopThreshold: stopThreshold),
              measured <= elevatedStartBPM || hasSettled else {
            enterSettling()
            return
        }
        baselineHR = measured
        targets = safeTargets
        enterLevel(1)
    }

    private func enterSettling() {
        phase = .settling
        hasSettled = true
        secondsInPhase = 0
        stageRemaining = Self.settleSec
        say("Your heart's already up. Let's wait a moment. Breathe slowly.")
    }

    private func enterLevel(_ n: Int) {
        phase = .level(n)
        secondsInPhase = 0
        stageRemaining = Self.levelSec
        reachedCurrent = false
        nudgedThisLevel = false
        targetHR = targets[n - 1]
        say(Self.introLine(n))
    }

    private func advance(from n: Int) {
        if n < 3 { enterLevel(n + 1) } else { enterWrapUp() }
    }

    private func enterWrapUp() {
        phase = .wrapUp
        secondsInPhase = 0
        stageRemaining = Self.wrapUpSec
        say("Stop. Good job. Slow your walk and breathe.")
    }

    private func finish() {
        phase = .results
        stop()
    }

    private func loseSignal() {
        signalLost = true
        switch phase {
        case .level:
            // Calm and encouraging — a potential customer should never hear an alarm.
            say("Checking your Watch — keep going.", haptic: .short)
        default:
            break   // already standing still; the on-screen banner is enough
        }
    }

    private func triggerSafetyStop() {
        guard phase != .safetyStopped, phase != .results else { return }
        phase = .safetyStopped
        say("Let's ease off. We'll stop here — great effort.", layer: 1, haptic: .long)
        stop(keepSpeaking: true)   // the safety line must be heard in full
    }

    // MARK: - Output

    private func say(_ text: String, layer: Int = 3, haptic: HapticPattern? = nil) {
        lastCue = text
        voice.speak(CoachingMessage(layer: layer, text: text, hapticPattern: haptic))
        if let haptic { watch.sendHaptic(haptic) }
        sendWatchState(cue: text)
    }

    /// Gives the Watch a live phase, countdown and cue instead of a blank header.
    private func sendWatchState(cue: String?) {
        let watchPhase: PhaseType
        switch phase {
        case .connecting, .baseline, .settling: watchPhase = .warmup
        case .level: watchPhase = .exercise
        case .wrapUp, .results, .safetyStopped: watchPhase = .cooldown
        }
        let state = CoachingState(
            currentHR: currentHR, hrSmooth: smoothedHR,
            currentZone: ZoneCalculator.zone(for: currentHR, in: zones),
            targetZone: nil,            // demo targets are relative, not app zones
            phase: watchPhase,
            phaseTimeRemaining: TimeInterval(stageRemaining),
            elapsedTime: TimeInterval(demoSeconds),
            coachingMessage: cue)
        watch.sendCoachingState(state, sessionRemaining: max(0, Self.totalSec - demoSeconds))
    }

    // MARK: - Scripts (spec lines 862–887)

    private static func introLine(_ n: Int) -> String {
        switch n {
        case 1: return "Level one. Easy march in place. Nice and steady."
        case 2: return "Level two. Faster march, swing those arms."
        default: return "Last one. High knees or fast march. You've got this."
        }
    }
    private static func nudgeLine(_ n: Int) -> String {
        switch n {
        case 1: return "A little more. Lift those feet."
        case 2: return "Bring it up a notch."
        default: return "Almost. A little more."
        }
    }
    private static func reachedLine(_ n: Int) -> String {
        switch n {
        case 1: return "There it is. You're in the zone. Hold it."
        case 2: return "Right there. That's your zone. Keep it."
        default: return "Nailed it. Hold it to the end."
        }
    }

    /// Last resort if zone calculation fails; never surfaced to the user.
    private static let fallbackZones = HRZones(
        zone1: Zone(number: 1, name: "Recovery", min: 95, max: 110),
        zone2: Zone(number: 2, name: "Easy", min: 110, max: 125),
        zone3: Zone(number: 3, name: "Aerobic", min: 125, max: 140),
        zone4: Zone(number: 4, name: "Threshold", min: 140, max: 160),
        zone5: Zone(number: 5, name: "Max", min: 160, max: 185))
}
