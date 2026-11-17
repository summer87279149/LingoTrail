import SwiftUI
import TrailFeatures

@main
struct LingoTrailApp: App {
    init() {
        TrailRootView.activateBackgroundBridges()
    }

    var body: some Scene {
        WindowGroup {
            TrailRootView()
        }
    }
}
