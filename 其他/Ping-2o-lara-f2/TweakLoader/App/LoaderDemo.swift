import SwiftUI
import TweakCore
import TweakUI

@main struct LoaderDemo: App {
    @StateObject private var host = MockHost()
    @State private var session: LoaderSession?
    @State private var problem: String?

    var body: some Scene {
        WindowGroup {
            Group {
                if let session {
                    TweakLoaderView(session: session) { HostPanel(host: host) }
                } else if let problem {
                    ContentUnavailableView {
                        Label("Library unavailable", systemImage: "exclamationmark.folder")
                    } description: {
                        Text(problem)
                    } actions: { Button("Retry", action: open) }
                } else { ProgressView().onAppear(perform: open) }
            }
        }
    }

    private func open() {
        let testID = ProcessInfo.processInfo.environment["LOADER_TEST_ID"].flatMap(UUID.init(uuidString:))
        let root = testID.map { URL.temporaryDirectory.appendingPathComponent($0.uuidString) }
            ?? URL.applicationSupportDirectory.appendingPathComponent("TweakLoader")
        do { session = try LoaderSession(host: host, directory: root) }
        catch { problem = error.localizedDescription }
    }
}

struct HostPanel: View {
    @ObservedObject var host: MockHost
    var body: some View {
        Section {
            Toggle("Connected", isOn: $host.connected).accessibilityIdentifier("connected")
            Toggle("Reject next change", isOn: $host.failNext).accessibilityIdentifier("reject")
            LabeledContent("Successful applies", value: String(host.applyCount))
                .accessibilityIdentifier("applyCount")
        } header: { Text("Mock host") } footer: {
            Text("Changes stay in this app. Disconnect to test offline behavior or reject a single update.")
        }
        Section("Applied tweaks") {
            if let snapshot = host.current {
                if snapshot.activeIDs.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(snapshot.activeIDs, id: \.self) { Text($0) }
                LabeledContent("Theme", value: snapshot.icons.name)
            } else { Text("Waiting for the first apply") }
        }
    }
}
