import Foundation
import Testing
@testable import mtsk

/// 控制器级回归：确认检查结算成暂停时必须真的停掉播放器。
///
/// 结算可能发生在播放器仍持有播放意图的时候（等待中的队列缓冲完成后会自己出声），
/// 而界面与锁屏此刻已经显示暂停。断言只看可观察契约：
/// 结算后不再推进、只通知一次、条目稍后 ready 也不出声、用户明确 resume 才恢复。
@Suite("TTS queue recovery settle stops the player", .serialized)
@MainActor
struct AudioPlaybackControllerQueueRecoveryTests {

    /// 写一段静音 WAV，让 `playFile` 走真实的 AVQueuePlayer 队列路径。
    private func makeSilentWAV(seconds: Double = 4, sampleRate: UInt32 = 8000) throws -> URL {
        let frames = Int(Double(sampleRate) * seconds)
        var data = Data()
        func appendUInt32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendASCII(_ text: String) {
            data.append(contentsOf: Array(text.utf8))
        }

        appendASCII("RIFF")
        appendUInt32(UInt32(36 + frames * 2))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1)          // PCM
        appendUInt16(1)          // 单声道
        appendUInt32(sampleRate)
        appendUInt32(sampleRate * 2)
        appendUInt16(2)          // 块对齐
        appendUInt16(16)         // 位深
        appendASCII("data")
        appendUInt32(UInt32(frames * 2))
        data.append(Data(count: frames * 2))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-recovery-\(UUID().uuidString).wav")
        try data.write(to: url)
        return url
    }

    @Test func budgetSettleStopsPlayerUntilExplicitResume() async throws {
        let controller = AudioPlaybackController()
        // 极短预算 + 慢速播放：保证结算时播放器仍持有播放意图、时间还没推进到 0.25。
        controller.queueRecoveryTiming = .init(checkInterval: 0.05, stallBudget: 0.1)
        var pausedExternallyCount = 0
        var diagnostics: [String] = []
        controller.onPlaybackPausedExternally = { pausedExternallyCount += 1 }
        controller.onDiagnosticEvent = { message, _ in diagnostics.append(message) }

        let url = try makeSilentWAV()
        defer { try? FileManager.default.removeItem(at: url) }

        controller.playFile(at: url, rate: 0.25)
        #expect(controller.isPlaying)

        // 预算耗尽（或连续 idle）结算：会话显示暂停，且只通知一次。
        try await Task.sleep(nanoseconds: 800_000_000)
        #expect(!controller.isPlaying)
        #expect(pausedExternallyCount == 1)
        #expect(diagnostics.contains { $0.contains("queueRecoveryConfirmationSettledPaused") })

        // 条目此时早已 ready：不能因为缓冲完成就自己出声。
        try await Task.sleep(nanoseconds: 1_500_000_000)
        #expect(!controller.isPlaying)
        #expect(pausedExternallyCount == 1)
        #expect(controller.currentTime < 0.25)

        // 只有用户明确 resume 才恢复；恢复后不再结算。
        controller.queueRecoveryTiming = .init()
        controller.setRate(1)
        controller.resume()
        #expect(controller.isPlaying)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        #expect(controller.currentTime > 0.25)
        #expect(pausedExternallyCount == 1)
    }
}
