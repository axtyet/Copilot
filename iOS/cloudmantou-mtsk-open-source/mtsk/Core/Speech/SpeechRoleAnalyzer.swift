import Foundation
import AVFoundation

enum SpeechRoleGender: String, Codable, Sendable, CaseIterable {
    case unknown, male, female
    var title: String {
        switch self {
        case .unknown: return String(localized: "性别未知")
        case .male: return String(localized: "男")
        case .female: return String(localized: "女")
        }
    }
}
enum SpeechRoleAge: String, Codable, Sendable, CaseIterable {
    case unknown, child, young, adult, elder
    var title: String {
        switch self {
        case .unknown: return String(localized: "年龄未知")
        case .child: return String(localized: "儿童")
        case .young: return String(localized: "少年 / 青年")
        case .adult: return String(localized: "成年")
        case .elder: return String(localized: "年长")
        }
    }
}
struct SpeechRoleTraits: Codable, Equatable, Sendable {
    var gender: SpeechRoleGender = .unknown
    var age: SpeechRoleAge = .unknown
    var label: String { "\(gender.title) · \(age.title)" }
}
enum SpeechRoleAnnotationOrigin: String, Codable, Sendable { case local, ai }

struct SpeechDialogue: Equatable, Sendable {
    let id: Int
    let range: NSRange
    let text: String
    var speaker: String?
    var traits = SpeechRoleTraits()
}

/// Conservative, deterministic attribution. Ambiguous pronouns and unclosed quotations stay narration.
enum SpeechRoleAnalyzer {
    private static let verbs = ["说道", "說道", "说着", "說著", "问道", "問道", "写道", "寫道",
                                "答道", "喊道", "叫道", "回答", "问", "問", "说", "說", "答", "喊", "道"]
    private static let descriptors = ["老爷爷", "老奶奶", "小男孩", "小女孩", "老太太", "老先生", "年轻男子", "年轻女子", "中年男子", "中年女子", "小姑娘", "男孩", "女孩", "少年", "少女", "老者", "老人", "老头", "老妇", "男子", "女子", "男人", "女人", "孩子", "儿童", "青年", "医生", "醫生"]
    private static let surname = "赵钱孙李周吴郑王冯陈褚卫蒋沈韩杨朱秦尤许何吕施张孔曹严华金魏陶姜戚谢邹喻柏水窦章云苏潘葛奚范彭郎鲁韦昌马苗凤花方俞任袁柳唐罗薛雷贺倪汤滕殷殷毕郝安常傅齐康伍余顾孟黄萧尹姚邵汪毛戴宋熊纪舒项董梁杜阮蓝闵季贾路江郭陆程林钟徐邱骆高夏蔡田樊胡凌霍虞万卢莫房解应丁邓洪包左石崔龚叶白易文龙段武司东方欧阳慕容上官诸葛"

    private static let quotationPairs: [UInt16: UInt16] = [0x201C: 0x201D, 0x300C: 0x300D, 0x300E: 0x300F, 0x22: 0x22]
    private static let paragraphBreaks: Set<UInt16> = [0x0A, 0x0D, 0x2029]
    private static let prefixPunctuation = CharacterSet(charactersIn: "：:,，").union(.whitespacesAndNewlines)
    private static let defaultSpeakerSubject = speakerSubject(knownNames: [])
    private static func speakerSubject(knownNames: [String]) -> NSRegularExpression? {
        let known = knownNames.map(NSRegularExpression.escapedPattern(for:))
        let person = "(?:" + (known + descriptors + ["[" + surname + "][\\p{Han}]{1,2}"]).joined(separator: "|") + ")"
        let addressee = "(?:" + person + "|我|你(?:们)?|他(?:们)?|她(?:们)?)"
        let manner = "(?:轻声|低声|大声|笑着|哭着|冷冷地|缓缓|微笑着|急忙|连忙)"
        return try? NSRegularExpression(pattern: "^(" + person + ")" + manner + "?(?:[对向]" + addressee + manner + "?)?$")
    }
    private static let leadingClause = try? NSRegularExpression(pattern: "(?:^|[。.!?！？\\n\\r，,；;：:\\s])([^。.!?！？\\n\\r，,；;：:\\s]+)$")
    private static let leadingPhrase = try? NSRegularExpression(pattern: "(?:^|[。.!?！？\\n\\r，,；;：:])([^。.!?！？\\n\\r，,；;：:]+)$")
    private static let trailingClause = try? NSRegularExpression(
        pattern: "^[，,。.!?！？\\s]*([^。.!?！？，,；;：:\\n\\r]+)[。.!?！？，,；;](?![\\t ]*[：:])"
    )

    static func dialogues(in text: String, knownNames: [String] = []) -> [SpeechDialogue] {
        let names = Set(knownNames.map(SpeechRoleConfiguration.speakerNameKey))
            .filter(SpeechRoleConfiguration.isExplicitSpeakerName)
            .sorted { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }
        let subject = names.isEmpty ? defaultSpeakerSubject : speakerSubject(knownNames: names) ?? defaultSpeakerSubject
        let acceptsSpacedNames = names.contains { $0.contains(where: \.isWhitespace) }
        let tag: (String, Bool) -> String? = { context, before in
            speakerTag(in: context, before: before, subject: subject, acceptsSpacedNames: acceptsSpacedNames)
        }
        let ns = text as NSString
        let units = Array(text.utf16)
        let scan = quotationRanges(in: units[...], text: ns, tag: tag)
        var ranges = scan.ranges
        if let unclosedStart = scan.unclosedStart {
            // An unmatched opening can hide the rest of the chapter. Only recover
            // closed quotations on a later paragraph with its own explicit lead-in.
            let tail = NSRange(location: unclosedStart, length: ns.length - unclosedStart)
            ns.enumerateSubstrings(in: tail, options: [.byParagraphs, .substringNotRequired]) { _, paragraph, _, _ in
                guard paragraph.location > unclosedStart else { return }
                let recovered = quotationRanges(in: units[paragraph.location..<NSMaxRange(paragraph)], text: ns, tag: tag).ranges
                guard let first = recovered.first,
                      tag(ns.substring(with: NSRange(location: paragraph.location,
                          length: first.location - paragraph.location)), true) != nil else { return }
                ranges.append(contentsOf: recovered)
            }
        }
        var dialogues: [SpeechDialogue] = []
        for (index, range) in ranges.enumerated() {
            // Only narration between quotations can supply a speech tag, never another character's dialogue.
            let previousEnd = index > 0 ? NSMaxRange(ranges[index - 1]) : 0
            let nextStart = index + 1 < ranges.count ? ranges[index + 1].location : ns.length
            let before = ns.substring(with: NSRange(location: previousEnd, length: range.location - previousEnd))
            let after = ns.substring(with: NSRange(location: NSMaxRange(range), length: nextStart - NSMaxRange(range)))
            var dialogue = SpeechDialogue(id: dialogues.count, range: range, text: ns.substring(with: range))
            if let name = tag(before, true) ?? tag(after, false) {
                dialogue.speaker = name
                dialogue.traits = traits(for: name, in: text)
            } else if isTitleMention(dialogue.text, after: before) {
                continue
            }
            dialogues.append(dialogue)
        }
        return dialogues
    }

    private static func isTitleMention(_ quotation: String, after narration: String) -> Bool {
        let lead = narration.suffix(12).trimmingCharacters(in: .whitespaces)
        let title = quotation.dropFirst().dropLast()
        if lead.hasSuffix("拜") { return title.hasSuffix("懺") || title.hasSuffix("忏") }
        guard ["书名为", "書名為", "题为", "題為", "翻阅", "翻閱"].contains(where: lead.hasSuffix) else { return false }
        return !title.contains { $0.isNewline || "。！？!?".contains($0) }
    }

    private static func quotationRanges(in units: ArraySlice<UInt16>, text: NSString, tag: (String, Bool) -> String?)
        -> (ranges: [NSRange], unclosedStart: Int?) {
        var stack: [UInt16] = []
        var start = units.startIndex
        var paragraphStart = units.startIndex
        var ranges: [NSRange] = []
        for index in units.indices {
            let unit = units[index]
            if paragraphBreaks.contains(unit) { paragraphStart = index + 1 }
            if unit == 0x22 {
                if isEscaped(at: index, in: units) { continue }
                // Straight quotes use the same character on both sides. A new paragraph
                // with a speaker, a colon and a complete quotation can start a new turn.
                if stack.count == 1, stack.last == unit, paragraphStart > start,
                   startsStraightQuotation(at: index, paragraphStart: paragraphStart, in: units, text: text, tag: tag) {
                    start = index
                    continue
                }
            }
            if let close = stack.last, unit == close {
                stack.removeLast()
                if stack.isEmpty {
                    ranges.append(NSRange(location: start, length: index - start + 1))
                }
            } else if let close = quotationPairs[unit] {
                if stack.isEmpty { start = index }
                stack.append(close)
            }
        }
        return (ranges, stack.isEmpty ? nil : start)
    }

    private static func startsStraightQuotation(at quote: Int, paragraphStart: Int,
                                                in units: ArraySlice<UInt16>, text: NSString, tag: (String, Bool) -> String?) -> Bool {
        let prefix = text.substring(with: NSRange(location: paragraphStart, length: quote - paragraphStart))
            .trimmingCharacters(in: .whitespaces)
        guard prefix.hasSuffix("：") || prefix.hasSuffix(":"),
              tag(prefix, true) != nil else { return false }
        let restOfParagraph = units.suffix(from: quote + 1).prefix { !paragraphBreaks.contains($0) }
        return restOfParagraph.indices.contains { units[$0] == 0x22 && !isEscaped(at: $0, in: units) }
    }

    private static func isEscaped(at index: Int, in units: ArraySlice<UInt16>) -> Bool {
        var cursor = index
        while cursor > units.startIndex, units[cursor - 1] == 0x5C { cursor -= 1 }
        return (index - cursor) % 2 == 1
    }

    private static func speakerTag(in context: String, before: Bool, subject: NSRegularExpression?, acceptsSpacedNames: Bool) -> String? {
        // Find the reporting verb before matching its subject. Otherwise, a greedy name
        // can consume part of a verb, e.g. treating 李青说道 as 李青说 + 道.
        let value = before ? String(context.suffix(64)).trimmingCharacters(in: prefixPunctuation)
            : String(context.prefix(64))
        let patterns = before ? (acceptsSpacedNames ? [leadingPhrase, leadingClause] : [leadingClause]) : [trailingClause]
        for pattern in patterns {
            guard let clause = firstCapture(pattern, in: value)?.trimmingCharacters(in: .whitespaces),
                  let verb = verbs.first(where: { clause.hasSuffix($0) }),
                  let name = firstCapture(subject, in: String(clause.dropLast(verb.count)).trimmingCharacters(in: .whitespaces)),
                  SpeechRoleConfiguration.isExplicitSpeakerName(name) else { continue }
            return name
        }
        return nil
    }

    private static func firstCapture(_ regex: NSRegularExpression?, in text: String) -> String? {
        let ns = text as NSString
        guard let match = regex?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    static func traits(for name: String, in text: String) -> SpeechRoleTraits {
        var evidence = descriptors.contains(name) ? name : ""
        // Only an explicit description bound to this exact name supplies traits; nearby other people do not.
        let escaped = NSRegularExpression.escapedPattern(for: name)
        if let regex = try? NSRegularExpression(pattern: escaped + "(?:是|，是|是个|是一位|是一个|，一个|，一位)([^。！？\\n“”，,；;]{1,24})"),
           let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
            evidence += (text as NSString).substring(with: match.range(at: 1))
        }
        // “李青是小女孩的父亲” describes the father, not the girl.
        if let regex = try? NSRegularExpression(pattern: "的(父亲|母亲|朋友|老师|同学|兄弟|姐姐|妹妹|哥哥|丈夫|妻子|爷爷|奶奶|女儿|儿子)"),
           let match = regex.firstMatch(in: evidence, range: NSRange(location: 0, length: (evidence as NSString).length)) {
            evidence = (evidence as NSString).substring(with: match.range(at: 1))
        }
        func contains(_ words: [String]) -> Bool { words.contains { evidence.contains($0) } }
        let male = contains(["男", "爷爷", "老头", "老先生", "少年", "父亲", "兄弟", "哥哥", "丈夫", "儿子"])
        let female = contains(["女", "奶奶", "老太太", "老妇", "姑娘", "少女", "母亲", "姐姐", "妹妹", "妻子"])
        var traits = SpeechRoleTraits(gender: male == female ? .unknown : male ? .male : .female)
        if contains(["老人", "老者", "爷爷", "奶奶", "老头", "老太太", "老妇", "老先生", "年迈", "年过六旬", "年过七旬"]) { traits.age = .elder }
        else if contains(["小男孩", "小女孩", "男孩", "女孩", "孩子", "儿童"]) { traits.age = .child }
        else if contains(["少年", "少女", "年轻", "青年"]) { traits.age = .young }
        else if contains(["中年", "成年", "男人", "女人", "男子", "女子", "父亲", "母亲", "丈夫", "妻子"]) { traits.age = .adult }
        if let regex = try? NSRegularExpression(pattern: "([0-9]{1,3}|[一二三四五六七八九十两]{1,3})岁"),
           let match = regex.firstMatch(in: evidence, range: NSRange(location: 0, length: (evidence as NSString).length)) {
            let ageText = (evidence as NSString).substring(with: match.range(at: 1))
            let digits: [Character: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
            let parts = ageText.split(separator: "十", omittingEmptySubsequences: false)
            let number = Int(ageText) ?? (parts.count == 2
                ? (parts[0].first.flatMap { digits[$0] } ?? 1) * 10 + (parts[1].first.flatMap { digits[$0] } ?? 0)
                : ageText.first.flatMap { digits[$0] })
            if let number, (1...120).contains(number) {
                traits.age = number < 13 ? .child : number < 30 ? .young : number < 60 ? .adult : .elder
            }
        }
        return traits
    }
}

struct SpeechCastingVoice: Sendable {
    let id: String
    let language: String
    let gender: SpeechRoleGender
    var isNarratorVoice = false

    @MainActor
    static func installed(narrator: SpeechRole, profiles: [TTSProviderProfile], fallback: TTSProviderProfile) -> [SpeechCastingVoice] {
        let cached = SystemSpeechVoiceCatalog.current
        let voices = cached?.voices ?? []
        let narratorVoice = narrator.profile(in: profiles, fallback: fallback).flatMap { profile -> String? in
            guard profile.kind == .system else { return nil }
            let value = profile.voice.isEmpty ? "zh-CN" : profile.voice
            return cached?.resolve(value)?.identifier ?? voices.first { $0.identifier == value || $0.language == value }?.identifier
        }
        return voices.map {
            SpeechCastingVoice(id: $0.identifier, language: $0.language,
                gender: $0.gender == .male ? .male : $0.gender == .female ? .female : .unknown,
                isNarratorVoice: $0.identifier == narratorVoice)
        }
    }
}

extension SpeechRoleConfiguration {
    static func analysisKey(sourceID: String, chapterID: String) -> String { digest(sourceID + "\u{0}" + chapterID) }

    @discardableResult
    mutating func analyzeLocally(text: String, sourceID: String, chapterID: String,
                                 preservingAssigned: Bool = false,
                                 voices: @autoclosure () -> [SpeechCastingVoice]) -> Bool {
        guard listeningMode != .single, isAutomaticEnabled else { return false }
        let key = Self.analysisKey(sourceID: sourceID, chapterID: chapterID)
        let digest = Self.chapterDigest(text)
        let fingerprint = "local-v4:" + digest
        guard analyzedChapters?[key] != fingerprint else { return false }
        let current = annotations.filter {
            $0.sourceID == sourceID && $0.chapterID == chapterID && $0.chapterDigest == digest
        }
        let length = text.utf16.count
        let previousLocalRanges = current.filter { annotation in
            annotation.origin == .local && annotation.location >= 0 && annotation.location <= length &&
                annotation.length > 0 && annotation.length <= length - annotation.location
        }.map(\.range)
        let hasAIAnalysis = current.contains { $0.origin == .ai }
        annotations.removeAll { annotation in
            guard annotation.sourceID == sourceID, annotation.chapterID == chapterID else { return false }
            if preservingAssigned && annotation.chapterDigest == digest { return false }
            return annotation.origin == .local || (annotation.origin == .ai && annotation.chapterDigest != digest)
        }
        let dialogues = SpeechRoleAnalyzer.dialogues(in: text, knownNames: knownSpeakerNames).filter { dialogue in
            // A whole-chapter AI run can leave some lines as narration. Refresh existing
            // local annotations while preserving those decisions for the same text.
            preservingAssigned || !hasAIAnalysis || previousLocalRanges.contains { NSIntersectionRange($0, dialogue.range).length > 0 }
        }
        if !dialogues.isEmpty {
            applyAutomatic(dialogues, origin: .local, text: text, sourceID: sourceID, chapterID: chapterID, voices: voices())
        }
        if analyzedChapters == nil { analyzedChapters = [:] }
        analyzedChapters?[key] = fingerprint
        return true
    }

    mutating func applyAutomatic(_ dialogues: [SpeechDialogue], origin: SpeechRoleAnnotationOrigin,
                                 text: String, sourceID: String, chapterID: String, voices: [SpeechCastingVoice]) {
        let digest = Self.chapterDigest(text)
        if origin == .ai {
            annotations.removeAll { $0.sourceID == sourceID && $0.chapterID == chapterID && $0.chapterDigest == digest && $0.origin != nil }
        }
        appendAttributedDialogues(dialogues, origin: origin, text: text, sourceID: sourceID,
                                  chapterID: chapterID, digest: digest, voices: voices)
    }

    /// Shares casting with confirmed AI suggestions, which are saved as manual annotations.
    mutating func appendAttributedDialogues(_ dialogues: [SpeechDialogue], origin: SpeechRoleAnnotationOrigin?,
                                            text: String, sourceID: String, chapterID: String, digest: String,
                                            voices: [SpeechCastingVoice]) {
        let ns = text as NSString
        var assigned = assignedRanges(sourceID: sourceID, chapterID: chapterID, digest: digest, length: ns.length)
        let mandarin = voices.filter { $0.language.lowercased() == "zh-cn" }
        let candidates = (mandarin.isEmpty ? voices.filter { $0.language.lowercased().hasPrefix("zh") } : mandarin)
            .sorted { $0.id < $1.id }
        var voiceUsage: [String: Int] = [:]
        for role in roles where !role.voice.isEmpty {
            voiceUsage[role.voice, default: 0] += 1
        }
        let narratorVoice = voices.first(where: \.isNarratorVoice)?.id ?? narrator.voice
        if !narratorVoice.isEmpty { voiceUsage[narratorVoice, default: 0] += 1 }
        var roleIndices = speakerRoleIndices
        for dialogue in dialogues {
            guard let speaker = dialogue.speaker,
                  dialogue.range.location >= 0, dialogue.range.length > 0,
                  dialogue.range.location <= ns.length, dialogue.range.length <= ns.length - dialogue.range.location,
                  ns.rangeOfComposedCharacterSequences(for: dialogue.range) == dialogue.range,
                  ns.substring(with: dialogue.range) == dialogue.text else { continue }
            let roleKey = Self.speakerNameKey(speaker)
            guard !roleKey.isEmpty else { continue }
            // Subtract all existing spans, including explicit manual narration. Never overwrite a correction.
            let ranges = Self.uncoveredRanges(in: dialogue.range, assigned: assigned)
            guard !ranges.isEmpty else { continue }
            let roleID: UUID
            if let index = roleIndices[roleKey] {
                roleID = roles[index].id
                if origin != nil, roles[index].automaticKey != nil, roles[index].manuallyConfigured != true {
                    let previous = roles[index].traits ?? SpeechRoleTraits()
                    var traits = previous
                    if traits.gender == .unknown { traits.gender = dialogue.traits.gender }
                    if traits.age == .unknown { traits.age = dialogue.traits.age }
                    if traits != previous {
                        // A legacy role already played with its former traits. Preserve that
                        // pitch as well as its voice when later chapters fill in the profile.
                        if roles[index].automaticVoiceAge == nil { roles[index].automaticVoiceAge = previous.age }
                        roles[index].traits = traits
                    }
                }
            } else {
                let matching = candidates.filter { dialogue.traits.gender != .unknown && $0.gender == dialogue.traits.gender }
                let pool = matching.isEmpty ? candidates : matching
                let leastUsed = pool.map { voiceUsage[$0.id, default: 0] }.min() ?? 0
                let choices = pool.filter { voiceUsage[$0.id, default: 0] == leastUsed }
                let stableIndex = Int(Self.digest(roleKey).prefix(6), radix: 16) ?? 0
                let voice = choices.isEmpty ? "zh-CN" : choices[stableIndex % choices.count].id
                let role = SpeechRole(name: roleKey, profileID: TTSProviderProfile.defaultSystem.id,
                    voice: voice, automaticKey: roleKey, traits: dialogue.traits, usesAgeAdjustment: true,
                    automaticVoiceAge: dialogue.traits.age)
                roleIndices[roleKey] = roles.count
                roles.append(role)
                voiceUsage[voice, default: 0] += 1
                roleID = role.id
            }
            for range in ranges {
                annotations.append(SpeechRoleAnnotation(sourceID: sourceID, chapterID: chapterID,
                    chapterDigest: digest, location: range.location, length: range.length,
                    text: ns.substring(with: range), roleID: roleID, origin: origin))
                assigned.append(range)
            }
        }
    }
}
