import CryptoKit
import Foundation

/// Feature flags controlling PR 1/PR 2.2 (adaptive director context) and PR 2 (continuous synthesis).
/// Continuous synthesis (PR 2) defaults to enabled for multi-role playback on capable providers;
/// adaptive director context and bracket sanitization default to disabled until opted in via Settings.
enum SpeechDirectorFeatureFlag {
    static let defaultsKey = "com.mtsk.speech.director.context.enabled.v1"
    static let singleVoiceDefaultsKey = "com.mtsk.speech.director.context.single_voice.v1"
    static let continuousSynthesisDefaultsKey = "com.mtsk.speech.director.continuous_synthesis.enabled.v1"
    static let sanitizeBracketsDefaultsKey = "com.mtsk.speech.director.sanitize_brackets.enabled.v1"
    static let adaptiveDirectorDefaultsKey = "com.mtsk.speech.director.adaptive.enabled.v1"
    static let environmentKey = "MTSK_SPEECH_DIRECTOR_CONTEXT"
    static let singleVoiceEnvironmentKey = "MTSK_SPEECH_DIRECTOR_SINGLE_VOICE"
    static let continuousSynthesisEnvironmentKey = "MTSK_SPEECH_CONTINUOUS_SYNTHESIS"
    static let sanitizeBracketsEnvironmentKey = "MTSK_SPEECH_SANITIZE_BRACKETS"
    static let adaptiveDirectorEnvironmentKey = "MTSK_SPEECH_ADAPTIVE_DIRECTOR"

    struct Configuration: Equatable, Sendable {
        /// PR 1: Attach local director context to segments for context-capable providers.
        var isEnabled: Bool
        /// Architecture supports single-voice mode, but PR 1/PR 2 default this to `false`.
        var allowSingleVoice: Bool
        /// PR 2: Merge adjacent same-role, same-profile sentences into continuous synthesis segments
        /// while preserving per-sentence `SpeechCue` items for highlighting and seeking.
        var enableContinuousSynthesis: Bool
        /// PR 2.1: Opt-in MiMo audio-tag bracket (`（）`/`()`/`[]`) sanitization on the wire payload.
        /// Defaults to `false` so standard mode stays 100% compatible with legacy request & cache semantics.
        var sanitizeMiMoAudioTagBrackets: Bool
        /// PR 2.2: Use adaptive on-demand director policy (basic / lightweight cue / budgeted context)
        /// instead of always injecting full context on every line.
        var useAdaptiveDirector: Bool

        init(
            isEnabled: Bool = false,
            allowSingleVoice: Bool = false,
            enableContinuousSynthesis: Bool = false,
            sanitizeMiMoAudioTagBrackets: Bool = false,
            useAdaptiveDirector: Bool = false
        ) {
            self.isEnabled = isEnabled
            self.allowSingleVoice = allowSingleVoice
            self.enableContinuousSynthesis = enableContinuousSynthesis
            self.sanitizeMiMoAudioTagBrackets = sanitizeMiMoAudioTagBrackets
            self.useAdaptiveDirector = useAdaptiveDirector
        }

        static let disabled = Configuration(
            isEnabled: false,
            allowSingleVoice: false,
            enableContinuousSynthesis: false,
            sanitizeMiMoAudioTagBrackets: false,
            useAdaptiveDirector: false
        )
        static let multiRoleExperiment = Configuration(
            isEnabled: true,
            allowSingleVoice: false,
            enableContinuousSynthesis: false,
            sanitizeMiMoAudioTagBrackets: false,
            useAdaptiveDirector: false
        )
        static let continuousOnlyExperiment = Configuration(
            isEnabled: false,
            allowSingleVoice: false,
            enableContinuousSynthesis: true,
            sanitizeMiMoAudioTagBrackets: false,
            useAdaptiveDirector: false
        )
        static let fullMultiRoleExperiment = Configuration(
            isEnabled: true,
            allowSingleVoice: false,
            enableContinuousSynthesis: true,
            sanitizeMiMoAudioTagBrackets: true,
            useAdaptiveDirector: false
        )
        /// PR 2.2 recommended configuration: continuous synthesis + adaptive on-demand director
        /// (bracket sanitization kept independent and off by default).
        static let adaptiveContinuousExperiment = Configuration(
            isEnabled: true,
            allowSingleVoice: false,
            enableContinuousSynthesis: true,
            sanitizeMiMoAudioTagBrackets: false,
            useAdaptiveDirector: true
        )
    }

    static func current(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Configuration {
        let enabled = parsedBool(environment[environmentKey]) ?? defaults.bool(forKey: defaultsKey)
        let allowSingleVoice = parsedBool(environment[singleVoiceEnvironmentKey]) ?? defaults.bool(forKey: singleVoiceDefaultsKey)
        let continuous: Bool
        if let envContinuous = parsedBool(environment[continuousSynthesisEnvironmentKey]) {
            continuous = envContinuous
        } else if defaults.object(forKey: continuousSynthesisDefaultsKey) != nil {
            continuous = defaults.bool(forKey: continuousSynthesisDefaultsKey)
        } else {
            continuous = true
        }
        let sanitizeBrackets = parsedBool(environment[sanitizeBracketsEnvironmentKey])
            ?? defaults.bool(forKey: sanitizeBracketsDefaultsKey)
        let adaptive = parsedBool(environment[adaptiveDirectorEnvironmentKey])
            ?? defaults.bool(forKey: adaptiveDirectorDefaultsKey)
        return Configuration(
            isEnabled: enabled,
            allowSingleVoice: allowSingleVoice,
            enableContinuousSynthesis: continuous,
            sanitizeMiMoAudioTagBrackets: sanitizeBrackets,
            useAdaptiveDirector: adaptive
        )
    }

    static func setContinuousSynthesisEnabled(
        _ enabled: Bool,
        in defaults: UserDefaults = .standard
    ) {
        defaults.set(enabled, forKey: continuousSynthesisDefaultsKey)
    }

    static func setAdaptiveDirectorEnabled(
        _ enabled: Bool,
        in defaults: UserDefaults = .standard
    ) {
        defaults.set(enabled, forKey: defaultsKey)
        defaults.set(enabled, forKey: adaptiveDirectorDefaultsKey)
    }

    static func setEnabled(
        _ enabled: Bool,
        allowSingleVoice: Bool = false,
        enableContinuousSynthesis: Bool = false,
        sanitizeMiMoAudioTagBrackets: Bool = false,
        useAdaptiveDirector: Bool = false,
        in defaults: UserDefaults = .standard
    ) {
        defaults.set(enabled, forKey: defaultsKey)
        defaults.set(allowSingleVoice, forKey: singleVoiceDefaultsKey)
        defaults.set(enableContinuousSynthesis, forKey: continuousSynthesisDefaultsKey)
        defaults.set(sanitizeMiMoAudioTagBrackets, forKey: sanitizeBracketsDefaultsKey)
        defaults.set(useAdaptiveDirector, forKey: adaptiveDirectorDefaultsKey)
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
        defaults.removeObject(forKey: singleVoiceDefaultsKey)
        defaults.removeObject(forKey: continuousSynthesisDefaultsKey)
        defaults.removeObject(forKey: sanitizeBracketsDefaultsKey)
        defaults.removeObject(forKey: adaptiveDirectorDefaultsKey)
    }

    private static func parsedBool(_ raw: String?) -> Bool? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "on":
            return true
        case "0", "false", "no", "off":
            return false
        default:
            return nil
        }
    }
}

/// Structured contextual metadata attached to a `SpeechSegment` for context-aware TTS providers.
/// PR 1 populates character and local sentence-bounded surrounding prose without any extra LLM call;
/// optional scene/emotion fields are reserved for later phases.
struct SpeechDirectorContext: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int = SpeechDirectorContext.currentVersion
    var sceneID: String? = nil
    var character: String
    var isDialogue: Bool
    var scene: String? = nil
    var previousContext: String
    var nextContext: String
    var previousEmotion: String? = nil
    var currentEmotion: String? = nil
    var intensity: Double? = nil
    var delivery: String? = nil
    var guidance: String? = nil
    /// When `true`, provider rendering runs through `SpeechAdaptiveDirectorPolicy` (PR 2.2 on-demand mode).
    var useAdaptivePolicy: Bool = false

    init(
        version: Int = SpeechDirectorContext.currentVersion,
        sceneID: String? = nil,
        character: String,
        isDialogue: Bool = false,
        scene: String? = nil,
        previousContext: String = "",
        nextContext: String = "",
        previousEmotion: String? = nil,
        currentEmotion: String? = nil,
        intensity: Double? = nil,
        delivery: String? = nil,
        guidance: String? = nil,
        useAdaptivePolicy: Bool = false
    ) {
        self.version = version
        self.sceneID = sceneID
        self.character = character
        self.isDialogue = isDialogue
        self.scene = scene
        self.previousContext = previousContext
        self.nextContext = nextContext
        self.previousEmotion = previousEmotion
        self.currentEmotion = currentEmotion
        self.intensity = intensity
        self.delivery = delivery
        self.guidance = guidance
        self.useAdaptivePolicy = useAdaptivePolicy
    }
}

/// Immutable final director instruction rendered by a provider.
/// Both the wire payload and the audio cache key derive from this exact value so they can never drift.
struct SpeechResolvedDirectorInstruction: Codable, Equatable, Sendable {
    let version: Int
    let instruction: String
    let fingerprint: String

    init(version: Int = SpeechDirectorContext.currentVersion, instruction: String) {
        self.version = version
        self.instruction = instruction
        self.fingerprint = Self.sha256Hex(instruction)
    }

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Renders a `SpeechDirectorContext` into the restrained novel-narration instruction sent to MiMo V2.5 TTS.
/// Uses MiMo V2.5's concise `角色 / 前文 / 语气(可选) / 指导` format and deliberately omits raw `nextContext`
/// so future plot twists cannot leak into current-line emotion and long meta-rules cannot echo into audio.
enum SpeechMiMoDirectorPromptRenderer {
    static let templateVersion = 3
    static let adaptiveTemplateVersion = 4
    static let maxCharacterGraphemes = 80
    static let maxPreviousContextGraphemes = 240
    static let maxDeliveryGraphemes = 32
    static let maxGuidanceGraphemes = 200
    static let defaultDeliveryGuidance = "自然演播小说，声线稳定、语速正常流畅、情绪克制贴合当下语境。"
    static let compactAdaptiveGuidance = "自然演播，语速正常、情绪克制贴合语境。"

    private static let spoofedHeaders = [
        "【当前角色】",
        "【前文语境】",
        "【后文语境】",
        "【朗读指导】",
        "【补充指导】"
    ]

    private static let spoofedFieldPrefixes = ["角色：", "前文：", "场景：", "语气：", "指导："]

    /// PR 2.2 adaptive renderer: uses `SpeechAdaptiveDirectorPolicy` to return `nil` for basic segments,
    /// an ultra-short tone cue for short emotional dialogue, or a length-budgeted contextual prompt
    /// whose total `user` message length is strictly bounded by `decision.maxTotalUserGraphemes`.
    static func renderAdaptive(
        _ context: SpeechDirectorContext,
        text: String,
        policy: SpeechAdaptiveDirectorPolicy = .default
    ) -> SpeechResolvedDirectorInstruction? {
        let decision = policy.decide(text: text, context: context)
        switch decision.strategy {
        case .basic:
            return nil

        case .lightweightCue:
            let shortName = clampPrefix(
                sanitizeBlock(SpeechAdaptiveDirectorPolicy.conciseCharacterName(context.character), neutralizeHeaders: true),
                maxGraphemes: 12
            )
            let namePart = shortName.isEmpty ? "角色" : shortName
            let rawCue = decision.toneCue ?? context.delivery ?? context.guidance ?? ""
            let sanitizedCue = sanitizeBlock(rawCue, neutralizeHeaders: true)
                .trimmingCharacters(in: CharacterSet(charactersIn: "。"))
            guard !sanitizedCue.isEmpty else { return nil }

            let header = "角色：\(namePart)\n指导："
            let availableForCue = max(decision.maxTotalUserGraphemes - header.count - 1, 2)
            let clampedCue = clampPrefix(sanitizedCue, maxGraphemes: availableForCue)
            guard !clampedCue.isEmpty else { return nil }
            let instruction = "\(header)\(clampedCue)。"
            return SpeechResolvedDirectorInstruction(
                version: max(context.version, adaptiveTemplateVersion),
                instruction: instruction
            )

        case .contextual:
            let shortName = clampPrefix(
                sanitizeBlock(SpeechAdaptiveDirectorPolicy.conciseCharacterName(context.character), neutralizeHeaders: true),
                maxGraphemes: 16
            )
            let roleLine = "角色：\(shortName.isEmpty ? "小说旁白" : shortName)"

            let optionalCueLine: String?
            if let rawCue = decision.toneCue ?? context.delivery {
                let safeCue = clampPrefix(sanitizeBlock(rawCue, neutralizeHeaders: true), maxGraphemes: 18)
                optionalCueLine = safeCue.isEmpty ? nil : "语气：\(safeCue)"
            } else {
                optionalCueLine = nil
            }

            var guidanceText = compactAdaptiveGuidance
            if let rawGuidance = context.guidance {
                let safeGuidance = clampPrefix(sanitizeBlock(rawGuidance, neutralizeHeaders: true), maxGraphemes: 40)
                if !safeGuidance.isEmpty {
                    guidanceText = safeGuidance
                }
            }
            let guidanceLine = "指导：\(guidanceText)"

            var fixedLines = [roleLine]
            if let optionalCueLine { fixedLines.append(optionalCueLine) }
            fixedLines.append(guidanceLine)
            let fixedOverhead = fixedLines.joined(separator: "\n").count

            let remainingForPrevBlock = decision.maxTotalUserGraphemes - fixedOverhead - 4 // "\n前文："
            let effectivePrevCap = min(decision.maxPreviousContextGraphemes, max(remainingForPrevBlock, 0))
            let safePrevious: String
            if effectivePrevCap >= 8 {
                safePrevious = clampSuffix(
                    sanitizeBlock(context.previousContext, neutralizeHeaders: true),
                    maxGraphemes: effectivePrevCap
                )
            } else {
                safePrevious = ""
            }

            var lines = [roleLine]
            if !safePrevious.isEmpty {
                lines.append("前文：\(safePrevious)")
            }
            if let optionalCueLine {
                lines.append(optionalCueLine)
            }
            lines.append(guidanceLine)

            let instruction = clampPrefix(
                lines.joined(separator: "\n"),
                maxGraphemes: decision.maxTotalUserGraphemes
            )
            return SpeechResolvedDirectorInstruction(
                version: max(context.version, adaptiveTemplateVersion),
                instruction: instruction
            )
        }
    }

    static func render(_ context: SpeechDirectorContext) -> SpeechResolvedDirectorInstruction {
        let safeCharacter = clampPrefix(
            sanitizeBlock(context.character, neutralizeHeaders: true),
            maxGraphemes: maxCharacterGraphemes
        )
        let characterLine = safeCharacter.isEmpty ? "小说旁白" : safeCharacter

        let safePrevious = clampSuffix(
            sanitizeBlock(context.previousContext, neutralizeHeaders: true),
            maxGraphemes: maxPreviousContextGraphemes
        )

        var lines: [String] = ["角色：\(characterLine)"]
        if !safePrevious.isEmpty {
            lines.append("前文：\(safePrevious)")
        }

        if let rawDelivery = context.delivery {
            let safeDelivery = clampPrefix(
                sanitizeBlock(rawDelivery, neutralizeHeaders: true),
                maxGraphemes: maxDeliveryGraphemes
            )
            if !safeDelivery.isEmpty {
                lines.append("语气：\(safeDelivery)")
            }
        }

        var guidance = defaultDeliveryGuidance
        if let rawGuidance = context.guidance {
            let safeGuidance = clampPrefix(
                sanitizeBlock(rawGuidance, neutralizeHeaders: true),
                maxGraphemes: maxGuidanceGraphemes
            )
            if !safeGuidance.isEmpty {
                guidance += safeGuidance
            }
        }
        lines.append("指导：\(guidance)")

        let instruction = lines.joined(separator: "\n")
        return SpeechResolvedDirectorInstruction(
            version: max(context.version, templateVersion),
            instruction: instruction
        )
    }

    private static func sanitizeBlock(_ raw: String, neutralizeHeaders: Bool) -> String {
        var text = raw
            .replacingOccurrences(of: "\u{fffc}", with: " ")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Strip ASCII / Unicode control characters except newline and tab.
        let filteredScalars = text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            return !CharacterSet.controlCharacters.contains(scalar)
        }
        text = String(String.UnicodeScalarView(filteredScalars))

        if neutralizeHeaders {
            for header in spoofedHeaders {
                let neutralized = header
                    .replacingOccurrences(of: "【", with: "[")
                    .replacingOccurrences(of: "】", with: "]")
                text = text.replacingOccurrences(of: header, with: neutralized)
            }
            let neutralizedLines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
                let lineString = String(line)
                for prefix in spoofedFieldPrefixes where lineString.hasPrefix(prefix) {
                    return lineString.replacingOccurrences(of: "：", with: " ", range: lineString.range(of: "："))
                }
                return lineString
            }
            text = neutralizedLines.joined(separator: "\n")
        }

        // Collapse excessive blank lines while preserving paragraph breaks.
        while text.contains("\n\n\n") {
            text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clampPrefix(_ text: String, maxGraphemes: Int) -> String {
        guard maxGraphemes > 0 else { return "" }
        let ns = text as NSString
        var endUTF16 = 0
        var count = 0
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byComposedCharacterSequences) { _, range, _, stop in
            if count >= maxGraphemes {
                stop.pointee = true
                return
            }
            endUTF16 = NSMaxRange(range)
            count += 1
        }
        if endUTF16 >= ns.length { return text }
        return ns.substring(with: NSRange(location: 0, length: endUTF16)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clampSuffix(_ text: String, maxGraphemes: Int) -> String {
        guard maxGraphemes > 0 else { return "" }
        let ns = text as NSString
        var ranges: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byComposedCharacterSequences) { _, range, _, _ in
            ranges.append(range)
        }
        guard ranges.count > maxGraphemes else { return text }
        let startLocation = ranges[ranges.count - maxGraphemes].location
        return ns.substring(with: NSRange(location: startLocation, length: ns.length - startLocation))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Builds deterministic, sentence-boundary-first local context windows from the current chapter.
/// Preserves UTF-16 safety (never splits surrogate pairs or composed character sequences)
/// and never modifies `segment.sourceUTF16Range`, `segment.text`, or `segment.cues`.
enum SpeechLocalContextBuilder {
    struct WindowPolicy: Equatable, Sendable {
        var previousTargetMin: Int = 120
        var previousTargetMax: Int = 180
        var previousHardMax: Int = 240
        var nextTargetMin: Int = 80
        var nextTargetMax: Int = 120
        var nextHardMax: Int = 200
    }

    private static let sentencePunctuation: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "…"]
    private static let closingQuotes: Set<Character> = ["”", "’", "\"", "'", "」", "』", "）", ")", "】"]
    private static let clausePunctuation: Set<Character> = ["，", ",", "、", "：", ":", "—"]

    static func shouldAttachContext(
        roleConfiguration: SpeechRoleConfiguration,
        allowsMultipleRoles: Bool,
        featureFlag: SpeechDirectorFeatureFlag.Configuration
    ) -> Bool {
        guard featureFlag.isEnabled else { return false }
        let isMultiRole = allowsMultipleRoles && roleConfiguration.listeningMode != .single
        return isMultiRole || featureFlag.allowSingleVoice
    }

    static func attachLocalContexts(
        to segments: [SpeechSegment],
        chapterText: String,
        roleConfiguration: SpeechRoleConfiguration,
        allowsMultipleRoles: Bool,
        featureFlag: SpeechDirectorFeatureFlag.Configuration,
        policy: WindowPolicy = WindowPolicy()
    ) -> [SpeechSegment] {
        guard shouldAttachContext(
            roleConfiguration: roleConfiguration,
            allowsMultipleRoles: allowsMultipleRoles,
            featureFlag: featureFlag
        ) else {
            return segments
        }
        let nsText = chapterText as NSString
        guard nsText.length > 0 else { return segments }
        let roleLookup = Dictionary(uniqueKeysWithValues: roleConfiguration.roles.map { ($0.id, $0) })

        return segments.map { segment in
            var enriched = segment
            var ctx = makeContext(
                for: segment,
                nsText: nsText,
                roleLookup: roleLookup,
                policy: policy
            )
            ctx.useAdaptivePolicy = featureFlag.useAdaptiveDirector
            enriched.directorContext = ctx
            return enriched
        }
    }

    static func makeContext(
        for segment: SpeechSegment,
        in chapterText: String,
        roleConfiguration: SpeechRoleConfiguration,
        policy: WindowPolicy = WindowPolicy()
    ) -> SpeechDirectorContext {
        let roleLookup = Dictionary(uniqueKeysWithValues: roleConfiguration.roles.map { ($0.id, $0) })
        return makeContext(
            for: segment,
            nsText: chapterText as NSString,
            roleLookup: roleLookup,
            policy: policy
        )
    }

    private static func makeContext(
        for segment: SpeechSegment,
        nsText: NSString,
        roleLookup: [UUID: SpeechRole],
        policy: WindowPolicy
    ) -> SpeechDirectorContext {
        let safeRange = clampedComposedRange(segment.sourceUTF16Range, in: nsText)
        let role = segment.roleID.flatMap { roleLookup[$0] }
        let character = formattedCharacterLabel(for: role)
        let previous = extractPreviousContext(in: nsText, beforeUTF16Location: safeRange.location, policy: policy)
        let next = extractNextContext(in: nsText, afterUTF16Location: NSMaxRange(safeRange), policy: policy)
        let looksLikeDialogue = role != nil || segmentLooksLikeDialogue(segment.text)
        let immediateDelivery = extractImmediateDeliveryCue(from: next, isDialogue: looksLikeDialogue)

        return SpeechDirectorContext(
            character: character,
            isDialogue: role != nil,
            previousContext: previous,
            nextContext: next,
            delivery: immediateDelivery
        )
    }

    private static let dialogueClosingQuotes: Set<Character> = ["”", "」", "』", "\""]
    private static let speechAttributionVerbs: [String] = [
        "说道", "说着", "地说", "回答", "回道", "问道", "问着", "反问", "追问",
        "喊道", "低吼", "怒吼", "吼道", "叹道", "轻叹", "低语", "喃喃", "开口",
        "补充道", "补充说", "冷笑道", "苦笑道", "笑道", "笑着说", "笑问", "答道", "道。"
    ]
    private static let deliveryMannerMarkers: [String] = [
        "冷笑", "苦笑", "微笑", "轻笑", "嗤笑", "狞笑", "大笑", "嘲讽", "讽刺", "阴阳怪气",
        "压低声音", "低声", "轻声", "小声", "沙哑", "颤抖", "哽咽", "平静", "淡淡", "冷冷",
        "咬牙", "急促", "焦急", "惊呼", "漫不经心", "意味深长", "面无表情", "不屑", "严肃",
        "郑重", "温柔", "无奈", "疲惫", "虚弱", "沉声", "喝道", "低吼", "怒吼", "冷声"
    ]

    private static func segmentLooksLikeDialogue(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        return dialogueClosingQuotes.contains(last)
    }

    /// Extracts an explicit immediate post-dialogue speaking-manner cue (e.g. `他冷笑着说道`)
    /// without ever leaking subsequent plot twists or unrelated narrative events (e.g. `推开房门，他才发现师父已经死了`).
    static func extractImmediateDeliveryCue(from nextContext: String, isDialogue: Bool) -> String? {
        guard isDialogue else { return nil }
        let trimmed = nextContext.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // If next text immediately opens another dialogue quote, it is another line, not a speech tag.
        if let first = trimmed.first, "“「『\"".contains(first) { return nil }

        // Take only the first sentence/line (up to sentence-ending punctuation or newline).
        let stopSet: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "\n", "\r"]
        var firstSentence = ""
        for ch in trimmed {
            if stopSet.contains(ch) {
                if ch == "。" { firstSentence.append(ch) }
                break
            }
            firstSentence.append(ch)
            if firstSentence.count > 26 { return nil }
        }
        let candidate = firstSentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...24).contains(candidate.count) else { return nil }
        guard speechAttributionVerbs.contains(where: { candidate.contains($0) })
            || candidate.hasSuffix("道。")
            || candidate.hasSuffix("道") else {
            return nil
        }
        guard deliveryMannerMarkers.contains(where: { candidate.contains($0) }) else {
            return nil
        }
        return candidate.trimmingCharacters(in: CharacterSet(charactersIn: "。"))
    }

    private static func formattedCharacterLabel(for role: SpeechRole?) -> String {
        guard let role else { return "旁白" }
        var traitParts: [String] = []
        if let gender = role.traits?.gender {
            switch gender {
            case .male: traitParts.append("男")
            case .female: traitParts.append("女")
            case .unknown: break
            }
        }
        if let age = role.traits?.age {
            switch age {
            case .child: traitParts.append("儿童")
            case .young: traitParts.append("青年")
            case .adult: traitParts.append("成年")
            case .elder: traitParts.append("年长")
            case .unknown: break
            }
        }
        if traitParts.isEmpty {
            return role.name
        }
        return "\(role.name)（\(traitParts.joined(separator: "，"))）"
    }

    static func extractPreviousContext(
        in nsText: NSString,
        beforeUTF16Location rawLocation: Int,
        policy: WindowPolicy = WindowPolicy()
    ) -> String {
        let location = min(max(rawLocation, 0), nsText.length)
        guard location > 0, policy.previousHardMax > 0 else { return "" }

        // Bounded local slice: 4 UTF-16 units per grapheme generously covers surrogate pairs / ZWJ emoji.
        let sliceUTF16Budget = max(policy.previousHardMax * 4, 800)
        let rawStart = max(0, location - sliceUTF16Budget)
        let alignedStart = rawStart > 0
            ? nsText.rangeOfComposedCharacterSequence(at: rawStart).location
            : 0
        let sliceRange = NSRange(location: alignedStart, length: location - alignedStart)
        let graphemes = enumerateGraphemes(in: nsText, range: sliceRange)
        guard !graphemes.isEmpty else { return "" }

        var sentences = splitIntoSentences(graphemes: graphemes)
        // If we started in the middle of the chapter (rawStart > 0), the very first sentence fragment
        // in the slice may be truncated at the left edge; drop it when we have subsequent complete sentences.
        if alignedStart > 0, sentences.count > 1 {
            sentences.removeFirst()
        }
        guard !sentences.isEmpty else { return "" }

        var chosenStartIndex = sentences.count
        var accumulatedGraphemes = 0

        for idx in stride(from: sentences.count - 1, through: 0, by: -1) {
            let chunk = sentences[idx]
            let chunkLen = chunk.graphemeCount
            let separatorCost = chosenStartIndex < sentences.count ? 1 : 0
            let candidateTotal = accumulatedGraphemes + chunkLen + separatorCost

            if chosenStartIndex == sentences.count {
                // Always try to take the immediately preceding sentence whole if within hardMax.
                if chunkLen <= policy.previousHardMax {
                    chosenStartIndex = idx
                    accumulatedGraphemes = chunkLen
                } else {
                    // Single preceding sentence exceeds hardMax: trim its tail on a clause/grapheme boundary.
                    return trimmedTail(of: chunk.graphemes, in: nsText, maxGraphemes: policy.previousHardMax)
                }
            } else {
                if candidateTotal > policy.previousHardMax {
                    break
                }
                let belowMin = accumulatedGraphemes < policy.previousTargetMin
                let withinTarget = candidateTotal <= policy.previousTargetMax
                if belowMin || withinTarget {
                    chosenStartIndex = idx
                    accumulatedGraphemes = candidateTotal
                } else {
                    break
                }
            }
        }

        guard chosenStartIndex < sentences.count else { return "" }
        let startUTF16 = sentences[chosenStartIndex].utf16Range.location
        let endUTF16 = NSMaxRange(sentences[sentences.count - 1].utf16Range)
        return nsText.substring(with: NSRange(location: startUTF16, length: endUTF16 - startUTF16))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extractNextContext(
        in nsText: NSString,
        afterUTF16Location rawLocation: Int,
        policy: WindowPolicy = WindowPolicy()
    ) -> String {
        let location = min(max(rawLocation, 0), nsText.length)
        guard location < nsText.length, policy.nextHardMax > 0 else { return "" }

        let sliceUTF16Budget = max(policy.nextHardMax * 4, 400)
        let rawEnd = min(nsText.length, location + sliceUTF16Budget)
        let alignedEnd: Int
        if rawEnd < nsText.length {
            let seq = nsText.rangeOfComposedCharacterSequence(at: max(location, rawEnd - 1))
            alignedEnd = min(NSMaxRange(seq), nsText.length)
        } else {
            alignedEnd = nsText.length
        }
        guard alignedEnd > location else { return "" }

        let sliceRange = NSRange(location: location, length: alignedEnd - location)
        let graphemes = enumerateGraphemes(in: nsText, range: sliceRange)
        guard !graphemes.isEmpty else { return "" }

        var sentences = splitIntoSentences(graphemes: graphemes)
        // If slice ended before chapter end, the trailing fragment may be cut mid-sentence;
        // drop it when we already have earlier complete sentences.
        if alignedEnd < nsText.length, sentences.count > 1 {
            sentences.removeLast()
        }
        guard !sentences.isEmpty else { return "" }

        var chosenEndIndex = -1
        var accumulatedGraphemes = 0

        for idx in sentences.indices {
            let chunk = sentences[idx]
            let chunkLen = chunk.graphemeCount
            let separatorCost = chosenEndIndex >= 0 ? 1 : 0
            let candidateTotal = accumulatedGraphemes + chunkLen + separatorCost

            if chosenEndIndex < 0 {
                if chunkLen <= policy.nextHardMax {
                    chosenEndIndex = idx
                    accumulatedGraphemes = chunkLen
                } else {
                    return trimmedHead(of: chunk.graphemes, in: nsText, maxGraphemes: policy.nextHardMax)
                }
            } else {
                if candidateTotal > policy.nextHardMax {
                    break
                }
                let belowMin = accumulatedGraphemes < policy.nextTargetMin
                let withinTarget = candidateTotal <= policy.nextTargetMax
                if belowMin || withinTarget {
                    chosenEndIndex = idx
                    accumulatedGraphemes = candidateTotal
                } else {
                    break
                }
            }
        }

        guard chosenEndIndex >= 0 else { return "" }
        let startUTF16 = sentences[0].utf16Range.location
        let endUTF16 = NSMaxRange(sentences[chosenEndIndex].utf16Range)
        return nsText.substring(with: NSRange(location: startUTF16, length: endUTF16 - startUTF16))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Sentence & Grapheme Helpers

    private struct GraphemeUnit {
        let string: String
        let range: NSRange
    }

    private struct SentenceChunk {
        let graphemes: [GraphemeUnit]
        let utf16Range: NSRange
        var graphemeCount: Int { graphemes.count }
    }

    private static func clampedComposedRange(_ range: NSRange, in nsText: NSString) -> NSRange {
        guard nsText.length > 0 else { return NSRange(location: 0, length: 0) }
        let loc = min(max(range.location, 0), nsText.length)
        let end = min(max(loc + max(range.length, 0), loc), nsText.length)
        let clamped = NSRange(location: loc, length: end - loc)
        guard clamped.length > 0 else {
            if loc < nsText.length {
                return NSRange(location: nsText.rangeOfComposedCharacterSequence(at: loc).location, length: 0)
            }
            return clamped
        }
        return nsText.rangeOfComposedCharacterSequences(for: clamped)
    }

    private static func enumerateGraphemes(in nsText: NSString, range: NSRange) -> [GraphemeUnit] {
        guard range.length > 0 else { return [] }
        var out: [GraphemeUnit] = []
        nsText.enumerateSubstrings(in: range, options: .byComposedCharacterSequences) { substr, substrRange, _, _ in
            guard let substr else { return }
            out.append(GraphemeUnit(string: substr, range: substrRange))
        }
        return out
    }

    private static func isTrimmable(_ unit: GraphemeUnit) -> Bool {
        guard let first = unit.string.first else { return true }
        return first.isWhitespace || first.isNewline
    }

    private static func splitIntoSentences(graphemes: [GraphemeUnit]) -> [SentenceChunk] {
        guard !graphemes.isEmpty else { return [] }
        var rawRanges: [Range<Int>] = []
        var chunkStart = 0
        var i = 0

        while i < graphemes.count {
            guard let char = graphemes[i].string.first, graphemes[i].string.count == 1 else {
                i += 1
                continue
            }
            let next = i + 1 < graphemes.count ? graphemes[i + 1].string.first : nil
            let endsWithPeriod = char == "." && (next == nil || next?.isWhitespace == true || next.map(closingQuotes.contains) == true)
            let isDelimiter = char.isNewline || sentencePunctuation.contains(char) || endsWithPeriod

            if isDelimiter {
                var splitEnd = i + 1
                if !char.isNewline {
                    while splitEnd < graphemes.count,
                          let trailing = graphemes[splitEnd].string.first,
                          graphemes[splitEnd].string.count == 1,
                          closingQuotes.contains(trailing) || sentencePunctuation.contains(trailing) {
                        splitEnd += 1
                    }
                }
                if splitEnd > chunkStart {
                    rawRanges.append(chunkStart..<splitEnd)
                }
                chunkStart = splitEnd
                i = splitEnd
            } else {
                i += 1
            }
        }
        if chunkStart < graphemes.count {
            rawRanges.append(chunkStart..<graphemes.count)
        }

        var chunks: [SentenceChunk] = []
        for range in rawRanges {
            var lo = range.lowerBound
            var hi = range.upperBound
            while lo < hi, isTrimmable(graphemes[lo]) { lo += 1 }
            while hi > lo, isTrimmable(graphemes[hi - 1]) { hi -= 1 }
            guard lo < hi else { continue }
            let slice = Array(graphemes[lo..<hi])
            let startLoc = slice[0].range.location
            let endLoc = NSMaxRange(slice[slice.count - 1].range)
            chunks.append(SentenceChunk(
                graphemes: slice,
                utf16Range: NSRange(location: startLoc, length: endLoc - startLoc)
            ))
        }
        return chunks
    }

    /// Fallback when a single preceding sentence exceeds `hardMax`: keep the tail within `maxGraphemes`,
    /// preferring to start cleanly right after a clause delimiter.
    private static func trimmedTail(of graphemes: [GraphemeUnit], in nsText: NSString, maxGraphemes: Int) -> String {
        guard !graphemes.isEmpty, maxGraphemes > 0 else { return "" }
        let floorIndex = max(0, graphemes.count - maxGraphemes)
        var startIndex = floorIndex
        let searchLimit = min(graphemes.count - 1, floorIndex + max(maxGraphemes / 3, 20))
        if floorIndex > 0, floorIndex < searchLimit {
            for idx in floorIndex..<searchLimit {
                if graphemes[idx].string.count == 1,
                   let char = graphemes[idx].string.first,
                   clausePunctuation.contains(char),
                   idx + 1 < graphemes.count {
                    startIndex = idx + 1
                    break
                }
            }
        }
        let startLoc = graphemes[startIndex].range.location
        let endLoc = NSMaxRange(graphemes[graphemes.count - 1].range)
        return nsText.substring(with: NSRange(location: startLoc, length: endLoc - startLoc))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Fallback when a single following sentence exceeds `hardMax`: keep the head within `maxGraphemes`,
    /// preferring to end cleanly at a clause delimiter.
    private static func trimmedHead(of graphemes: [GraphemeUnit], in nsText: NSString, maxGraphemes: Int) -> String {
        guard !graphemes.isEmpty, maxGraphemes > 0 else { return "" }
        let capIndex = min(graphemes.count, maxGraphemes)
        var endIndex = capIndex
        let minSearch = max(1, capIndex - max(maxGraphemes / 3, 20))
        if capIndex < graphemes.count {
            for idx in stride(from: capIndex - 1, through: minSearch, by: -1) {
                if graphemes[idx].string.count == 1,
                   let char = graphemes[idx].string.first,
                   clausePunctuation.contains(char) {
                    endIndex = idx + 1
                    break
                }
            }
        }
        let startLoc = graphemes[0].range.location
        let endLoc = NSMaxRange(graphemes[endIndex - 1].range)
        return nsText.substring(with: NSRange(location: startLoc, length: endLoc - startLoc))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
