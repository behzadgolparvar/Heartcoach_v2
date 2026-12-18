import SwiftUI

/// First screen shown on every launch: lets the person choose between opening the
/// real app (sign in / program) and running the 2.5-minute pitch demo (no login).
/// The main app is the primary action; the demo is a smaller secondary affordance.
struct LandingView: View {
    /// Called when the person chooses the real app — RootView then resolves the
    /// normal auth flow (sign in / onboarding / main).
    let onOpenApp: () -> Void
    /// Called when the person chooses the demo.
    let onRunDemo: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 10) {
                Text("HEARTCOACH")
                    .font(WT.cond(42, .heavy))
                    .foregroundStyle(.white)
                    .tracking(1)
                Text("Your heart, your pace.")
                    .font(WT.body(16))
                    .foregroundStyle(WT.textSecondary)
            }

            Spacer()

            VStack(spacing: 16) {
                Button(action: onOpenApp) {
                    Text("MAIN PROGRAM")
                        .font(WT.cond(22, .heavy)).tracking(2.2)
                        .foregroundStyle(.white)
                }
                .buttonStyle(BroadcastPrimaryButtonStyle())
                .accessibilityIdentifier("landing-open-app")

                Button(action: onRunDemo) {
                    Text("DEMO")
                        .font(WT.cond(22, .heavy)).tracking(2.2)
                        .foregroundStyle(.white)
                }
                .buttonStyle(BroadcastSecondaryButtonStyle())
                .accessibilityIdentifier("landing-run-demo")
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WT.bg)
        .preferredColorScheme(.dark)
    }
}
