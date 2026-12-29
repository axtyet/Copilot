import Combine
import SwiftUI
import TweakCore
import TweakUI

/// Uses the Tweaks tab's existing navigation stack. The session owns its host
/// and survives sheet presentation without a global manager or app entry point.
struct LaraLoaderScreen: View {
    @State private var session: TweakCore.LoaderSession?
    @State private var error: String?

    var body: some View {
        Group {
            if let session {
                TweakUI.TweakLoaderView(session: session) {
                    LaraLoaderCapabilities(session: session, copyIcons: LaraTweakHost.copyIcons)
                }
            } else if let error {
                VStack(spacing: 16) {
                    Label("Library unavailable", systemImage: "exclamationmark.folder")
                        .font(.headline)
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry", action: open)
                }
                .padding()
            } else {
                ProgressView("Loading tweaks…").onAppear(perform: open)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(laramgr.shared.$rcready.removeDuplicates().dropFirst()) { _ in
            session?.objectWillChange.send()
        }
    }

    private func open() {
        do {
            let directory = URL.applicationSupportDirectory.appendingPathComponent("TweakLoader")
            let host = LaraTweakHost(runner: LaraSpringBoard(mgr: .shared))
            session = try TweakCore.LoaderSession(host: host, directory: directory)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
