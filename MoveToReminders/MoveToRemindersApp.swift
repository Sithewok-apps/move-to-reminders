import SwiftUI

@main
struct MoveToRemindersApp: App {
    @StateObject private var writer = RemindersWriter()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup { ContentView().environmentObject(writer) }
            .onChange(of: phase) { _, now in if now == .active { writer.refreshAccess() } }
    }
}
