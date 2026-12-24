import Foundation

/// High-level synthesis direction strategy chosen deterministically for each planned segment.
enum SpeechAdaptiveDirectorStrategy: String, Codable, Equatable, Sendable {
    /// Native default synthesis (`"请朗读以下内容"`), zero director prompt overhead.
    /// Used for ordinary narration, system/numeric text, and short lines without explicit tone evidence.
    case basic
    /// Ultra-compact tone cue only (no story history block; strict total user-message cap).
    /// Used for short dialogue lines (1...30 graphemes) that carry explicit tone/manner evidence.
    case lightweightCue
    /// Context-aware演播 with dynamically budgeted `previousContext` and strict total user-message cap.
    /// Used for longer character speeches or emotionally/psychologically marked passages.
    case contextual
}

/// Deterministic adaptive policy deciding whether a segment uses basic synthesis, lightweight tone cue,
/// or budgeted contextual direction, strictly bounding both `previousContext` and total `user` message length.
struct SpeechAdaptiveDirectorPolicy: Equatable, Sendable {
    struct BudgetTier: Equatable, Sendable {
        let maxSpokenGraphemes: Int
        let maxPreviousContextGraphemes: Int
        let maxTotalUserGraphemes: Int
    }

    struct Decision: Equatable, Sendable {
        let strategy: SpeechAdaptiveDirectorStrategy
        let spokenGraphemes: Int
        let maxPreviousContextGraphemes: Int
        let maxTotalUserGraphemes: Int
        let toneCue: String?
        let reason: String
    }

    /// Initial calibrated tiers matching PR 2.2 experimental budget specification.
    var tiers: [BudgetTier] = [
        BudgetTier(maxSpokenGraphemes: 10, maxPreviousContextGraphemes: 0, maxTotalUserGraphemes: 28),
        BudgetTier(maxSpokenGraphemes: 30, maxPreviousContextGraphemes: 30, maxTotalUserGraphemes: 75),
        BudgetTier(maxSpokenGraphemes: 80, maxPreviousContextGraphemes: 80, maxTotalUserGraphemes: 135),
        BudgetTier(maxSpokenGraphemes: 150, maxPreviousContextGraphemes: 160, maxTotalUserGraphemes: 220),
        BudgetTier(maxSpokenGraphemes: Int.max, maxPreviousContextGraphemes: 240, maxTotalUserGraphemes: 300)
    ]

    static let `default` = SpeechAdaptiveDirectorPolicy()

    private static let systemOrMetaPrefixes: [String] = [
        "[系统", "【系统", "系统提示", "作者的话", "作者有话说", "本章完", "求月票", "求推荐"
    ]

    private static let emotionalOrPsychologicalMarkers: [String] = [
        "冷笑", "苦笑", "嗤笑", "狞笑", "嘲讽", "讽刺", "阴阳怪气",
        "压低声音", "低声", "轻声", "小声", "沙哑", "颤抖", "哽咽", "抽泣", "泪",
        "咬牙", "怒吼", "低吼", "喝道", "惊呼", "急促", "焦急", "惊恐",
        "杀意", "寒意", "悲痛", "绝望", "悔恨", "恐惧", "愤怒", "委屈", "心惊",
        "往事", "长叹", "轻叹", "叹息", "指节发白", "攥紧", "拳头", "冷汗",
        "意味深长", "漫不经心", "面无表情", "不屑", "颤声", "哑声", "嘶哑", "嘶吼"
    ]

    private static let leadingAttributionVerbs: [String] = [
        "说道", "道", "问", "喊", "吼", "叹", "答", "开口", "低语", "喃喃", "笑道", "冷笑道", "苦笑道"
    ]

    func budgetTier(forSpokenGraphemes count: Int) -> BudgetTier {
        tiers.first { count <= $0.maxSpokenGraphemes } ?? tiers[tiers.count - 1]
    }

    func decide(text: String, context: SpeechDirectorContext) -> Decision {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let spokenCount = trimmed.count
        let tier = budgetTier(forSpokenGraphemes: spokenCount)

        guard spokenCount > 0 else {
            return Decision(
                strategy: .basic,
                spokenGraphemes: 0,
                maxPreviousContextGraphemes: 0,
                maxTotalUserGraphemes: 0,
                toneCue: nil,
                reason: "empty_text"
            )
        }

        // System prompts, author notes, and stat/numeric lines always stay on native basic synthesis.
        if Self.looksLikeSystemOrNumericProse(trimmed) {
            return Decision(
                strategy: .basic,
                spokenGraphemes: spokenCount,
                maxPreviousContextGraphemes: 0,
                maxTotalUserGraphemes: 0,
                toneCue: nil,
                reason: "system_or_numeric"
            )
        }

        let explicitToneCue = Self.resolveToneCue(context: context)
        let hasEmotionalSignal = explicitToneCue != nil || Self.hasEmotionalOrPsychologicalSignal(text: trimmed, context: context)
        let isDialogue = context.isDialogue || Self.looksLikeDialogue(trimmed)

        // Tier 1: 1..10 graphemes — NEVER inject preceding prose; only allow ultra-short tone cue when explicit.
        if spokenCount <= 10 {
            if isDialogue, let toneCue = explicitToneCue {
                return Decision(
                    strategy: .lightweightCue,
                    spokenGraphemes: spokenCount,
                    maxPreviousContextGraphemes: 0,
                    maxTotalUserGraphemes: tier.maxTotalUserGraphemes,
                    toneCue: toneCue,
                    reason: "short_dialogue_explicit_tone"
                )
            }
            return Decision(
                strategy: .basic,
                spokenGraphemes: spokenCount,
                maxPreviousContextGraphemes: 0,
                maxTotalUserGraphemes: 0,
                toneCue: nil,
                reason: "short_text_default_basic"
            )
        }

        // Tier 2: 11..30 graphemes — prefer lightweight tone cue for explicit dialogue, tiny context for expressive dialogue,
        // basic synthesis for ordinary narration or plain dialogue.
        if spokenCount <= 30 {
            if isDialogue, let toneCue = explicitToneCue {
                return Decision(
                    strategy: .lightweightCue,
                    spokenGraphemes: spokenCount,
                    maxPreviousContextGraphemes: 0,
                    maxTotalUserGraphemes: tier.maxTotalUserGraphemes,
                    toneCue: toneCue,
                    reason: "medium_short_dialogue_explicit_tone"
                )
            }
            if isDialogue, hasEmotionalSignal, !context.previousContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return Decision(
                    strategy: .contextual,
                    spokenGraphemes: spokenCount,
                    maxPreviousContextGraphemes: tier.maxPreviousContextGraphemes,
                    maxTotalUserGraphemes: tier.maxTotalUserGraphemes,
                    toneCue: nil,
                    reason: "medium_short_dialogue_emotional_context"
                )
            }
            return Decision(
                strategy: .basic,
                spokenGraphemes: spokenCount,
                maxPreviousContextGraphemes: 0,
                maxTotalUserGraphemes: 0,
                toneCue: nil,
                reason: "medium_short_plain_basic"
            )
        }

        // Tiers 3..5: 31+ graphemes — ordinary descriptive narration defaults to pure continuous synthesis (.basic);
        // character monologues and psychologically/emotionally marked passages receive budgeted contextual direction.
        if isDialogue {
            return Decision(
                strategy: .contextual,
                spokenGraphemes: spokenCount,
                maxPreviousContextGraphemes: tier.maxPreviousContextGraphemes,
                maxTotalUserGraphemes: tier.maxTotalUserGraphemes,
                toneCue: explicitToneCue,
                reason: "dialogue_monologue_contextual"
            )
        }

        if hasEmotionalSignal {
            return Decision(
                strategy: .contextual,
                spokenGraphemes: spokenCount,
                maxPreviousContextGraphemes: tier.maxPreviousContextGraphemes,
                maxTotalUserGraphemes: tier.maxTotalUserGraphemes,
                toneCue: explicitToneCue,
                reason: "emotional_narration_contextual"
            )
        }

        return Decision(
            strategy: .basic,
            spokenGraphemes: spokenCount,
            maxPreviousContextGraphemes: 0,
            maxTotalUserGraphemes: 0,
            toneCue: nil,
            reason: "ordinary_narration_continuous_basic"
        )
    }

    // MARK: - Deterministic Signal Detectors

    static func looksLikeSystemOrNumericProse(_ text: String) -> Bool {
        if systemOrMetaPrefixes.contains(where: { text.contains($0) }) {
            return true
        }
        if text.contains("HP(") || text.contains("MP(") || text.contains("LV.") || text.contains("EXP") {
            return true
        }
        let nonWhitespace = text.filter { !$0.isWhitespace && !$0.isNewline }
        guard nonWhitespace.count >= 4 else { return false }
        let numericOrSymbolCount = nonWhitespace.filter { ch in
            ch.isNumber || "/%+=-*<>[]()".contains(ch)
        }.count
        return Double(numericOrSymbolCount) / Double(nonWhitespace.count) >= 0.35
    }

    static func looksLikeDialogue(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, let last = trimmed.last else { return false }
        return "“「『\"".contains(first) || "”」』\"".contains(last)
    }

    /// Resolves a concise explicit tone cue from immediate post-dialogue delivery or immediate preceding lead-in.
    static func resolveToneCue(context: SpeechDirectorContext) -> String? {
        if let delivery = context.delivery?.trimmingCharacters(in: .whitespacesAndNewlines),
           !delivery.isEmpty {
            return delivery
        }
        // Check immediate trailing clause of previousContext (e.g. "林凡冷笑着说道：" right before a quote).
        let prev = context.previousContext.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prev.isEmpty else { return nil }
        let trailing = String(prev.suffix(24))
        let lastSegment = trailing.split(whereSeparator: { "。！？!?\n".contains($0) }).last.map(String.init) ?? trailing
        let cleaned = lastSegment.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:")))
        guard (3...20).contains(cleaned.count) else { return nil }
        let hasSpeechVerb = leadingAttributionVerbs.contains(where: { cleaned.contains($0) })
        let hasManner = emotionalOrPsychologicalMarkers.contains(where: { cleaned.contains($0) })
        guard hasSpeechVerb && hasManner else { return nil }
        return cleaned
    }

    static func hasEmotionalOrPsychologicalSignal(text: String, context: SpeechDirectorContext) -> Bool {
        if emotionalOrPsychologicalMarkers.contains(where: { text.contains($0) }) {
            return true
        }
        if let guidance = context.guidance, !guidance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        // Check only the immediately preceding sentence in previousContext so distant scenes don't over-trigger.
        let prev = context.previousContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prev.isEmpty {
            let immediatePrev = prev.split(whereSeparator: { "。！？!?\n".contains($0) }).last.map(String.init) ?? prev
            if emotionalOrPsychologicalMarkers.contains(where: { immediatePrev.contains($0) }) {
                return true
            }
        }
        return false
    }

    /// Strips parenthetical traits (e.g. `林凡（男，青年）` -> `林凡`) for compact short-line prompts
    /// because voice identity is already bound per role.
    static func conciseCharacterName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let openParen = trimmed.firstIndex(where: { $0 == "（" || $0 == "(" }) {
            let prefix = String(trimmed[..<openParen]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty { return prefix }
        }
        return trimmed.isEmpty ? "旁白" : trimmed
    }
}
