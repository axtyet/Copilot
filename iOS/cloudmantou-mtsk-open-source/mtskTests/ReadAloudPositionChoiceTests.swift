import Foundation
import Testing
@testable import mtsk

@Suite("Read aloud position choice")
struct ReadAloudPositionChoiceTests {
    private var resume: ReadAloudProgressEntry {
        ReadAloudProgressEntry(bookID: "book", chapterIndex: 3, textOffset: 100)
    }

    private func outcome(
        decision: ReadAloudStartDecision,
        hasResume: Bool = true,
        needsChoice: Bool = true,
        preference: ReadAloudPositionPreference
    ) -> ReadAloudPositionChoiceOutcome {
        ReadAloudPositionChoiceResolver.outcome(
            plan: ReadAloudStartPlan(decision: decision, resume: hasResume ? resume : nil),
            candidateResume: hasResume ? resume : nil,
            needsChoice: needsChoice,
            preference: preference
        )
    }

    @Test func noConflictProceedsStored() {
        #expect(outcome(decision: .resumeStored, hasResume: false, preference: .ask) == .proceedStored)
        #expect(outcome(decision: .resumeStored, needsChoice: false, preference: .ask) == .proceedStored)
        #expect(outcome(decision: .none, preference: .ask) == .proceedStored)
        #expect(outcome(decision: .fromCurrentLocation, preference: .currentReading) == .proceedStored)
    }

    @Test func preferenceDecidesConflict() {
        for decision in [ReadAloudStartDecision.resumeStored, .resumePaused] {
            #expect(outcome(decision: decision, preference: .ask) == .ask)
            #expect(outcome(decision: decision, preference: .lastListened) == .proceedStored)
            #expect(outcome(decision: decision, preference: .currentReading) == .startFromCurrent)
        }
    }
}
