//
//  AudioFormatInspector.swift
//  mtsk
//
//  Shared audio payload inspection and PCM-to-WAV framing for HTTP and offline TTS providers.
//

import Foundation

enum PCMToWAVEncoder {
    /// Wraps little-endian signed 16-bit PCM bytes into a standard 44-byte RIFF/WAVE container.
    static func encodeInt16PCM(
        _ pcmData: Data,
        sampleRate: Int,
        channels: UInt16 = 1,
        bitsPerSample: UInt16 = 16
    ) -> Data {
        let clampedRate = UInt32(max(8_000, min(192_000, sampleRate)))
        let channelCount = max(1, channels)
        let bitDepth = max(8, bitsPerSample)
        let byteRate = clampedRate * UInt32(channelCount) * UInt32(bitDepth / 8)
        let blockAlign = channelCount * (bitDepth / 8)
        let dataSize = UInt32(clamping: pcmData.count)
        let chunkSize = 36 &+ dataSize

        var wav = Data(capacity: 44 + pcmData.count)
        wav.append(contentsOf: "RIFF".utf8)
        wav.appendLittleEndian(chunkSize)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        wav.appendLittleEndian(UInt32(16)) // PCM subchunk1 size
        wav.appendLittleEndian(UInt16(1))  // PCM linear quantization
        wav.appendLittleEndian(channelCount)
        wav.appendLittleEndian(clampedRate)
        wav.appendLittleEndian(byteRate)
        wav.appendLittleEndian(blockAlign)
        wav.appendLittleEndian(bitDepth)
        wav.append(contentsOf: "data".utf8)
        wav.appendLittleEndian(dataSize)
        wav.append(pcmData)
        return wav
    }

    /// Converts normalized [-1.0, 1.0] Float32 PCM samples into a playable WAV container.
    static func encodeFloat32PCM(
        _ samples: [Float],
        sampleRate: Int,
        channels: UInt16 = 1
    ) -> Data {
        var pcm = Data(capacity: samples.count * MemoryLayout<Int16>.size)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let scaled = Int16((clamped * Float(Int16.max)).rounded())
            pcm.appendLittleEndian(scaled)
        }
        return encodeInt16PCM(pcm, sampleRate: sampleRate, channels: channels, bitsPerSample: 16)
    }
}

enum AudioFormatInspector {
    /// Validates an HTTP TTS payload against Content-Type rules and magic bytes so HTML/JSON error
    /// responses are never written into the audio cache.
    static func validateAndNormalize(
        data: Data,
        responseContentType: String?,
        expectedContentTypeRegex: String?,
        declaredFormat: TTSAudioFormat,
        sampleRate: Int? = nil
    ) throws -> TTSAudioArtifact {
        guard !data.isEmpty else {
            throw TTSServiceError.emptyAudioData
        }

        let normalizedMIME = normalizedMIMEType(from: responseContentType)
        if isExplicitTextOrStructuredErrorMIME(normalizedMIME) {
            let snippet = errorSnippet(from: data)
            throw TTSServiceError.synthesisFailed("TTS 服务端返回错误内容 (\(normalizedMIME)): \(snippet)")
        }

        let sniffed = sniffContainerFormat(data)
        if sniffed == .opus {
            throw TTSServiceError.unsupportedFormat("Ogg/Opus 容器格式，当前播放器暂不支持")
        }
        if normalizedMIME == "audio/ogg" || normalizedMIME == "audio/opus" || normalizedMIME == "application/ogg" {
            throw TTSServiceError.unsupportedFormat("\(normalizedMIME) 格式暂不支持")
        }

        if let pattern = expectedContentTypeRegex?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pattern.isEmpty,
           !normalizedMIME.isEmpty,
           !matchesContentType(normalizedMIME, pattern: pattern) {
            let allowOctetFallback = (normalizedMIME == "application/octet-stream" || normalizedMIME == "binary/octet-stream")
                && (sniffed != nil || declaredFormat == .pcm)
            if !allowOctetFallback {
                let snippet = errorSnippet(from: data)
                let suffix = snippet.isEmpty ? "" : ": \(snippet)"
                throw TTSServiceError.synthesisFailed("TTS 响应类型 (\(normalizedMIME)) 与规则预期 (\(pattern)) 不符\(suffix)")
            }
        }

        if let sniffed {
            return TTSAudioArtifact(audioData: data, format: sniffed)
        }

        if looksLikeStructuredOrPlainErrorPayload(data) {
            throw TTSServiceError.synthesisFailed("TTS 返回了非音频文本: \(errorSnippet(from: data))")
        }

        if declaredFormat == .pcm || normalizedMIME.contains("pcm") || normalizedMIME.contains("audio/l16") {
            let wavData = PCMToWAVEncoder.encodeInt16PCM(
                data,
                sampleRate: sampleRate ?? 24_000
            )
            return TTSAudioArtifact(audioData: wavData, format: .wav)
        }

        if let mimeFormat = formatFromMIME(normalizedMIME) {
            return TTSAudioArtifact(audioData: data, format: mimeFormat)
        }

        let fallbackFormat: TTSAudioFormat = (declaredFormat == .opus || declaredFormat == .pcm) ? .mp3 : declaredFormat
        return TTSAudioArtifact(audioData: data, format: fallbackFormat)
    }

    static func sniffContainerFormat(_ data: Data) -> TTSAudioFormat? {
        guard data.count >= 4 else { return nil }
        return data.withUnsafeBytes { rawBuffer -> TTSAudioFormat? in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            guard bytes.count >= 4 else { return nil }

            // RIFF....WAVE
            if bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46 {
                if bytes.count >= 12,
                   bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 {
                    return .wav
                }
            }
            // fLaC
            if bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 {
                return .flac
            }
            // OggS
            if bytes[0] == 0x4F, bytes[1] == 0x67, bytes[2] == 0x67, bytes[3] == 0x53 {
                return .opus
            }
            // ID3 tag -> MP3
            if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
                return .mp3
            }
            // ISO BMFF / M4A (`....ftyp`)
            if bytes.count >= 8,
               bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
                return .aac
            }
            // ADTS AAC frame sync: 11111111 1111x00x (layer == 00)
            if bytes[0] == 0xFF, (bytes[1] & 0xF6) == 0xF0 {
                return .aac
            }
            // MPEG Audio frame sync: 11111111 111xxxxx with layer != 00
            if bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0, (bytes[1] & 0x06) != 0x00 {
                return .mp3
            }
            return nil
        }
    }

    static func normalizedMIMEType(from headerValue: String?) -> String {
        guard let headerValue else { return "" }
        let base = headerValue.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true).first ?? ""
        return String(base).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isExplicitTextOrStructuredErrorMIME(_ mime: String) -> Bool {
        guard !mime.isEmpty else { return false }
        if mime.hasPrefix("text/") { return true }
        if mime == "application/json"
            || mime.hasSuffix("+json")
            || mime == "application/xml"
            || mime.hasSuffix("+xml")
            || mime == "application/javascript" {
            return true
        }
        return false
    }

    private static func matchesContentType(_ mime: String, pattern: String) -> Bool {
        let anchored = "^(?:\(pattern))$"
        if let regex = try? NSRegularExpression(pattern: anchored, options: [.caseInsensitive]) {
            let range = NSRange(mime.startIndex..<mime.endIndex, in: mime)
            return regex.firstMatch(in: mime, range: range) != nil
        }
        return mime.caseInsensitiveCompare(pattern) == .orderedSame
    }

    private static func formatFromMIME(_ mime: String) -> TTSAudioFormat? {
        switch mime {
        case "audio/mpeg", "audio/mp3", "audio/mpeg3":
            return .mp3
        case "audio/wav", "audio/x-wav", "audio/wave":
            return .wav
        case "audio/aac", "audio/aacp", "audio/mp4", "audio/m4a", "audio/x-m4a":
            return .aac
        case "audio/flac", "audio/x-flac":
            return .flac
        default:
            return nil
        }
    }

    private static func looksLikeStructuredOrPlainErrorPayload(_ data: Data) -> Bool {
        let sample = data.prefix(512)
        guard let text = String(data: sample, encoding: .utf8) else {
            return false
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") || trimmed.hasPrefix("<") {
            return true
        }
        // Heuristic: printable ASCII/UTF-8 error text >= 8 characters with no NUL bytes.
        if trimmed.count >= 8, !trimmed.unicodeScalars.contains(where: { $0.value < 0x09 || ($0.value > 0x0D && $0.value < 0x20) }) {
            let nonPrintableCount = sample.filter { $0 < 0x09 || ($0 > 0x0D && $0 < 0x20) }.count
            return nonPrintableCount == 0
        }
        return false
    }

    private static func errorSnippet(from data: Data) -> String {
        let prefix = data.prefix(512)
        guard let decoded = String(data: prefix, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !decoded.isEmpty else {
            return ""
        }
        if decoded.count <= 200 {
            return decoded
        }
        return String(decoded.prefix(200)) + "…"
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { buffer in
            append(contentsOf: buffer)
        }
    }
}
