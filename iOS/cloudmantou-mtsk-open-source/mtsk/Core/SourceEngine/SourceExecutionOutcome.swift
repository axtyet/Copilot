//
//  SourceExecutionOutcome.swift
//  mtsk
//
//  Created by Codex on 2026/4/20.
//

import Foundation

enum SourceExecutionOutcome: String, Codable, Hashable {
    case success
    case blocked
    case fail
    /// The check was cancelled (user stop / task cancelled). Not a verdict on
    /// the source: it must not touch failure groups or disable state.
    case cancelled
    /// The check was deliberately not executed (e.g. static preflight found
    /// interactive capabilities). Not a verdict on the source.
    case skipped
}

enum SourceExecutionOutcomeClassifier {
    static func classify(_ error: Error) -> SourceExecutionOutcome {
        switch error as? ReaderError {
        case .sourceBlocked?, .sourceAccessDenied?: return .blocked
        default: break
        }
        let message = error.localizedDescription.lowercased()
        let blockedHints = [
            "http 401",
            "http 403",
            "http 429",
            "forbidden",
            "cloudflare",
            "captcha",
            "challenge",
            "blocked",
            "access denied",
            "cf-ray",
            "需要登录",
            "登录后",
            "付费章节",
            "需要购买",
            "payaction"
        ]
        if blockedHints.contains(where: { message.contains($0) }) {
            return .blocked
        }
        return .fail
    }
}
