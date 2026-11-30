import SwiftUI

struct RootView: View {
    private var breaks: BreakController { BreakController.shared }

    var body: some View {
        // Read here (not only inside the Binding) so Observation re-renders the root when a break starts or ends.
        let isOnBreak = breaks.isOnBreak
        TabView {
            LibraryView()
                .tabItem { Label("서재", systemImage: "books.vertical") }
            NavigationStack {
                ReviewQueueView()
            }
            .tabItem { Label("복습", systemImage: "arrow.triangle.2.circlepath") }
            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("설정", systemImage: "gearshape") }
        }
        .fullScreenCover(isPresented: Binding(get: { isOnBreak }, set: { _ in })) {
            BreakOverlayView(controller: breaks)
        }
    }
}
