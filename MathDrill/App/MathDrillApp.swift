import SwiftUI
import SwiftData

@main
struct MathDrillApp: App {
    @State private var bootstrap = StoreBootstrap()

    init() {
        AppPreferences.registerDefaults()
    }

    var body: some Scene {
        WindowGroup {
            if let container = bootstrap.container {
                RootView()
                    .modelContainer(container)
            } else {
                StoreRecoveryView(bootstrap: bootstrap)
            }
        }
    }
}
