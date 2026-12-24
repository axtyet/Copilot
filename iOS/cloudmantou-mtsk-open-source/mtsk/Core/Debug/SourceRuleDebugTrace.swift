//
//  SourceRuleDebugTrace.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import Foundation

struct SourceRuleDebugTraceEvent: Codable, Hashable, Identifiable {
    let id: UUID
    let timestamp: Date
    let sourceKey: String
    let actionID: String
    let ruleKind: String
    let rule: String
    let inputPreview: String
    let outputPreview: String
    let outputCount: Int
    let elapsedMs: Int

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        sourceKey: String,
        actionID: String,
        ruleKind: String,
        rule: String,
        inputPreview: String,
        outputPreview: String,
        outputCount: Int,
        elapsedMs: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.sourceKey = sourceKey
        self.actionID = actionID
        self.ruleKind = ruleKind
        self.rule = rule
        self.inputPreview = inputPreview
        self.outputPreview = outputPreview
        self.outputCount = outputCount
        self.elapsedMs = elapsedMs
    }
}

struct SourceRuleDebugTraceOverride: Codable, Hashable {
    var output: [String]?
    var variables: [String: String]

    var isEmpty: Bool {
        output == nil && variables.isEmpty
    }
}

final class SourceRuleDebugTraceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private let pauseCondition = NSCondition()
    private var storage: [SourceRuleDebugTraceEvent] = []
    private var overrides: [UUID: SourceRuleDebugTraceOverride] = [:]
    private let maxEvents: Int
    private let maxPreviewLength: Int
    private let breakpointText: String
    private let pauseEveryRule: Bool
    private let onUpdate: (@Sendable ([SourceRuleDebugTraceEvent], SourceRuleDebugTraceEvent?) -> Void)?
    private var pausedEventID: UUID?
    private var stopRequested = false

    init(
        maxEvents: Int = 600,
        maxPreviewLength: Int = 1_200,
        breakpointText: String = "",
        pauseEveryRule: Bool = false,
        onUpdate: (@Sendable ([SourceRuleDebugTraceEvent], SourceRuleDebugTraceEvent?) -> Void)? = nil
    ) {
        self.maxEvents = max(maxEvents, 1)
        self.maxPreviewLength = max(maxPreviewLength, 120)
        self.breakpointText = breakpointText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.pauseEveryRule = pauseEveryRule
        self.onUpdate = onUpdate
    }

    func record(
        sourceKey: String,
        actionID: String,
        ruleKind: String,
        rule: String,
        input: Any,
        output: [String],
        elapsedMs: Int
    ) -> SourceRuleDebugTraceOverride? {
        let event = SourceRuleDebugTraceEvent(
            sourceKey: sourceKey,
            actionID: actionID,
            ruleKind: ruleKind,
            rule: Self.preview(rule, limit: maxPreviewLength),
            inputPreview: Self.preview(input, limit: maxPreviewLength),
            outputPreview: Self.preview(output.joined(separator: "\n"), limit: maxPreviewLength),
            outputCount: output.count,
            elapsedMs: elapsedMs
        )
        lock.lock()
        storage.append(event)
        if storage.count > maxEvents {
            storage.removeFirst(storage.count - maxEvents)
        }
        let snapshot = storage
        lock.unlock()
        let shouldPause = shouldPause(on: event)
        onUpdate?(snapshot, shouldPause ? event : nil)
        if shouldPause {
            waitForResume(eventID: event.id)
        }
        pauseCondition.lock()
        let override = overrides.removeValue(forKey: event.id)
        pauseCondition.unlock()
        return override?.isEmpty == true ? nil : override
    }

    func events() -> [SourceRuleDebugTraceEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func resume(override: SourceRuleDebugTraceOverride? = nil, eventID: UUID? = nil) {
        pauseCondition.lock()
        if let override, !override.isEmpty, let id = eventID ?? pausedEventID {
            overrides[id] = override
        }
        pausedEventID = nil
        pauseCondition.broadcast()
        pauseCondition.unlock()
    }

    func stop() {
        pauseCondition.lock()
        stopRequested = true
        pausedEventID = nil
        pauseCondition.broadcast()
        pauseCondition.unlock()
    }

    var pausedID: UUID? {
        pauseCondition.lock()
        defer { pauseCondition.unlock() }
        return pausedEventID
    }

    private func shouldPause(on event: SourceRuleDebugTraceEvent) -> Bool {
        if pauseEveryRule {
            return true
        }
        guard !breakpointText.isEmpty else { return false }
        return event.actionID.localizedCaseInsensitiveContains(breakpointText)
            || event.ruleKind.localizedCaseInsensitiveContains(breakpointText)
            || event.rule.localizedCaseInsensitiveContains(breakpointText)
            || event.inputPreview.localizedCaseInsensitiveContains(breakpointText)
            || event.outputPreview.localizedCaseInsensitiveContains(breakpointText)
    }

    private func waitForResume(eventID: UUID) {
        pauseCondition.lock()
        pausedEventID = eventID
        while pausedEventID == eventID && !stopRequested {
            if Thread.isMainThread {
                pauseCondition.unlock()
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
                pauseCondition.lock()
            } else {
                pauseCondition.wait(until: Date(timeIntervalSinceNow: 0.25))
            }
        }
        pauseCondition.unlock()
    }

    private static func preview(_ value: Any, limit: Int) -> String {
        let text: String
        switch value {
        case let string as String:
            text = string
        case let array as [String]:
            text = array.joined(separator: "\n")
        case let dictionary as [String: Any]:
            if let data = try? JSONSerialization.data(withJSONObject: dictionary, options: [.prettyPrinted]),
               let json = String(data: data, encoding: .utf8) {
                text = json
            } else {
                text = String(describing: value)
            }
        default:
            text = String(describing: value)
        }
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count > limit else { return normalized }
        return String(normalized.prefix(limit)) + "\n…"
    }
}

enum SourceRuleDebugTrace {
    @TaskLocal static var recorder: SourceRuleDebugTraceRecorder?
}
