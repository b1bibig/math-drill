import SwiftUI
import SwiftData

@main
struct MathDrillApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(for: SmokeRecord.self)
    }
}
