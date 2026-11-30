import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label("서재", systemImage: "books.vertical") }
            ReviewPlaceholderView()
                .tabItem { Label("복습", systemImage: "arrow.triangle.2.circlepath") }
            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("설정", systemImage: "gearshape") }
        }
    }
}

private struct ReviewPlaceholderView: View {
    var body: some View {
        ContentUnavailableView(
            "복습 큐는 다음 업데이트(M2)에서 열립니다",
            systemImage: "calendar.badge.clock",
            description: Text("오답·부분정답·찝찝(△)·시간초과 문항이 1일/3일/7일 간격으로 모입니다.")
        )
    }
}
