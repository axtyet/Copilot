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

    @Test("主列表按最高带宽选线路，并匹配 AUDIO 组的默认音轨")
    func parsesMasterWithAudioGroup() throws {
        let baseURL = try #require(URL(string: "https://origin.example/hls/master.m3u8"))
        let input = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="国语",DEFAULT=YES,AUTOSELECT=YES,URI="audio/zh/index.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="粤语",DEFAULT=NO,URI="audio/yue/index.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="muxed",NAME="直接混流",DEFAULT=YES
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720,AUDIO="aac"
        video/720/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",AUDIO="aac"
        video/1080/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1200000,RESOLUTION=1440x810,AUDIO="muxed"
        video/810/index.m3u8
        """
        let master = HLSPlaylist.parseMasterPlaylist(from: input, baseURL: baseURL)
        #expect(master.variants.count == 3)
        let best = try #require(master.bestVariant)
        #expect(best.bandwidth == 2_400_000)
        #expect(best.url.absoluteString == "https://origin.example/hls/video/1080/index.m3u8")
        #expect(best.audioGroup == "aac")
        #expect(master.audioURL(forGroup: best.audioGroup)?.absoluteString
            == "https://origin.example/hls/audio/zh/index.m3u8")
        #expect(master.audioURL(forGroup: "muxed") == nil)
        #expect(master.audioURL(forGroup: nil) == nil)
        #expect(master.audioURL(forGroup: "unknown") == nil)
        #expect(HLSPlaylist.bestVariant(from: input, baseURL: baseURL)?.absoluteString
            == "https://origin.example/hls/video/1080/index.m3u8")
    }

    @Test("音轨组优先选 DEFAULT=YES，未标默认时取第一条")
    func selectsDefaultAudioRendition() throws {
        let baseURL = try #require(URL(string: "https://origin.example/hls/master.m3u8"))
        let input = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="g1",NAME="first",DEFAULT=NO,URI="a1.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="g1",NAME="default",DEFAULT=YES,URI="a2.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="g2",NAME="first",DEFAULT=NO,URI="b1.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="g2",NAME="second",DEFAULT=NO,URI="b2.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=1000,AUDIO="g2"
        v2.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2000,AUDIO="g1"
        v1.m3u8
        """
        let master = HLSPlaylist.parseMasterPlaylist(from: input, baseURL: baseURL)
        #expect(master.audioURL(forGroup: "g1")?.lastPathComponent == "a2.m3u8")
        #expect(master.audioURL(forGroup: "g2")?.lastPathComponent == "b1.m3u8")
        #expect(master.bestVariant?.audioGroup == "g1")
    }

    @Test("字节范围请求头不漏算结尾字节")
    func byteRangeHeader() {
        #expect(HLSByteRange(offset: 0, length: 1).headerValue == "bytes=0-0")
        #expect(HLSByteRange(offset: 720, length: 100).headerValue == "bytes=720-819")
        #expect(HLSByteRange(offset: 1000, length: 500).end == 1499)
    }

    @Test("字节范围按长度和偏移解析，省略偏移时接上同地址上一切片结尾")
    func parsesByteRanges() throws {
        let baseURL = try #require(URL(string: "https://origin.example/hls/ep/index.m3u8"))
        let input = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:4
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="720@0"
        #EXTINF:4,
        #EXT-X-BYTERANGE:1000@0
        media.m4s
        #EXTINF:4,
        #EXT-X-BYTERANGE:500
        media.m4s
        #EXTINF:4,
        #EXT-X-BYTERANGE:300
        other.m4s
        #EXT-X-ENDLIST
        """
        let plan = try HLSPlaylist.localPlan(from: input, baseURL: baseURL, prefix: "ep-1")
        #expect(plan.segmentURLs.map(\.absoluteString) == [
            "https://origin.example/hls/ep/media.m4s",
            "https://origin.example/hls/ep/media.m4s",
            "https://origin.example/hls/ep/other.m4s"
        ])
        #expect(plan.segmentByteRanges == [
            HLSByteRange(offset: 0, length: 1000),
            HLSByteRange(offset: 1000, length: 500),
            HLSByteRange(offset: 0, length: 300)
        ] as [HLSByteRange?])
        #expect(plan.segmentFileNames == ["ep-1-seg-00000.m4s", "ep-1-seg-00001.m4s", "ep-1-seg-00002.m4s"])
        #expect(plan.initSegments.count == 1)
        let initSegment = try #require(plan.initSegments.first)
        #expect(initSegment.byteRange == HLSByteRange(offset: 0, length: 720))
        #expect(initSegment.fileName == "ep-1-init.mp4")
        let expected = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:4",
            "#EXT-X-MAP:URI=\"ep-1-init.mp4\"",
            "#EXTINF:4,",
            "ep-1-seg-00000.m4s",
            "#EXTINF:4,",
            "ep-1-seg-00001.m4s",
            "#EXTINF:4,",
            "ep-1-seg-00002.m4s",
            "#EXT-X-ENDLIST"
        ].joined(separator: "\n") + "\n"
        #expect(plan.render() == expected)
        #expect(!plan.render().contains("BYTERANGE"))
    }

    @Test("初始化段带字节范围时按范围解析，省略偏移接着同地址上一段")
    func parsesInitByteRangeContinuation() throws {
        let baseURL = try #require(URL(string: "https://origin.example/hls/ep/index.m3u8"))
        let input = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="720@0"
        #EXTINF:4,
        seg1.m4s
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="100"
        #EXTINF:4,
        seg2.m4s
        #EXT-X-ENDLIST
        """
        let plan = try HLSPlaylist.localPlan(from: input, baseURL: baseURL, prefix: "ep-1")
        #expect(plan.initSegments.map(\.byteRange) == [
            HLSByteRange(offset: 0, length: 720),
            HLSByteRange(offset: 720, length: 100)
        ] as [HLSByteRange?])
        #expect(plan.initSegments.map(\.fileName) == ["ep-1-init-0.mp4", "ep-1-init-1.mp4"])
        #expect(!plan.render().contains("BYTERANGE"))
    }

    @Test("多个初始化段分别落盘并重写各自的 URI，重复的初始化段共用一份")
    func supportsMultipleInitSegments() throws {
        let baseURL = try #require(URL(string: "https://origin.example/hls/ep/index.m3u8"))
        let input = """
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-TARGETDURATION:4
        #EXT-X-MAP:URI="init-a.mp4"
        #EXTINF:4,
        a1.m4s
        #EXT-X-DISCONTINUITY
        #EXT-X-MAP:URI="init-b.mp4"
        #EXTINF:4,
        b1.m4s
        #EXT-X-MAP:URI="init-a.mp4"
        #EXTINF:4,
        a2.m4s
        #EXT-X-ENDLIST
        """
        let plan = try HLSPlaylist.localPlan(from: input, baseURL: baseURL, prefix: "ep-1")
        #expect(plan.initSegments.map(\.fileName) == ["ep-1-init-0.mp4", "ep-1-init-1.mp4"])
        #expect(plan.initSegments.map(\.url.lastPathComponent) == ["init-a.mp4", "init-b.mp4"])
        #expect(plan.segmentFileNames == ["ep-1-seg-00000.m4s", "ep-1-seg-00001.m4s", "ep-1-seg-00002.m4s"])
        let expected = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:4",
            "#EXT-X-MAP:URI=\"ep-1-init-0.mp4\"",
            "#EXTINF:4,",
            "ep-1-seg-00000.m4s",
            "#EXT-X-DISCONTINUITY",
            "#EXT-X-MAP:URI=\"ep-1-init-1.mp4\"",
            "#EXTINF:4,",
            "ep-1-seg-00001.m4s",
            "#EXT-X-MAP:URI=\"ep-1-init-0.mp4\"",
            "#EXTINF:4,",
            "ep-1-seg-00002.m4s",
            "#EXT-X-ENDLIST"
        ].joined(separator: "\n") + "\n"
        #expect(plan.render() == expected)
    }

    @Test("独立音轨离线列表用音轨前缀命名，本地主列表指向视频和音轨两份列表")
    func buildsLocalMasterWithSeparateAudio() throws {
        let baseURL = try #require(URL(string: "https://origin.example/hls/ep/audio.m3u8"))
        let audioText = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:4
        #EXT-X-MAP:URI="init-a.mp4"
        #EXTINF:4,
        a1.m4s
        #EXT-X-ENDLIST
        """
        let plan = try HLSPlaylist.localPlan(from: audioText, baseURL: baseURL, prefix: "ep-3-audio")
        #expect(plan.segmentFileNames == ["ep-3-audio-seg-00000.m4s"])
        #expect(plan.initSegments.map(\.fileName) == ["ep-3-audio-init.mp4"])
        let master = HLSPlaylist.buildLocalMasterPlaylist(
            bandwidth: 2_400_000,
            videoURI: "ep-3-video.m3u8",
            audioURI: "ep-3-audio.m3u8"
        )
        let expected = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"ep-3-audio.m3u8\"",
            "#EXT-X-STREAM-INF:BANDWIDTH=2400000,AUDIO=\"audio\"",
            "ep-3-video.m3u8"
        ].joined(separator: "\n") + "\n"
        #expect(master == expected)
    }

    @Test("普通 TS 列表没有初始化段、不使用字节范围，本地列表保持原有结构")
    func keepsPlainTsPlaylist() throws {
        let baseURL = try #require(URL(string: "https://origin.example/ep/index.m3u8"))
        let input = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:8
        #EXTINF:8,
        00001.ts
        #EXTINF:8,
        00002.ts
        #EXT-X-ENDLIST
        """
        let plan = try HLSPlaylist.localPlan(from: input, baseURL: baseURL, prefix: "ep-2")
        #expect(plan.initSegments.isEmpty)
        #expect(plan.segmentFileNames == ["ep-2-seg-00000.ts", "ep-2-seg-00001.ts"])
        #expect(plan.segmentByteRanges.allSatisfy { $0 == nil })
        #expect(plan.segmentURLs.map(\.absoluteString) == [
            "https://origin.example/ep/00001.ts",
            "https://origin.example/ep/00002.ts"
        ])
        let expected = [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            "#EXT-X-TARGETDURATION:8",
            "#EXTINF:8,",
            "ep-2-seg-00000.ts",
            "#EXTINF:8,",
            "ep-2-seg-00001.ts",
            "#EXT-X-ENDLIST"
        ].joined(separator: "\n") + "\n"
        #expect(plan.render() == expected)
    }

    @Test("加密播放列表仍然拒绝下载")
    func rejectsEncryptedPlaylist() throws {
        let baseURL = try #require(URL(string: "https://origin.example/ep/index.m3u8"))
        let input = """
        #EXTM3U
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x01
        #EXTINF:8,
        00001.ts
        #EXT-X-ENDLIST
        """
        #expect(throws: DownloadEngineError.encrypted) {
            _ = try HLSPlaylist.localPlan(from: input, baseURL: baseURL)
        }
    }
}
