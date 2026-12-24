import Foundation

enum SpeechListeningMode: String, Codable, CaseIterable { case single, multiple }
enum SpeechBookRecognition: String, Codable, CaseIterable { case official, local, custom }

enum SpeechAnalysisScope: Equatable {
    case current, consecutive(Int), wholeBook

    func indices(in source: any ReadAloudChapterSource, startingAt start: Int) -> [Int] {
        let chapters = source.chapterList.map(\.index)
        if self == .wholeBook { return chapters }
        guard let first = chapters.firstIndex(of: start) else { return [] }
        switch self {
        case .current: return [start]
        case .consecutive(let count): return Array(chapters[first...].prefix(max(0, count)))
        case .wholeBook: return chapters
        }
    }
}

struct SpeechBookCharacter: Decodable, Sendable {
    let name: String
    var aliases: [String]?
    var gender: String?
    var age: String?
    var voice: String?
}

enum SpeechBookCastingError: LocalizedError {
    case chaptersUnavailable, bookChanged
    var errorDescription: String? {
        switch self {
        case .chaptersUnavailable: String(localized: "所选章节无法读取，请检查目录后重试。")
        case .bookChanged: String(localized: "分析期间本书角色或章节已修改，请重新分析。原有修改已保留。")
        }
    }
}

struct SpeechBookCastDraft {
    struct Line: Identifiable {
        let id: Int
        let chapterTitle: String
        let chapterID: String
        let sourceID: String
        let digest: String
        let dialogue: SpeechDialogue
        let context: String
        let candidates: [SpeechRoleAIAnalyzer.Candidate]
        var selected: UUID?
    }
    let bookID: String
    let original: SpeechRoleConfiguration
    let revision: Data?
    var configuration: SpeechRoleConfiguration
    let profile: TTSProviderProfile
    let voices: [TTSVoice]
    let chapterCount: Int
    let incompleteBatches: Int
    var lines: [Line] = []
    private(set) var editedAnnotations: Set<UUID> = []

    mutating func choose(_ speaker: UUID?, for index: Int) {
        guard lines.indices.contains(index), speaker == nil || speaker == configuration.narrator.id ||
                configuration.roles.contains(where: { $0.id == speaker }) else { return }
        let item = lines[index]
        configuration.annotations.removeAll { row in
            row.origin == .ai && row.sourceID == item.sourceID && row.chapterID == item.chapterID &&
            row.chapterDigest == item.digest && row.range == item.dialogue.range
        }
        if let speaker {
            let mark = SpeechRoleAnnotation(sourceID: item.sourceID, chapterID: item.chapterID, chapterDigest: item.digest,
                location: item.dialogue.range.location, length: item.dialogue.range.length, text: item.dialogue.text,
                roleID: speaker, origin: .ai)
            configuration.annotations.append(mark)
            editedAnnotations.insert(mark.id)
        }
        lines[index].selected = speaker
    }

    func voice(for role: SpeechRole) -> String {
        role.profile(in: [profile], fallback: profile)?.voice ?? role.voice
    }

    func canCast(_ role: SpeechRole) -> Bool {
        role.manuallyConfigured != true && (role.followsOfficialCast || (role.profileID == nil && role.voice.isEmpty))
    }

    mutating func setVoice(_ voice: String, for id: UUID) {
        guard voice.count <= 256, !voice.contains(where: \.isNewline),
              voices.contains(where: { $0.id == voice }) || voice == profile.voice || (voices.isEmpty && !profile.isOfficial) else { return }
        if id == configuration.narrator.id {
            guard canCast(configuration.narrator) else { return }
            configuration.narrator.setBookVoice(voice, profile: profile)
        } else if let index = configuration.roles.firstIndex(where: { $0.id == id }), canCast(configuration.roles[index]) {
            configuration.roles[index].setBookVoice(voice, profile: profile)
        }
    }

    /// Concurrent sentence edits take precedence. Structural changes require a new preview.
    @MainActor func confirm(in store: SpeechRoleStore) throws {
        try PremiumGate.current?.require(.multiRoleListening)
        var result = configuration
        if store.revision(for: bookID) != revision {
            let latest = store.configuration(for: bookID)
            var previous = original
            previous.annotations = latest.annotations
            guard previous == latest else { throw SpeechBookCastingError.bookChanged }
            // The reader may have split or replaced an old AI annotation since this preview opened.
            let originalIDs = Set(original.annotations.map(\.id))
            let proposals = result.annotations.filter { $0.origin != nil && !originalIDs.contains($0.id) }
            let byChapter = Dictionary(grouping: latest.annotations) { SpeechRoleConfiguration.analysisKey(sourceID: $0.sourceID, chapterID: $0.chapterID) }
            result.annotations = latest.annotations + proposals.flatMap { row -> [SpeechRoleAnnotation] in
                let key = SpeechRoleConfiguration.analysisKey(sourceID: row.sourceID, chapterID: row.chapterID)
                let conflicts = (byChapter[key] ?? []).filter { $0.chapterDigest == row.chapterDigest && NSIntersectionRange($0.range, row.range).length > 0 }
                guard !conflicts.isEmpty else { return [row] }
                return SpeechRoleConfiguration.uncoveredRanges(in: row.range, assigned: conflicts.map(\.range)).compactMap { range in
                    let part = NSRange(location: range.location - row.location, length: range.length)
                    guard NSMaxRange(part) <= (row.text as NSString).length else { return nil }
                    var kept = row
                    kept.id = UUID()
                    if editedAnnotations.contains(row.id) { kept.origin = nil }
                    kept.location = range.location
                    kept.length = range.length
                    kept.text = (row.text as NSString).substring(with: part)
                    return kept
                }
            }
        }
        for index in result.annotations.indices where editedAnnotations.contains(result.annotations[index].id) {
            result.annotations[index].origin = nil
        }
        if !lines.isEmpty {
            let retained = Set(original.roles.map(\.id)).union(result.annotations.map(\.roleID))
            result.roles.removeAll { !retained.contains($0.id) }
        }
        try store.save(result, for: bookID)
    }
}

private extension SpeechRole {
    mutating func setBookVoice(_ selected: String, profile: TTSProviderProfile) {
        if castVoices == nil { castVoices = [:] }
        castVoices?[profile.id.uuidString] = selected
        if profile.isOfficial {
            officialVoice = selected
            officialVoiceConfirmed = true
        }
    }
}

enum SpeechBookCasting {
    typealias Roster = ([SpeechRole], String, [TTSVoice]) async throws -> [SpeechBookCharacter]
    typealias Speakers = (String, [SpeechDialogue], [String]) async throws -> [Int: [SpeechRoleAIAnalyzer.Candidate]]

    @MainActor static func analyze(bookID: String, source: any ReadAloudChapterSource, indices: [Int],
                                   recognition: SpeechBookRecognition, profile: TTSProviderProfile, voices: [TTSVoice],
                                   settings: SpeechRoleAISettings, store: SpeechRoleStore, gateway: OfficialReaderSpeechGateway = .shared,
                                   officialServiceConfigured: Bool? = nil,
                                   authorize: () throws -> Void = {}, progress: (Int, Int, String) -> Void = { _, _, _ in }) async throws -> SpeechBookCastDraft {
        let officialAvailable = officialServiceConfigured
            ?? (gateway !== OfficialReaderSpeechGateway.shared || OfficialReaderSpeechWebsite.isConfigured())
        let effectiveRecognition = SpeechRoleAISettings.resolvedRecognition(
            requested: recognition,
            settings: settings,
            officialServiceConfigured: officialAvailable
        )
        var effectiveSettings = settings
        if effectiveRecognition == .custom {
            effectiveSettings.useOfficialGateway = false
            effectiveSettings.consentFingerprint = effectiveSettings.customFingerprint
        }
        let key = effectiveRecognition == .custom ? KeychainCredentialStore.shared.string(for: effectiveSettings.credentialAccount) ?? "" : ""
        return try await analyze(bookID: bookID, source: source, indices: indices, recognition: effectiveRecognition, profile: profile,
            voices: voices, store: store, roster: { known, text, options in
                try authorize()
                return try await SpeechRoleAIAnalyzer.bookCharacters(text: text, known: known, voices: Array(options.prefix(64)),
                    settings: effectiveSettings, apiKey: key, gateway: gateway, officialServiceConfigured: officialAvailable)
            }, speakers: { text, lines, known in
                try authorize()
                return try await SpeechRoleAIAnalyzer.suggest(text: text, dialogues: lines, settings: effectiveSettings,
                    apiKey: key, knownSpeakers: known, gateway: gateway, allowMissing: true, officialServiceConfigured: officialAvailable)
            }, progress: progress)
    }

    @MainActor static func analyze(bookID: String, source: any ReadAloudChapterSource, indices: [Int],
                                   recognition: SpeechBookRecognition, profile: TTSProviderProfile, voices: [TTSVoice],
                                   store: SpeechRoleStore, roster: Roster, speakers: Speakers,
                                   progress: (Int, Int, String) -> Void = { _, _, _ in }) async throws -> SpeechBookCastDraft {
        guard !indices.isEmpty else { throw SpeechBookCastingError.chaptersUnavailable }
        let revision = store.revision(for: bookID)
        let original = store.configuration(for: bookID)
        var book = original
        book.listeningMode = .multiple
        book.castProfileID = profile.id
        book.recognitionSource = recognition
        book.automaticEnabled = true
        var proposed: [UUID: String] = [:]
        var bynames: [BookByname] = []
        var witnessedNames: Set<String> = []
        var obsoleteRoleIDs: Set<UUID> = []
        let previousAutomaticNames = original.roles.filter {
            $0.followsOfficialCast && $0.automaticKey == $0.name && ($0.aliases ?? []).isEmpty
        }
        var incompleteBatches = 0
        let offline: [SpeechCastingVoice] = profile.kind == .system ? voices.map { voice in
            let gender: SpeechRoleGender
            switch voice.gender {
            case "男", "male": gender = .male
            case "女", "female": gender = .female
            default: gender = .unknown
            }
            return SpeechCastingVoice(id: voice.id, language: voice.language ?? "", gender: gender,
                                      isNarratorVoice: voice.id == profile.voice)
        } : []
        var previous = Dictionary(grouping: book.annotations) { SpeechRoleConfiguration.analysisKey(sourceID: $0.sourceID, chapterID: $0.chapterID) }
        var completed: [SpeechRoleAnnotation] = []
        var lines: [SpeechBookCastDraft.Line] = []
        for (ordinal, index) in indices.enumerated() {
            await Task.yield()
            try Task.checkCancellation()
            guard let chapter = try await source.chapter(at: index), !chapter.text.isEmpty else { throw SpeechBookCastingError.chaptersUnavailable }
            progress(ordinal, indices.count, chapter.title)
            let key = SpeechRoleConfiguration.analysisKey(sourceID: chapter.sourceID, chapterID: chapter.chapterID)
            let digest = SpeechRoleConfiguration.chapterDigest(chapter.text)
            book.annotations = previous.removeValue(forKey: key) ?? []
            let obsoleteHere = Set(previousAutomaticNames.filter {
                chapter.text.contains($0.name + "道") && castName($0.name, in: chapter.text) != $0.name
            }.map(\.id))
            obsoleteRoleIDs.formUnion(obsoleteHere)
            book.annotations.removeAll { $0.origin != nil && obsoleteHere.contains($0.roleID) }
            let chapterIdentity = SpeechRoleAIReview.Chapter(bookID: bookID, sourceID: chapter.sourceID, chapterID: chapter.chapterID)
            let missing = recognition == .local ? [] : SpeechRoleAIReview(chapter: chapterIdentity, text: chapter.text, configuration: book).dialogues
            let windows = missing.isEmpty ? [] : textWindows(chapter.text).filter { range in
                missing.contains { NSLocationInRange($0.range.location, range) }
            }
            for range in windows {
                try Task.checkCancellation()
                let text = (chapter.text as NSString).substring(with: range)
                let present = book.roles.filter { role in !obsoleteRoleIDs.contains(role.id) && role.attributionNames.contains { text.contains($0) } }
                let known = Array(present.prefix(200))
                let people: [SpeechBookCharacter]
                do {
                    people = try await roster(known, text, voices)
                } catch SpeechRoleAIError.invalidResponse {
                    try Task.checkCancellation()
                    do { people = try await roster(known, text, voices) }
                    catch SpeechRoleAIError.invalidResponse { incompleteBatches += 1; continue }
                }
                for member in people {
                    if let id = add(member, to: &book, text: text), proposed[id] == nil { proposed[id] = member.voice }
                }
            }
            // Re-read the selected chapter with the aliases discovered in its text.
            book.analyzedChapters?[key] = nil
            book.analyzeLocally(text: chapter.text, sourceID: chapter.sourceID, chapterID: chapter.chapterID,
                                preservingAssigned: true, voices: offline)
            if recognition != .local {
                let review = SpeechRoleAIReview(chapter: .init(bookID: bookID, sourceID: chapter.sourceID, chapterID: chapter.chapterID),
                                               text: chapter.text, configuration: book)
                var attributed: [SpeechDialogue] = []
                for range in windows {
                    let pending = review.dialogues.filter { NSLocationInRange($0.range.location, range) }
                    let text = (chapter.text as NSString).substring(with: range)
                    for start in stride(from: 0, to: pending.count, by: 20) {
                        try Task.checkCancellation()
                        let batch = Array(pending[start..<min(start + 20, pending.count)])
                        let answers: [Int: [SpeechRoleAIAnalyzer.Candidate]]
                        do { answers = try await speakers(text, batch, book.knownSpeakerNames) }
                        catch SpeechRoleAIError.invalidResponse { answers = [:] }
                        if answers.count < batch.count { incompleteBatches += 1 }
                        for var line in batch {
                            let candidates = (answers[line.id] ?? []).compactMap { candidate -> SpeechRoleAIAnalyzer.Candidate? in
                                guard let name = castName(candidate.speaker, in: text) else { return nil }
                                let person = SpeechBookCharacter(name: name, gender: candidate.gender.rawValue,
                                    age: candidate.age.rawValue, voice: candidate.voice)
                                guard let id = add(person, to: &book, text: text) else { return nil }
                                if proposed[id] == nil { proposed[id] = candidate.voice }
                                return .init(speaker: name, gender: candidate.gender, age: candidate.age,
                                             confidence: candidate.confidence, voice: candidate.voice)
                            }
                            let body = chapter.text as NSString
                            let start = max(0, line.range.location - 60)
                            let end = min(body.length, NSMaxRange(line.range) + 60)
                            let contextRange = body.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
                            lines.append(.init(id: lines.count, chapterTitle: chapter.title, chapterID: chapter.chapterID,
                                sourceID: chapter.sourceID, digest: digest,
                                dialogue: line, context: body.substring(with: contextRange), candidates: candidates))
                            guard let first = candidates.first, first.confidence >= 0.8,
                                  canPreselect(first.speaker, for: line.text, original: original) else { continue }
                            line.speaker = first.speaker
                            line.traits = SpeechRoleTraits(gender: first.gender, age: first.age)
                            attributed.append(line)
                        }
                    }
                }
                book.appendAttributedDialogues(attributed, origin: .ai, text: chapter.text, sourceID: chapter.sourceID,
                    chapterID: chapter.chapterID, digest: SpeechRoleConfiguration.chapterDigest(chapter.text), voices: offline)
            }
            bynames += BookByname.find(in: chapter.text, roles: book.roles)
            for entry in bynames where !witnessedNames.contains(entry.fullName) && chapter.text.contains(entry.fullName) {
                witnessedNames.insert(entry.fullName)
            }
            completed.append(contentsOf: book.annotations)
            progress(ordinal + 1, indices.count, chapter.title)
        }
        try Task.checkCancellation()
        book.annotations = previous.values.flatMap { $0 } + completed
        let referenced = Set(book.annotations.map(\.roleID))
        book.roles.removeAll { obsoleteRoleIDs.contains($0.id) && !referenced.contains($0.id) }
        let savedRoleIDs = Set(original.roles.map(\.id))
        for byname in bynames {
            byname.apply(to: &book, preserving: savedRoleIDs, witnessedNames: witnessedNames)
        }
        var draft = SpeechBookCastDraft(bookID: bookID, original: original, revision: revision, configuration: book,
                                        profile: profile, voices: voices, chapterCount: indices.count, incompleteBatches: incompleteBatches)
        let assignments = Dictionary(grouping: book.annotations.filter { $0.origin == .ai }) {
            SpeechRoleConfiguration.analysisKey(sourceID: $0.sourceID, chapterID: $0.chapterID)
        }.mapValues { Dictionary($0.map { ($0.range, $0.roleID) }, uniquingKeysWith: { first, _ in first }) }
        for index in lines.indices {
            let row = lines[index]
            let key = SpeechRoleConfiguration.analysisKey(sourceID: row.sourceID, chapterID: row.chapterID)
            lines[index].selected = assignments[key]?[row.dialogue.range]
        }
        draft.lines = lines
        assignVoices(to: &draft, proposed: proposed)
        return draft
    }

    private static let sceneTitles: Set<String> = ["和尚", "客人", "那人", "老者", "男人", "女人", "大人", "先生", "师父", "師父"]

    private static func canPreselect(_ name: String, for text: String, original: SpeechRoleConfiguration) -> Bool {
        let spoken = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "「『“\"")))
        if spoken.hasPrefix(name + "，") || spoken.hasPrefix(name + ",") { return false }
        guard sceneTitles.contains(name) else { return true }
        return original.roles.contains { $0.manuallyConfigured == true && $0.attributionNames.contains(name) }
    }

    private static func textWindows(_ text: String) -> [NSRange] {
        let body = text as NSString
        var result: [NSRange] = [], start = 0
        while start < body.length {
            var end = min(start + 16_000, body.length)
            if end < body.length {
                let breakRange = body.rangeOfCharacter(from: .newlines, options: .backwards,
                    range: NSRange(location: start + 8_000, length: end - start - 8_000))
                end = breakRange.location == NSNotFound ? NSMaxRange(body.rangeOfComposedCharacterSequence(at: end - 1)) : NSMaxRange(breakRange)
            }
            result.append(NSRange(location: start, length: end - start))
            start = end
        }
        return result
    }

    private static func castName(_ raw: String, in text: String) -> String? {
        let name = SpeechRoleConfiguration.speakerNameKey(raw)
        guard SpeechRoleConfiguration.isExplicitSpeakerName(name) else { return nil }
        if name.count >= 3, let last = name.last, "說说問问".contains(last), text.contains(name + "道") {
            let person = String(name.dropLast())
            // Require an independent mention of the shorter name before removing a speech tag.
            if text.replacingOccurrences(of: name, with: "").contains(person) { return person }
        }
        return name
    }

    private static func add(_ member: SpeechBookCharacter, to book: inout SpeechRoleConfiguration, text: String) -> UUID? {
        guard let name = castName(member.name, in: text) else { return nil }
        let aliasesFound = (member.aliases ?? []).prefix(16).compactMap { castName($0, in: text) }
        let names = [name] + aliasesFound.filter { !sceneTitles.contains($0) }
        let existing = book.speakerRoleIndices
        var matching = Set(names.compactMap { existing[$0] })
        if matching.isEmpty, name.count >= 3, let surname = name.first, text.contains(name) {
            let shortName = String(name.dropFirst())
            for (index, role) in book.roles.enumerated() where role.primaryNames.contains(where: { $0.first == surname }) {
                if role.aliases?.contains(shortName) == true { matching.insert(index) }
            }
        }
        guard matching.count <= 1, matching.first != nil || names.contains(where: { text.contains($0) }) else { return nil }
        let index: Int
        if let found = matching.first {
            index = found
            if book.roles[index].manuallyConfigured != true {
                var traits = book.roles[index].traits ?? SpeechRoleTraits()
                if traits.gender == .unknown { traits.gender = SpeechRoleGender(rawValue: member.gender ?? "") ?? .unknown }
                if traits.age == .unknown { traits.age = SpeechRoleAge(rawValue: member.age ?? "") ?? .unknown }
                if book.roles[index].automaticVoiceAge == nil { book.roles[index].automaticVoiceAge = book.roles[index].traits?.age }
                book.roles[index].traits = traits
            }
        } else {
            index = book.roles.count
            book.roles.append(SpeechRole(name: name, automaticKey: name, traits: SpeechRoleTraits(
                gender: SpeechRoleGender(rawValue: member.gender ?? "") ?? .unknown,
                age: SpeechRoleAge(rawValue: member.age ?? "") ?? .unknown)))
        }
        let role = book.roles[index]
        var aliases = role.aliases ?? []
        for alias in names where !role.primaryNames.contains(alias) && !aliases.contains(alias) && text.contains(alias) {
            aliases.append(alias)
        }
        if !aliases.isEmpty { book.roles[index].aliases = aliases }
        return role.id
    }

    @MainActor private static func assignVoices(to draft: inout SpeechBookCastDraft, proposed: [UUID: String]) {
        let profile = draft.profile
        let voices = draft.voices
        let chinese = voices.filter { $0.language?.hasPrefix("zh") == true }
        let pool = chinese.isEmpty ? voices : chinese
        let nativeVoice = profile.kind == .system ? SystemSpeechVoiceCatalog.current?.resolve(profile.voice)?.identifier : nil
        let defaultVoice = pool.first { $0.id == (nativeVoice ?? profile.voice) }
            ?? (profile.kind == .system ? pool.first { $0.language == profile.voice } : nil)
        let fallback = defaultVoice?.id ?? (profile.voice.isEmpty ? pool.first?.id ?? "" : profile.voice)
        var used: [String: Int] = [:]
        var assigned: [UUID: String] = [:]
        let counts = draft.configuration.annotations.reduce(into: [UUID: Int]()) { $0[$1.roleID, default: 0] += 1 }
        let partners = dialoguePartners(in: draft.configuration)
        let roles = [draft.configuration.narrator] + draft.configuration.roles.sorted { counts[$0.id, default: 0] > counts[$1.id, default: 0] }
        var pending: [SpeechRole] = []
        for role in roles {
            let confirmed = role.castVoices?[profile.id.uuidString] ?? (profile.isOfficial && role.officialVoiceConfirmed == true ? role.officialVoice : nil)
            if !draft.canCast(role) || confirmed != nil {
                let voice = confirmed ?? draft.voice(for: role)
                used[voice, default: 0] += 1
                assigned[role.id] = voice
            } else { pending.append(role) }
        }
        for role in pending {
            let selected: String
            if role.id == draft.configuration.narrator.id { selected = fallback }
            else {
                let gender = role.traits?.gender.rawValue
                let narratorVoice = draft.voice(for: draft.configuration.narrator)
                let otherVoices = pool.filter { $0.id != narratorVoice }
                let characterVoices = otherVoices.isEmpty ? pool : otherVoices
                let matches = characterVoices.filter { voice in
                    guard let gender, gender != "unknown" else { return false }
                    return voice.gender == gender || (gender == "male" && voice.gender == "男") || (gender == "female" && voice.gender == "女")
                }
                let candidates = matches.isEmpty ? characterVoices : matches
                var clashes: [String: Int] = [:]
                for (partner, exchanges) in partners[role.id] ?? [:] {
                    if let voice = assigned[partner] { clashes[voice, default: 0] += exchanges }
                }
                selected = candidates.min {
                    (clashes[$0.id, default: 0], used[$0.id, default: 0], $0.id == proposed[role.id] ? 0 : 1)
                    < (clashes[$1.id, default: 0], used[$1.id, default: 0], $1.id == proposed[role.id] ? 0 : 1)
                }?.id ?? fallback
            }
            draft.setVoice(selected, for: role.id)
            assigned[role.id] = selected
            used[selected, default: 0] += 1
        }
    }

    private static func dialoguePartners(in book: SpeechRoleConfiguration) -> [UUID: [UUID: Int]] {
        let chapters = Dictionary(grouping: book.annotations) { SpeechRoleConfiguration.analysisKey(sourceID: $0.sourceID, chapterID: $0.chapterID) }
        var partners: [UUID: [UUID: Int]] = [:]
        for rows in chapters.values {
            let speakers = rows.sorted { $0.location < $1.location }.map(\.roleID).filter { $0 != book.narrator.id }
            for (first, second) in zip(speakers, speakers.dropFirst()) where first != second {
                partners[first, default: [:]][second, default: 0] += 1
                partners[second, default: [:]][first, default: 0] += 1
            }
        }
        return partners
    }
}


/// A book can introduce a byname in one chapter and use it as a full name in the next.
private struct BookByname {
    let subject: String
    let byname: String
    var writtenName: String? = nil
    var fullName: String { writtenName ?? String(subject.prefix(1)) + byname }
    private static let titles = ["僧官", "禪師", "禅师", "住持", "知縣", "知县", "縣令", "县令", "醫師", "医师", "教授"]
    private static let genericTerms: Set<String> = ["大人", "先生", "師父", "师父", "法師", "法师", "和尚", "大夫", "老爺", "老爷"]
    private static let declaration = try! NSRegularExpression(
        pattern: #"(?:別號|别号|又名|本名|表字|小字)[「“『]?([\p{Han}]{2,6})[」”』]?(?=[。；;，,！？!?\s]|$)"#
    )
    private static let breaks = CharacterSet(charactersIn: "。！？!?；;\n「」“”『』")

    static func find(in text: String, roles: [SpeechRole]) -> [Self] {
        let body = text as NSString
        var result: [Self] = declaration.matches(in: text, range: NSRange(location: 0, length: body.length)).compactMap { match in
            let end = match.range.location
            let start = max(0, end - 160)
            let prefix = body.substring(with: NSRange(location: start, length: end - start))
            let sentences = prefix.components(separatedBy: breaks)
            guard let last = sentences.last else { return nil }
            let clause = last.trimmingCharacters(in: .whitespaces)
            let context: String
            if ["他", "她", "其"].contains(where: { clause.hasPrefix($0) }), sentences.count > 1 {
                context = sentences[sentences.count - 2]
            } else { context = clause }
            let mentioned = roles.flatMap { role in
                role.attributionNames.filter { $0.count >= 2 && context.contains($0) }.map { (name: $0, id: role.id) }
            }
            let mostSpecific = mentioned.filter { item in
                !mentioned.contains { $0.name.count > item.name.count && $0.name.contains(item.name) }
            }
            guard Set(mostSpecific.map(\.id)).count == 1, let subject = mostSpecific.first?.name else { return nil }
            return Self(subject: subject, byname: body.substring(with: match.range(at: 1)))
        }
        // A title immediately preceding an independently identified name is direct textual evidence.
        let known = Set(roles.flatMap(\.attributionNames))
        let orderedNames = known.sorted()
        let presentTitles = titles.filter { text.contains($0) }
        for name in orderedNames where (2...4).contains(name.count) && !genericTerms.contains(name) {
            for title in presentTitles {
                let titled = title + name
                if text.contains(titled) {
                    result.append(Self(subject: name, byname: titled, writtenName: titled))
                }
            }
        }
        for name in orderedNames where text.contains(name) {
            guard let title = presentTitles.first(where: { name.hasPrefix($0) }) else { continue }
            let personal = String(name.dropFirst(title.count))
            guard (2...4).contains(personal.count), !genericTerms.contains(personal), !known.contains(personal) else { continue }
            result.append(Self(subject: name, byname: personal, writtenName: name))
        }
        return result
    }

    func apply(to book: inout SpeechRoleConfiguration, preserving saved: Set<UUID>, witnessedNames: Set<String>) {
        guard let subjectIndex = book.speakerRoleIndices[subject] else { return }
        let names = byname == fullName ? [byname] : [byname, fullName]
        let indices = book.speakerRoleIndices
        let related = Set(([subjectIndex] + names.compactMap { indices[$0] }).map { book.roles[$0].id })
        let protected = related.filter { id in saved.contains(id) || book.roles.first { $0.id == id }?.manuallyConfigured == true }
        guard protected.count <= 1 else { return }
        let target = protected.first ?? book.roles[subjectIndex].id
        for id in related where id != target {
            guard (try? book.mergeRole(id, into: target)) != nil else { return }
        }
        guard let kept = book.roles.first(where: { $0.id == target }) else { return }
        let additions = names.filter { !kept.attributionNames.contains($0) && ($0 == byname || witnessedNames.contains($0)) }
        if !additions.isEmpty { try? book.setAliases((kept.aliases ?? []) + additions, for: target) }
    }
}
