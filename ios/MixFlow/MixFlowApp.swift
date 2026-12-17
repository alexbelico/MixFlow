import SwiftUI

@main
struct MixFlowApp: App {
    @StateObject private var session = SessionModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .preferredColorScheme(.dark)
                .onAppear { session.boot() }
        }
    }
}
