import SwiftUI

struct RootView: View {
    private var breaks: BreakController { BreakController.shared }

    var body: some View {
        // Read here (not only inside the Binding) so Observation re-renders the root when a break starts or ends.
        let isOnBreak = breaks.isOnBreak
        TabView {
            // v1.1: the curriculum tab comes first (커리 / 서재 / 복습 / 설정).
            NavigationStack {
                CurriculumView()
            }
            .tabItem { Label("커리", systemImage: "map") }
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
