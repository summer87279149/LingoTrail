import SwiftUI

@main
struct LingoTrailWatchApp: App {
    @State private var recorder = WatchRecorderController()

    var body: some Scene {
        WindowGroup {
            ContentView(recorder: recorder)
        }
        .backgroundTask(.watchConnectivity) {
            await recorder.handleBackgroundWatchConnectivityWake()
        }
    }
}
