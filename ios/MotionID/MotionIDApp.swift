import SwiftUI

@main
@MainActor
struct MotionIDApp: App {
    @StateObject private var store = StudyStore()
    @StateObject private var recorder = MotionRecorder()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(store: store, recorder: recorder)
                .onChange(of: scenePhase) { phase in
                    if phase != .active { recorder.stop(reason: "App left the foreground.") }
                }
        }
    }
}
