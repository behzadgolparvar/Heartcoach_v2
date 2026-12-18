import SwiftUI
import UIKit
import CoreImage.CIFilterBuiltins
import HeartRateCoachCore

/// Coordinator for the pitch demo. No login: it is reached from the landing screen
/// and drives `PitchDemoSessionManager` over the existing HR pipeline.
struct PitchDemoView: View {
    let voice: VoiceFeedbackServiceProtocol
    let watch: WatchBridgeProtocol
    let healthKit: HealthKitServiceProtocol
    let onClose: () -> Void

    /// Sign-up page for the results-screen QR code. While nil, no code is shown:
    /// an icon that looks scannable but isn't is worse than none.
    static let signUpURL: URL? = nil

    @State private var manager: PitchDemoSessionManager?
    @State private var age = 35
    @State private var healthyConfirmed = false

    var body: some View {
        ZStack {
            WT.bg.ignoresSafeArea()
            if let manager {
                switch manager.phase {
                case .results:
                    PitchDemoResultsView(manager: manager, onDone: close)
                case .safetyStopped:
                    PitchDemoStoppedView(onDone: close)
                default:
                    PitchDemoActiveView(manager: manager, onStop: close)
                }
            } else {
                PitchDemoConsentView(age: $age,
                                     healthyConfirmed: $healthyConfirmed,
                                     onStart: startDemo,
                                     onCancel: close)
            }
        }
        .preferredColorScheme(.dark)
        // Nobody touches the phone for three minutes; without this it auto-locks
        // mid-demo and the session is suspended.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func startDemo() {
        guard manager == nil else { return }
        let m = PitchDemoSessionManager(age: age, voice: voice, watch: watch, healthKit: healthKit)
        m.onEndRequested = { close() }
        manager = m
        Task {
            // The demo skips onboarding, which is where Health access is normally
            // granted. iOS needs it to launch the workout on the Watch.
            if !healthKit.isAuthorized { try? await healthKit.requestAuthorization() }
            m.start()
        }
    }

    private func close() {
        manager?.stop()
        voice.stopSpeaking()   // a safety line may still be playing
        manager = nil
        onClose()
    }
}

// MARK: - Consent + minimal intake

private struct PitchDemoConsentView: View {
    @Binding var age: Int
    @Binding var healthyConfirmed: Bool
    let onStart: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .font(WT.body(15))
                    .foregroundStyle(WT.textSecondary)
            }

            Spacer()

            Text("WATCH YOUR HEART\nFOLLOW YOUR EFFORT")
                .font(WT.cond(44, .heavy))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.7)
            Text("A 2½-minute demo — not a medical test. Stop any time.")
                .font(WT.body(15))
                .foregroundStyle(WT.textSecondary)

            // Age — only to set a safe maximum heart rate. A wheel gets from 35 to 62
            // in one flick; a stepper takes 27 taps.
            HStack {
                Text("Age").font(WT.body(16, .semibold)).foregroundStyle(.white)
                Spacer()
                Picker("Age", selection: $age) {
                    ForEach(18...90, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.wheel)
                .frame(width: 110, height: 110)
                .clipped()
                .accessibilityIdentifier("demo-age")
            }
            .padding(.horizontal, 16)
            .background(WT.panel, in: RoundedRectangle(cornerRadius: 14))

            Toggle(isOn: $healthyConfirmed) {
                Text("I'm a healthy adult with no heart condition, chest pain, or dizziness on exertion.")
                    .font(WT.body(14))
                    .foregroundStyle(WT.textLight)
            }
            .tint(WT.msgGood)

            Spacer()

            Button(action: onStart) { DemoButtonLabel("START") }
                .buttonStyle(BroadcastPrimaryButtonStyle())
                .disabled(!healthyConfirmed)
                .opacity(healthyConfirmed ? 1 : 0.4)
                .accessibilityIdentifier("demo-start")
        }
        .padding(24)
    }
}

private struct DemoButtonLabel: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(WT.cond(22, .heavy)).tracking(2.2)
            .foregroundStyle(.white)
    }
}

// MARK: - Active demo

private struct PitchDemoActiveView: View {
    let manager: PitchDemoSessionManager
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            header

            Text(instruction)
                .font(WT.cond(30, .heavy))
                .foregroundStyle(.white)
                .lineLimit(2).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)

            if manager.phase == .connecting {
                connecting
            } else {
                DemoTraceView(trace: manager.trace, baseline: manager.baselineHR,
                              targets: manager.targets, reached: manager.levelsReached)
                    .frame(minHeight: 120, maxHeight: 220)
                Spacer(minLength: 0)
                hero
                targetRow
                Spacer(minLength: 0)
                cueBanner
            }

            Button(action: onStop) {
                Text("STOP")
                    .font(WT.cond(18, .heavy)).tracking(1.8)
                    .foregroundStyle(WT.textLight)
            }
            .buttonStyle(BroadcastSecondaryButtonStyle())
            .accessibilityIdentifier("demo-stop")
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Phase chip + clock, as in the live workout. No red on this screen (spec §6).
    private var header: some View {
        HStack(spacing: 0) {
            Text(stageTitle)
                .font(WT.cond(20, .heavy)).tracking(1)
                .foregroundStyle(.black)
                .padding(.horizontal, 12).frame(height: 44)
                .background(accent)
            if showsClock {
                Text(manager.stageRemaining.msClock)
                    .font(WT.cond(28, .bold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 44)
                    .background(WT.surface)
            }
            Spacer()
            DemoLevelMarks(reached: manager.levelsReached, size: 22)
        }
        .frame(height: 44)
    }

    private var connecting: some View {
        VStack(spacing: 18) {
            Spacer()
            ProgressView().controlSize(.large).tint(WT.msgSlowDown)
            Text("Connecting to the Watch…")
                .font(WT.body(16, .semibold)).foregroundStyle(WT.textLight)
            if manager.connectionSlow {
                Text("Still no heart rate. Check that the Watch is unlocked and snug on the wrist, then open HeartCoach on it.")
                    .font(WT.body(15)).foregroundStyle(WT.textSecondary)
                    .multilineTextAlignment(.center)
                Button { manager.retryConnection() } label: {
                    Text("TRY AGAIN")
                        .font(WT.cond(18, .heavy)).tracking(1.8).foregroundStyle(.white)
                }
                .buttonStyle(BroadcastSecondaryButtonStyle())
                .accessibilityIdentifier("demo-retry")
            }
            Spacer()
        }
    }

    private var hero: some View {
        HStack(alignment: .lastTextBaseline, spacing: 10) {
            Text(manager.currentHR > 0 && !manager.signalLost ? "\(manager.currentHR)" : "--")
                .font(WT.cond(140, .heavy)).monospacedDigit()
                .foregroundStyle(manager.signalLost ? WT.textTertiary : accent)
                .lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.3), value: manager.currentHR)
            Text("BPM")
                .font(WT.cond(18, .bold)).tracking(4).foregroundStyle(WT.textSecondary)
        }
    }

    @ViewBuilder
    private var targetRow: some View {
        if case .level = manager.phase {
            VStack(spacing: 6) {
                TargetBar(current: manager.currentHR, target: manager.targetHR,
                          baseline: manager.baselineHR, reached: manager.reachedCurrent)
                    .frame(height: 44)
                Text(targetText)
                    .font(WT.cond(20, .bold)).tracking(1)
                    .foregroundStyle(manager.reachedCurrent ? WT.msgGood : WT.textLight)
                    .monospacedDigit()
            }
        }
    }

    /// The spoken line, on screen: conference floors are loud.
    private var cueBanner: some View {
        HStack(spacing: 0) {
            Rectangle().fill(manager.signalLost ? WT.warning : accent).frame(width: 10)
            Text(manager.signalLost ? "No heart-rate signal. Demo on hold. Check the Watch." : manager.lastCue)
                .font(WT.body(17, .semibold)).foregroundStyle(.black)
                .lineLimit(2).minimumScaleFactor(0.8)
                .padding(.horizontal, 14)
            Spacer(minLength: 0)
        }
        .frame(height: 72)
        .background(WT.bannerPaper)
    }

    private var showsClock: Bool { manager.phase != .connecting }

    private var targetText: String {
        if manager.reachedCurrent { return "TARGET \(manager.targetHR) REACHED" }
        let gap = manager.targetHR - manager.currentHR
        return gap > 0 ? "\(gap) TO GO · TARGET \(manager.targetHR)" : "TARGET \(manager.targetHR)"
    }

    private var stageTitle: String {
        switch manager.phase {
        case .connecting: return "GET READY"
        case .baseline:   return "BASELINE"
        case .settling:   return "LET'S WAIT"
        case .level(let n): return "LEVEL \(n)"
        case .wrapUp:     return "WRAP-UP"
        default:          return ""
        }
    }

    private var instruction: String {
        switch manager.phase {
        case .connecting: return "Put on the Watch and stand still"
        case .baseline:   return "Stand still, breathe normally"
        case .settling:   return "Your heart's already up. Breathe slowly"
        case .level(1):   return "Easy march in place"
        case .level(2):   return "Brisk march, swing your arms"
        case .level(3):   return "High knees or a fast march"
        case .wrapUp:     return "Slow down and breathe"
        default:          return ""
        }
    }

    // Calm blue baseline → soft orange pushing → green when reached. No red (spec §6).
    private var accent: Color {
        switch manager.phase {
        case .level:
            return manager.reachedCurrent ? WT.msgGood : WT.msgSpeedUp
        case .baseline, .connecting, .settling:
            return WT.msgSlowDown
        default:
            return .white
        }
    }
}

/// Three marks, filled as each level is reached.
private struct DemoLevelMarks: View {
    let reached: [Bool]
    let size: CGFloat

    var body: some View {
        HStack(spacing: size * 0.3) {
            ForEach(reached.indices, id: \.self) { i in
                Image(systemName: reached[i] ? "checkmark.circle.fill" : "\(i + 1).circle")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(reached[i] ? WT.msgGood : WT.textTertiary)
                    .accessibilityLabel("Level \(i + 1) \(reached[i] ? "reached" : "not reached")")
            }
        }
    }
}

/// The pitch in one picture: heart rate climbing a three-step staircase of targets.
/// X is demo time. Y fits the targets and every reading.
private struct DemoTraceView: View {
    let trace: [PitchDemoSessionManager.TracePoint]
    let baseline: Int
    let targets: [Int]
    let reached: [Bool]

    var body: some View {
        Canvas { ctx, size in
            let values = trace.map(\.hr) + targets + (baseline > 0 ? [baseline] : [])
            guard let low = values.min(), let high = values.max() else { return }
            let lo = Double(low) - 8
            let span = Double(high) + 14 - lo
            let total = CGFloat(PitchDemoSessionManager.totalSec)

            func x(_ second: Int) -> CGFloat { CGFloat(second) / total * size.width }
            func y(_ hr: Int) -> CGFloat { size.height * (1 - CGFloat((Double(hr) - lo) / span)) }

            // Target steps, each spanning its own level.
            for (i, target) in targets.enumerated() {
                let start = x(PitchDemoSessionManager.baselineSec + i * PitchDemoSessionManager.levelSec)
                let end = x(PitchDemoSessionManager.baselineSec + (i + 1) * PitchDemoSessionManager.levelSec)
                let hit = reached.indices.contains(i) && reached[i]
                let color = hit ? WT.msgGood : WT.textSecondary
                let step = CGRect(x: start + 1, y: y(target), width: end - start - 2,
                                  height: size.height - y(target))
                ctx.fill(Path(step), with: .color(color.opacity(hit ? 0.22 : 0.12)))
                ctx.fill(Path(CGRect(x: step.minX, y: step.minY - 1, width: step.width, height: 2)),
                         with: .color(color))
                ctx.draw(Text("\(target)").font(WT.cond(15, .bold)).foregroundStyle(color),
                         at: CGPoint(x: step.minX + 4, y: step.minY - 3), anchor: .bottomLeading)
            }

            guard let last = trace.last else { return }
            var line = Path()
            for (i, point) in trace.enumerated() {
                let p = CGPoint(x: x(point.second), y: y(point.hr))
                if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            ctx.stroke(line, with: .color(.white),
                       style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            let tip = CGPoint(x: x(last.second), y: y(last.hr))
            ctx.fill(Path(ellipseIn: CGRect(x: tip.x - 5, y: tip.y - 5, width: 10, height: 10)),
                     with: .color(.white))
        }
        .padding(10)
        .background(WT.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(WT.panelStroke, lineWidth: 1))
        .accessibilityElement()
        .accessibilityLabel("Heart rate trace against the three level targets")
    }
}

/// Horizontal track: a target line and a dot that tracks HR, on a scale from
/// baseline×0.9 to target×1.15.
private struct TargetBar: View {
    let current: Int
    let target: Int
    let baseline: Int
    let reached: Bool

    var body: some View {
        GeometryReader { geo in
            let lo = Double(baseline) * 0.9
            let hi = Double(target) * 1.15
            let span = max(1, hi - lo)
            let targetX = CGFloat((Double(target) - lo) / span) * geo.size.width
            let dotFrac = min(1, max(0, (Double(current) - lo) / span))
            let dotX = CGFloat(dotFrac) * geo.size.width

            ZStack(alignment: .leading) {
                Capsule().fill(WT.surface).frame(height: 10)
                    .frame(maxHeight: .infinity)

                // Target marker
                Rectangle()
                    .fill(reached ? WT.msgGood : WT.textSecondary)
                    .frame(width: 3, height: 40)
                    .position(x: targetX, y: geo.size.height / 2)

                // Moving HR dot
                Circle()
                    .fill(reached ? WT.msgGood : WT.msgSpeedUp)
                    .frame(width: 22, height: 22)
                    .position(x: dotX, y: geo.size.height / 2)
                    .animation(.easeOut(duration: 0.4), value: current)
            }
        }
    }
}

// MARK: - Results

private struct PitchDemoResultsView: View {
    let manager: PitchDemoSessionManager
    let onDone: () -> Void

    private var reachedCount: Int { manager.levelsReached.filter { $0 }.count }
    /// Highest level reached. Not the count: someone can miss level 2 and hit level 3.
    private var highestLevel: Int { (manager.levelsReached.lastIndex(of: true) ?? -1) + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(headline)
                .font(WT.cond(44, .heavy))
                .foregroundStyle(.white)
                .lineLimit(2).minimumScaleFactor(0.6)
                .padding(.top, 24)

            DemoTraceView(trace: manager.trace, baseline: manager.baselineHR,
                          targets: manager.targets, reached: manager.levelsReached)
                .frame(minHeight: 140, maxHeight: 240)

            HStack(spacing: 28) {
                stat("\(manager.baselineHR)", "START BPM")
                stat("\(manager.peakHR)", "PEAK BPM")
                Spacer(minLength: 0)
                DemoLevelMarks(reached: manager.levelsReached, size: 30)
            }

            Text(message)
                .font(WT.body(16))
                .foregroundStyle(WT.textLight)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            if let url = PitchDemoView.signUpURL, let code = Self.qrImage(for: url) {
                HStack(spacing: 16) {
                    Image(uiImage: code)
                        .interpolation(.none).resizable().scaledToFit()
                        .frame(width: 128, height: 128)
                        .padding(10)
                        .background(.white)
                        .accessibilityLabel("QR code to sign up")
                    Text("SCAN TO\nTRY IT")
                        .font(WT.cond(30, .heavy)).foregroundStyle(.white)
                }
            }

            Button(action: onDone) { DemoButtonLabel("DONE") }
                .buttonStyle(BroadcastPrimaryButtonStyle())
                .accessibilityIdentifier("demo-done")
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(WT.cond(48, .heavy)).monospacedDigit().foregroundStyle(.white)
            Text(label).font(WT.body(11, .semibold)).foregroundStyle(WT.textSecondary)
        }
    }

    private var headline: String {
        reachedCount == 0 ? "GOOD EFFORT" : "YOU MOVED YOUR HEART\nON COMMAND"
    }

    private var message: String {
        switch reachedCount {
        case 3: return "All three levels — your heart followed every step. First month's on us."
        case 0: return "Your heart took a little longer today, and that's completely normal."
        default: return "You reached Level \(highestLevel). Your heart followed your effort — that's the whole idea."
        }
    }

    private static func qrImage(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Safety stop

private struct PitchDemoStoppedView: View {
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 52))
                .foregroundStyle(WT.msgSlowDown)
            Text("WE EASED OFF")
                .font(WT.cond(44, .heavy))
                .foregroundStyle(.white)
            Text("Your heart rate got high, so we stopped here. Great effort — this is the safety feature at work.")
                .font(WT.body(16))
                .foregroundStyle(WT.textLight)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
            Spacer()
            Button(action: onDone) { DemoButtonLabel("DONE") }
                .buttonStyle(BroadcastSecondaryButtonStyle())
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}
