import SwiftUI
import UIKit
import UserNotifications

/// "Tell me about problems", under the subscriptions: Linker's subscription
/// notifications switch (GET /v1/notifications). It shows on only while iOS
/// lets Linker notify too; turning it on asks for that the first time, and
/// opens iOS's settings once it was refused.
struct SubscriptionNotesToggle: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var permission = UNAuthorizationStatus.notDetermined
    @State private var asking = false

    private var allowed: Bool { permission == .authorized || permission == .provisional || permission == .ephemeral }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { model.subscriptionNotes == true && allowed }, set: set)) {
                Text(Words.ui("phone.subNotes"))
            }
            .disabled(model.subscriptionNotes == nil || model.busy || asking)
        } footer: {
            Text(Words.ui(permission == .denied ? "set.note.denied" : "phone.subNotes.hint"))
        }
        .panelRows()
        .onAppear { model.loadSubscriptionNotes() }
        // Allowed or not in iOS's settings meanwhile.
        .task(id: scenePhase) { permission = await SubscriptionRefresh.status() }
    }

    private func set(_ on: Bool) {
        guard on, !allowed else {
            model.setSubscriptionNotes(on)
            return
        }
        if permission == .denied, let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            openURL(url)
        }
        asking = true
        Task {
            _ = await SubscriptionRefresh.ask()
            permission = await SubscriptionRefresh.status()
            asking = false
            if allowed, model.subscriptionNotes != true { model.setSubscriptionNotes(true) }
        }
    }
}
