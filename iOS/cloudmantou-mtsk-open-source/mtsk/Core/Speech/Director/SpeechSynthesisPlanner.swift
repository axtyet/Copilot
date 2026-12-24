import Foundation

/// Plans continuous synthesis units (`SpeechSegment`) independently from highlight/seek units (`SpeechCue`).
///
/// Adjacent sentences spoken by the same role and resolved to the same non-system provider profile
/// are merged up to a conservative length and cue cap so TTS prosody stays natural without allowing
/// weighted Cue-timing estimation to drift excessively on providers without word timestamps.
///
/// Ironclad invariants for every planned segment:
/// - `segment.text == (chapterText as NSString).substring(with: segment.sourceUTF16Range)`
/// - Every `cue` in `segment.cues` keeps its exact original `id`, `text`, and `sourceUTF16Range`,
///   with `cue.segmentID == segment.id`, in strictly ascending UTF-16 order.
/// - Never merges across different roles, different resolved profiles, `.system` voices,
///   blank-line scene breaks (`\n\n`), or newline-separated dialogue quote turns.
enum SpeechSynthesisPlanner {
    struct Policy: Equatable, Sendable {
        /// Soft target length per merged segment.
        var targetGraphemes: Int = 120
        /// Conservative upper bound for providers without timestamps (keeps Cue drift small).
        var maxGraphemes: Int = 220
        /// Maximum number of original cues combined into one continuous synthesis request.
        var maxCuesPerSegment: Int = 4
        /// Allow merging adjacent same-role sentences across a single paragraph break (`\n`),
        /// while preserving blank-line (`\n\n`) scene breaks as separate synthesis units.
        var allowSingleNewlineMerge: Bool = true
    }

    private static let openingDialogueQuotes: Set<Character> = ["“", "「", "『", "\""]
    private static let closingDialogueQuotes: Set<Character> = ["”", "」", "』", "\""]

    static func shouldMergeSegments(
        roleConfiguration: SpeechRoleConfiguration,
        allowsMultipleRoles: Bool,
        featureFlag: SpeechDirectorFeatureFlag.Configuration
    ) -> Bool {
        guard featureFlag.enableContinuousSynthesis else { return false }
        let isMultiRole = allowsMultipleRoles && roleConfiguration.listeningMode != .single
        return isMultiRole || featureFlag.allowSingleVoice
    }

    static func planSegments(
        _ baseSegments: [SpeechSegment],
        chapterText: String,
        roleConfiguration: SpeechRoleConfiguration,
        profiles: [TTSProviderProfile],
        fallback: TTSProviderProfile,
        allowsMultipleRoles: Bool,
        featureFlag: SpeechDirectorFeatureFlag.Configuration,
        capabilityResolver: (TTSProviderProfile) -> TTSProviderCapabilities,
        policy: Policy = Policy()
    ) -> [SpeechSegment] {
        guard baseSegments.count > 1,
              shouldMergeSegments(
                  roleConfiguration: roleConfiguration,
                  allowsMultipleRoles: allowsMultipleRoles,
                  featureFlag: featureFlag
              ) else {
            return baseSegments
        }

        let nsText = chapterText as NSString
        guard nsText.length > 0 else { return baseSegments }

        var planned: [SpeechSegment] = []
        planned.reserveCapacity(baseSegments.count)

        var group: [SpeechSegment] = []
        var groupProfile: TTSProviderProfile?
        var groupCapabilities: TTSProviderCapabilities?
        var groupCuesCount = 0

        func flushGroup() {
            guard !group.isEmpty else { return }
            if group.count == 1 {
                planned.append(group[0])
            } else {
                planned.append(buildMergedSegment(from: group, nsText: nsText))
            }
            group.removeAll(keepingCapacity: true)
            groupProfile = nil
            groupCapabilities = nil
            groupCuesCount = 0
        }

        for segment in baseSegments {
            guard let resolvedProfile = roleConfiguration.profile(for: segment.roleID, profiles: profiles, fallback: fallback),
                  resolvedProfile.kind != .system else {
                flushGroup()
                planned.append(segment)
                continue
            }

            let caps = capabilityResolver(resolvedProfile)
            guard caps.supportsContinuousSynthesis else {
                flushGroup()
                planned.append(segment)
                continue
            }

            let segCueCount = max(segment.cues.count, 1)

            if group.isEmpty {
                group.append(segment)
                groupProfile = resolvedProfile
                groupCapabilities = caps
                groupCuesCount = segCueCount
                continue
            }

            guard let currentProfile = groupProfile,
                  let currentCaps = groupCapabilities,
                  let first = group.first,
                  let previous = group.last,
                  canMerge(
                      first: first,
                      previous: previous,
                      next: segment,
                      currentProfile: currentProfile,
                      nextProfile: resolvedProfile,
                      capabilities: currentCaps,
                      currentCuesCount: groupCuesCount,
                      nextCuesCount: segCueCount,
                      nsText: nsText,
                      policy: policy
                  ) else {
                flushGroup()
                group.append(segment)
                groupProfile = resolvedProfile
                groupCapabilities = caps
                groupCuesCount = segCueCount
                continue
            }

            group.append(segment)
            groupCuesCount += segCueCount
        }

        flushGroup()
        return planned
    }

    private static func canMerge(
        first: SpeechSegment,
        previous: SpeechSegment,
        next: SpeechSegment,
        currentProfile: TTSProviderProfile,
        nextProfile: TTSProviderProfile,
        capabilities: TTSProviderCapabilities,
        currentCuesCount: Int,
        nextCuesCount: Int,
        nsText: NSString,
        policy: Policy
    ) -> Bool {
        // 1. Same chapter, same role, same concrete voice profile.
        guard previous.chapterID == next.chapterID,
              previous.roleID == next.roleID,
              currentProfile == nextProfile else {
            return false
        }

        // 2. Cue count cap.
        guard currentCuesCount + nextCuesCount <= max(policy.maxCuesPerSegment, 1) else {
            return false
        }

        // 3. Strictly contiguous in chapter text with whitespace-only separator.
        let prevEnd = NSMaxRange(previous.sourceUTF16Range)
        let nextStart = next.sourceUTF16Range.location
        let nextEnd = NSMaxRange(next.sourceUTF16Range)
        guard nextStart >= prevEnd,
              first.sourceUTF16Range.location >= 0,
              nextEnd <= nsText.length else {
            return false
        }

        let gapRange = NSRange(location: prevEnd, length: nextStart - prevEnd)
        let gapText = gapRange.length > 0 ? nsText.substring(with: gapRange) : ""
        guard gapText.allSatisfy({ $0.isWhitespace || $0.isNewline }) else {
            return false
        }

        // 4. Respect newline semantics: never merge across blank-line scene breaks (`\n\n`)
        //    or across newline-separated dialogue turns (which may belong to alternating speakers).
        let newlineCount = countLineBreaks(in: gapText)
        if newlineCount > 0 {
            if !policy.allowSingleNewlineMerge || newlineCount >= 2 {
                return false
            }
            if isDialogueTurnBoundary(previousText: previous.text, nextText: next.text) {
                return false
            }
        }

        // 5. Length budget: respect provider maxInputLength and conservative policy caps.
        let effectiveMax = min(
            policy.maxGraphemes,
            capabilities.maxInputLength ?? policy.maxGraphemes
        )
        let combinedRange = NSRange(
            location: first.sourceUTF16Range.location,
            length: nextEnd - first.sourceUTF16Range.location
        )
        let combinedText = nsText.substring(with: combinedRange)
        let combinedCount = combinedText.count
        guard combinedCount <= effectiveMax else {
            return false
        }

        let currentRange = NSRange(
            location: first.sourceUTF16Range.location,
            length: prevEnd - first.sourceUTF16Range.location
        )
        let currentCount = nsText.substring(with: currentRange).count
        // Once the accumulated block has already reached `targetGraphemes`, stop at this sentence
        // boundary instead of inflating the segment unnecessarily.
        if currentCount >= policy.targetGraphemes {
            return false
        }

        return true
    }

    private static func countLineBreaks(in text: String) -> Int {
        var count = 0
        for ch in text where ch == "\n" || ch == "\r" || ch == "\r\n" {
            count += 1
        }
        return count
    }

    private static func isDialogueTurnBoundary(previousText: String, nextText: String) -> Bool {
        let prevTrimmed = previousText.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextTrimmed = nextText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstChar = nextTrimmed.first, openingDialogueQuotes.contains(firstChar) {
            return true
        }
        if let lastChar = prevTrimmed.last, closingDialogueQuotes.contains(lastChar) {
            return true
        }
        return false
    }

    private static func buildMergedSegment(from group: [SpeechSegment], nsText: NSString) -> SpeechSegment {
        let first = group[0]
        let last = group[group.count - 1]
        let mergedRange = NSRange(
            location: first.sourceUTF16Range.location,
            length: NSMaxRange(last.sourceUTF16Range) - first.sourceUTF16Range.location
        )
        let mergedText = nsText.substring(with: mergedRange)
        let mergedID = "\(first.id)__m\(group.count)"

        let mergedCues: [SpeechCue] = group.flatMap { seg -> [SpeechCue] in
            if seg.cues.isEmpty {
                return [SpeechCue(
                    id: "\(seg.id)_cue_0",
                    segmentID: mergedID,
                    chapterID: seg.chapterID,
                    sourceUTF16Range: seg.sourceUTF16Range,
                    text: seg.text
                )]
            }
            return seg.cues.map { cue in
                SpeechCue(
                    id: cue.id,
                    segmentID: mergedID,
                    chapterID: cue.chapterID,
                    sourceUTF16Range: cue.sourceUTF16Range,
                    text: cue.text
                )
            }
        }

        var merged = SpeechSegment(
            id: mergedID,
            chapterID: first.chapterID,
            sourceParagraphIndex: first.sourceParagraphIndex,
            sourceUTF16Range: mergedRange,
            text: mergedText,
            cues: mergedCues
        )
        merged.roleID = first.roleID
        return merged
    }
}
