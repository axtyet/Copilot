import Foundation
import Testing
@testable import mtsk

@Suite("Speech cue highlight")
struct SpeechCueHighlightTests {
    @Test func audioProgressKeepsFractionsAndPunctuationWeights() {
        let text = "山 A，风"
        let estimator = SpeechCueProgressEstimator(text: text)
        #expect(estimator.characterCount == 4)
        #expect(text[estimator.textRange(for: 1..<2)] == " A")
        // Half of the total pronunciation time falls halfway through the comma's pause.
        #expect(abs(estimator.position(atPlaybackTime: 1.475, start: 0, end: 2.95) - (2 + 0.125 / 0.6)) < 0.0001)
        #expect(abs(estimator.position(atPlaybackTime: 1.175, start: 0, end: 2.95) - 1.5) < 0.0001)
        #expect(abs(estimator.position(atPlaybackTime: 1.65, start: 0, end: 2.95) - 2.5) < 0.0001)
        #expect(estimator.position(atPlaybackTime: 3, start: 0, end: 2.95) == 4)
        #expect(estimator.position(atPlaybackTime: .nan, start: 0, end: 2.95) == 0)
    }

    @Test func systemSpeechOffsetsKeepCombinedCharactersIntact() {
        let emoji = "👩🏽‍🚀"
        let accented = "e\u{301}"
        let text = "甲\(emoji)\n\(accented)"
        let estimator = SpeechCueProgressEstimator(text: text)
        let cue = NSRange(location: 12, length: text.utf16.count)
        #expect(estimator.characterCount == 3)
        #expect(estimator.position(in: cue, spokenRange: nil) == 0)
        #expect(estimator.position(in: cue, spokenRange: NSRange(location: 13, length: 1)) == 1)
        #expect(estimator.position(in: cue, spokenRange: NSRange(location: 13, length: emoji.utf16.count)) == 2)
        #expect(estimator.position(in: cue, spokenRange: NSRange(location: NSMaxRange(cue), length: 1)) == 0)
        #expect(text[estimator.textRange(for: 1..<2)] == emoji)
        #expect(text[estimator.textRange(for: 2..<3)] == "\n" + accented)
    }

    @Test func highlightBandFadesContinuouslyAndFinishesFullyLit() {
        let first = SpeechCueHighlightBand(position: 2.2, count: 8)
        let second = SpeechCueHighlightBand(position: 2.3, count: 8)
        #expect(first.fading.count <= 3)
        #expect(first.intensity(at: 1) > first.intensity(at: 2))
        #expect(first.intensity(at: 2) < second.intensity(at: 2))
        #expect(SpeechCueHighlightBand(position: 0, count: 8).fading.isEmpty)
        #expect(SpeechCueHighlightBand(position: 8, count: 8).completedCount == 8)
        #expect(SpeechCueHighlightBand(position: 1, count: 1).completedCount == 1)
        #expect(SpeechCueHighlightBand(position: 0, count: 0).fading.isEmpty)
    }

    @Test func systemHighlightRetargetsFromDisplayedProgressAndFreezesOnPause() {
        var transition = SpeechCueHighlightTransition(position: 0)
        transition.update(to: 2, playing: true, reduceMotion: false, at: 0)
        #expect(transition.position(at: 0.05) == 1)
        transition.update(to: 3, playing: true, reduceMotion: false, at: 0.05)
        #expect(transition.position(at: 0.05) == 1)
        transition.update(to: 3, playing: false, reduceMotion: false, at: 0.1)
        #expect(transition.position(at: 3) == 2)
        transition.update(to: 3, playing: true, reduceMotion: false, at: 3)
        #expect(transition.position(at: 4) == 3)
        transition.update(to: 0, playing: true, reduceMotion: false, at: 4)
        #expect(transition.position(at: 4) == 0)
        transition.update(to: 2, playing: true, reduceMotion: true, at: 5)
        #expect(transition.position(at: 5) == 2)
    }

    @Test func listeningSpeedPresetsFormattingAndSliderRoundTrip() {
        #expect(ListeningSpeed.presets == [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
        #expect(ListeningSpeed.title(1.0) == "1×")
        #expect(ListeningSpeed.title(1.25) == "1.25×")
        #expect(ListeningSpeed.title(0.5) == "0.5×")
        #expect(ListeningSpeed.nearestPreset(to: 1.3) == 1.25)
        #expect(ListeningSpeed.nearestPreset(to: .nan) == 1.0)
        #expect(ListeningSpeed.matches(1.27, 1.25))
        #expect(!ListeningSpeed.matches(1.35, 1.25))
        for preset in ListeningSpeed.presets {
            let fraction = ListeningSpeed.sliderFraction(for: preset)
            #expect(ListeningSpeed.rate(forSliderFraction: fraction) == preset)
        }
        #expect(ListeningSpeed.rate(forSliderFraction: .infinity) == 1.0)
    }
}
