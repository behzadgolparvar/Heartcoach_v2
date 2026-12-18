import SwiftUI
import HeartRateCoachCore

/// Reached from the landing screen's DEMO button. Offers two no-login demos:
/// a short 2½-minute pitch demo, and a full Continuous coaching session that shows
/// the real workout experience without onboarding.
struct DemoContainerView: View {
    let container: AppContainer
    let onClose: () -> Void

    private enum Mode { case chooser, pitch, fullGate, fullSession }
    @State private var mode: Mode = .chooser
    @State private var age = 35
    @State private var restingHR = 65
    @State private var healthyConfirmed = false
    @State private var fullVM: WorkoutViewModel?

    var body: some View {
        ZStack {
            WT.bg.ignoresSafeArea()
            switch mode {
            case .chooser:
                chooser
            case .pitch:
                PitchDemoView(voice: container.voiceFeedbackService,
                              watch: container.watchBridge,
                              healthKit: container.healthKitService,
                              onClose: { mode = .chooser })
            case .fullGate:
                DemoSessionGate(age: $age,
                                restingHR: $restingHR,
                                healthyConfirmed: $healthyConfirmed,
                                onStart: startFullSession,
                                onCancel: { mode = .chooser })
            case .fullSession:
                if let fullVM {
                    NavigationStack {
                        WorkoutView(onFinish: { self.fullVM = nil; mode = .chooser })
                            .environment(fullVM)
                    }
                } else {
                    preparing
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Chooser

    private var chooser: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .font(WT.body(15)).foregroundStyle(WT.textSecondary)
            }
            .padding(.top, 8)

            Spacer()

            VStack(spacing: 10) {
                Text("DEMO")
                    .font(WT.cond(40, .heavy)).foregroundStyle(.white).tracking(2)
                Text("Pick what you'd like to try.")
                    .font(WT.body(16)).foregroundStyle(WT.textSecondary)
            }

            Spacer()

            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Button(action: { mode = .pitch }) {
                        Text("SHORT 2½-MIN DEMO")
                            .font(WT.cond(20, .heavy)).tracking(1.5).foregroundStyle(.white)
                    }
                    .buttonStyle(BroadcastPrimaryButtonStyle())
                    .accessibilityIdentifier("demo-pick-short")
                    Text("Watch your heart follow your effort.")
                        .font(WT.body(13)).foregroundStyle(WT.textSecondary)
                }

                VStack(spacing: 8) {
                    Button(action: { mode = .fullGate }) {
                        Text("FULL SESSION DEMO")
                            .font(WT.cond(20, .heavy)).tracking(1.5).foregroundStyle(.white)
                    }
                    .buttonStyle(BroadcastSecondaryButtonStyle())
                    .accessibilityIdentifier("demo-pick-full")
                    Text("A real Continuous coaching session — no sign-up.")
                        .font(WT.body(13)).foregroundStyle(WT.textSecondary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .padding(.horizontal, 24)
    }

    private var preparing: some View {
        VStack(spacing: 16) {
            ProgressView().tint(.white)
            Text("Starting your session…")
                .font(WT.body(15)).foregroundStyle(WT.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Full session

    private func startFullSession() {
        guard let zones = try? ZoneCalculator.calculate(age: age, restingHR: restingHR).zones else { return }
        mode = .fullSession   // show the "Starting…" placeholder while the Watch settles

        // A short demo run earlier in this launch may still own a Watch workout; the
        // Watch rejects a second one while the first is tearing down (→ "NO HR"). End
        // any lingering workout and let it settle before launching a fresh session.
        container.watchBridge.sendCommand("workoutStopped")

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard mode == .fullSession else { return }   // user backed out meanwhile
            let wvm = container.makeWorkoutViewModel(
                zones: zones,
                restingHR: restingHR,
                maxHR: ZoneCalculator.maxHR(for: age),
                stage: .foundation)
            wvm.isMuted = false              // a demo should always be audible
            wvm.start(program: .continuous)  // Continuous only (spec)
            fullVM = wvm
        }
    }
}

/// Minimal intake + consent shared by the full-session demo (age sets a safe max HR).
private struct DemoSessionGate: View {
    @Binding var age: Int
    @Binding var restingHR: Int
    @Binding var healthyConfirmed: Bool
    let onStart: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .font(WT.body(15)).foregroundStyle(WT.textSecondary)
            }

            Spacer()

            Text("FULL SESSION DEMO")
                .font(WT.cond(28, .heavy)).foregroundStyle(.white)
            Text("A real Continuous coaching session. Stop any time — not a medical test.")
                .font(WT.body(15)).foregroundStyle(WT.textSecondary)

            VStack(spacing: 14) {
                HStack(spacing: 16) {
                    Text("Age").foregroundStyle(.white)
                    Spacer()
                    Text("\(age)").font(WT.cond(26, .bold)).foregroundStyle(.white).monospacedDigit()
                    Stepper("Age", value: $age, in: 15...90).labelsHidden().fixedSize()
                }

                Divider().overlay(WT.divider)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 16) {
                        Text("Resting HR").foregroundStyle(.white)
                        Spacer()
                        Text("\(restingHR)").font(WT.cond(26, .bold)).foregroundStyle(.white).monospacedDigit()
                        Stepper("Resting HR", value: $restingHR, in: 40...100).labelsHidden().fixedSize()
                    }
                    Text("Your heart rate at rest — for example, 65.")
                        .font(WT.body(12)).foregroundStyle(WT.textSecondary)
                }
            }
            .font(WT.body(16))
            .padding(16)
            .background(WT.panel, in: RoundedRectangle(cornerRadius: 12))

            Toggle(isOn: $healthyConfirmed) {
                Text("I'm a healthy adult with no heart condition, chest pain, or dizziness on exertion.")
                    .font(WT.body(14)).foregroundStyle(WT.textLight)
            }
            .tint(WT.msgGood)

            Spacer()

            Button(action: onStart) {
                Text("Start session").frame(maxWidth: .infinity)
            }
            .buttonStyle(BroadcastPrimaryButtonStyle())
            .disabled(!healthyConfirmed)
            .opacity(healthyConfirmed ? 1 : 0.4)
            .accessibilityIdentifier("demo-full-start")
        }
        .padding(24)
    }
}
