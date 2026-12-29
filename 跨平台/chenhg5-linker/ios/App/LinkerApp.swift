import SwiftUI
import UserNotifications

@main
struct LinkerApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    /// Hosting the screenshot tests (ios/Screenshots): no Linker is
    /// opened; the tests render screens from fixture data.
    private static let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        // Before the app finishes launching, or a tap that opened it is lost.
        UNUserNotificationCenter.current().delegate = NotificationTaps.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .onChange(of: scenePhase) { _, phase in
                    guard !Self.testing else { return }
                    model.setActive(phase == .active)
                    if phase == .background { SubscriptionRefresh.schedule() }
                }
                .onAppear {
                    NotificationTaps.shared.onTap = { model.tab = .settings }
                    if !Self.testing { model.setActive(true) }
                }
        }
        .backgroundTask(.appRefresh(SubscriptionRefresh.task)) { await SubscriptionRefresh.run() }
    }
}
