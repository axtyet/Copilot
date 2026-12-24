//
//  PageLifecycleLogModifier.swift
//  mtsk
//
//  Created by Codex on 2026/5/3.
//

import Foundation
import SwiftUI

private struct PageLifecycleLogModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var container: DependencyContainer
    @State private var appearedAt: Date?

    let pageName: String
    let metadata: @MainActor () -> String?

    func body(content: Content) -> some View {
        content
            .onAppear {
                appearedAt = Date()
                log("appear")
            }
            .onDisappear {
                let durationText: String
                if let appearedAt {
                    durationText = String(format: " duration=%.2fs", Date().timeIntervalSince(appearedAt))
                } else {
                    durationText = ""
                }
                log("disappear\(durationText)")
            }
            .onChangeCompat(of: scenePhase) { phase in
                log("scenePhase=\(phase.logName)")
            }
    }

    private func log(_ event: String) {
        let suffix = metadata().flatMap { $0.isEmpty ? nil : " \($0)" } ?? ""
        container.logger.log("\(pageName) \(event)\(suffix)", category: "page")
    }
}

extension View {
    func pageLifecycleLog(
        _ pageName: String,
        metadata: @escaping @MainActor () -> String? = { nil }
    ) -> some View {
        modifier(PageLifecycleLogModifier(pageName: pageName, metadata: metadata))
    }
}

private extension ScenePhase {
    var logName: String {
        switch self {
        case .active:
            return "active"
        case .inactive:
            return "inactive"
        case .background:
            return "background"
        @unknown default:
            return "unknown"
        }
    }
}
