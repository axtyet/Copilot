//
//  HLSPlaylistTests.swift
//  RunnerTests
//

import Foundation
import Testing
@testable import Runner

struct HLSPlaylistTests {
    @Test("相对分片和子列表地址按原始列表补全，保留空行和 CRLF")
    func absolutizesPlaylistLines() throws {
        let baseURL = try #require(URL(string: "https://origin.example/hls/show/index.m3u8?old=1"))
        let input = [
            "#EXTM3U",
            "#EXT-X-STREAM-INF:BANDWIDTH=1000",
            "  ../720p/index.m3u8?sig=a%2Fb  ",
            "",
            "/segments/first.ts",
            "//cdn.example/media/second.ts",
            "?part=3",
            "HTTPS://CDN.Example/media/keep.ts?sig=a%2fb",
            ""
        ].joined(separator: "\r\n")
        let expected = [
            "#EXTM3U",
            "#EXT-X-STREAM-INF:BANDWIDTH=1000",
            "  https://origin.example/hls/720p/index.m3u8?sig=a%2Fb  ",
            "",
            "https://origin.example/segments/first.ts",
            "https://cdn.example/media/second.ts",
            "https://origin.example/hls/show/index.m3u8?part=3",
            "HTTPS://CDN.Example/media/keep.ts?sig=a%2fb",
            ""
        ].joined(separator: "\r\n")

        #expect(HLSPlaylist.absolutizeURIs(input, baseURL: baseURL) == expected)
    }

    @Test("标签里的 URI 按原地址补全，已有 scheme 和其它属性不变")
    func absolutizesQuotedURIs() throws {
        let baseURL = try #require(URL(string: "https://origin.example/hls/show/index.m3u8"))
        let input = """
        #EXTM3U
        #EXT-X-MAP:URI="/init.mp4",BYTERANGE="42@0"
        #EXT-X-KEY:METHOD=AES-128,URI="../keys/key.bin?v=1",IV=0x01
        #EXT-X-MEDIA:TYPE=AUDIO,NAME="音轨,备用",URI="//cdn.example/audio/index.m3u8"
        #EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="skd://key.example/keep",KEYFORMAT="com.apple.streamingkeydelivery"
        #EXT-X-ENDLIST
        """
        let expected = """
        #EXTM3U
        #EXT-X-MAP:URI="https://origin.example/init.mp4",BYTERANGE="42@0"
        #EXT-X-KEY:METHOD=AES-128,URI="https://origin.example/hls/keys/key.bin?v=1",IV=0x01
        #EXT-X-MEDIA:TYPE=AUDIO,NAME="音轨,备用",URI="https://cdn.example/audio/index.m3u8"
        #EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="skd://key.example/keep",KEYFORMAT="com.apple.streamingkeydelivery"
        #EXT-X-ENDLIST
        """

        #expect(HLSPlaylist.absolutizeURIs(input, baseURL: baseURL) == expected)
    }

    @Test("临时列表按补全后的正文命名，离线列表不会被误认")
    func writesSniffedPlaylist() throws {
        let baseURL = try #require(URL(string: "https://origin.example/episode/hls.m3u8"))
        let input = "#EXTM3U\r\n#EXT-X-TARGETDURATION:8\r\n#EXTINF:8,\r\n00001.ts\r\n#EXT-X-ENDLIST\r\n"
        let file = try HLSPlaylist.writeSniffedFile(input, baseURL: baseURL)
        defer { try? FileManager.default.removeItem(at: file) }

        #expect(file.lastPathComponent == "kazumi_856988aa2e91b86c339b0bf97ec08e20.m3u8")
        #expect(HLSPlaylist.isSniffedFile(URL(filePath: file.path)))
        #expect(!HLSPlaylist.isSniffedFile(file.deletingLastPathComponent().appending(path: "ep-1.m3u8")))
        let contents = try String(contentsOf: file, encoding: .utf8)
        let plan = try HLSPlaylist.localPlan(from: contents, baseURL: file)
        #expect(plan.segmentURLs.map(\.absoluteString) == ["https://origin.example/episode/00001.ts"])
    }
}
