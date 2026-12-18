import SwiftUI

struct MainTabView: View {
    /// Returns to the launch chooser (MAIN PROGRAM / DEMO); nil hides the back control.
    var onBackToLanding: (() -> Void)? = nil

    var body: some View {
        TabView {
            HomeView(onBackToLanding: onBackToLanding)
                .tabItem { Label("Home", systemImage: "house.fill") }

            HistoryView()
                .tabItem { Label("History", systemImage: "list.bullet") }

            ProfileView()
                .tabItem { Label("Profile", systemImage: "person.fill") }
        }
        .preferredColorScheme(.dark)
    }
}
