import Foundation

/// Builds a one-line diagnostic summary from a jktcp pcap capture (linktype
/// 101, raw IPv6/IPv4 packets). Used after an upload fails so the exported
/// install log shows whether the device kept acknowledging data, how many
/// retransmissions happened, and which receive window the device advertised.
///
/// The summary is intentionally technical and untranslated (numbers, flags and
/// offsets only) so it reads the same in every language.
enum UploadPcapSummary {
    private struct TcpPacket {
        let time: Double
        let sourcePort: UInt16
        let destinationPort: UInt16
        let seq: UInt32
        let ack: UInt32
        let flags: UInt8
        let window: UInt16
        let payloadLength: Int
    }

    private final class Flow {
        var packetCount = 0
        var byteCount = 0
        var payloadBytes: [UInt16: Int] = [:]
        var payloadSegments: [UInt16: Int] = [:]
        var lastWindow: [UInt16: UInt16] = [:]
        var zeroWindows: [UInt16: Int] = [:]
        var dataSeqs = Set<UInt64>()
        var retransmissions = 0
        var tail: [TcpPacket] = []

        func record(_ packet: TcpPacket, size: Int, tailLimit: Int) {
            packetCount += 1
            byteCount += size
            lastWindow[packet.sourcePort] = packet.window
            if packet.window == 0 {
                zeroWindows[packet.sourcePort, default: 0] += 1
            }
            if packet.payloadLength > 0 {
                payloadBytes[packet.sourcePort, default: 0] += packet.payloadLength
                payloadSegments[packet.sourcePort, default: 0] += 1
                let key = UInt64(packet.sourcePort) << 32 | UInt64(packet.seq)
                if !dataSeqs.insert(key).inserted {
                    retransmissions += 1
                }
            }
            tail.append(packet)
            if tail.count > tailLimit {
                tail.removeFirst(tail.count - tailLimit)
            }
        }
    }

    static func summarize(url: URL, tailCount: Int = 8) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 24 else {
            return nil
        }
        let bytes = [UInt8](data)
        guard leU32(bytes, 0) == 0xa1b2c3d4 else { return nil }

        var offset = 24
        var totalPackets = 0
        var totalBytes = 0
        var flows: [String: Flow] = [:]
        var firstTimestamp: Double?

        while offset + 16 <= bytes.count {
            let tsSec = leU32(bytes, offset)
            let inclLen = Int(leU32(bytes, offset + 8))
            offset += 16
            guard inclLen > 0, offset + inclLen <= bytes.count else { break }
            let packet = Array(bytes[offset..<(offset + inclLen)])
            offset += inclLen
            totalPackets += 1
            totalBytes += inclLen
            // jktcp writes `as_micros() % 1e9` into the pcap usec field, so it is
            // not a real microsecond value; use whole seconds only.
            let stamp = Double(tsSec)
            if firstTimestamp == nil { firstTimestamp = stamp }
            guard let tcp = parseTcp(packet: packet, time: stamp - (firstTimestamp ?? stamp)) else {
                continue
            }
            let key = "\(min(tcp.sourcePort, tcp.destinationPort))-\(max(tcp.sourcePort, tcp.destinationPort))"
            let flow = flows[key] ?? Flow()
            flow.record(tcp, size: inclLen, tailLimit: tailCount)
            flows[key] = flow
        }

        guard let main = flows.values.max(by: { $0.byteCount < $1.byteCount }) else { return nil }
        let senderPort = main.payloadBytes.max(by: { $0.value < $1.value })?.key
        var receiverPort: UInt16?
        if let senderPort {
            receiverPort = main.lastWindow.keys.first(where: { $0 != senderPort })
        }
        let senderText = senderPort.map { String($0) } ?? "?"
        let receiverText = receiverPort.map { String($0) } ?? "?"
        let dataSegments = senderPort.flatMap { main.payloadSegments[$0] } ?? 0
        let peerWindow = receiverPort.flatMap { main.lastWindow[$0] } ?? 0
        let peerZero = receiverPort.flatMap { main.zeroWindows[$0] } ?? 0
        let totalSeconds = max(0, main.tail.last?.time ?? 0)

        var text = "总包 \(totalPackets) / \(megabytes(totalBytes))"
        text += "；主连接 \(senderText)→\(receiverText) 包 \(main.packetCount) / \(megabytes(main.byteCount))"
        text += "；数据段 \(dataSegments) 重传 \(main.retransmissions) 零窗口 \(peerZero) 末窗 \(peerWindow)"
        text += "；跨度 \(String(format: "%.0f", totalSeconds))s"
        let tailText = main.tail.map { packet -> String in
            let arrow = packet.sourcePort == senderPort ? "→" : "←"
            return "\(arrow)t\(String(format: "%.0f", packet.time)) len\(packet.payloadLength) seq\(packet.seq) ack\(packet.ack) win\(packet.window) \(flagText(packet.flags))"
        }.joined(separator: " | ")
        text += "；末包 \(tailText)"
        return text
    }

    private static func megabytes(_ bytes: Int) -> String {
        String(format: "%.1fMB", Double(bytes) / 1_048_576)
    }

    private static func flagText(_ flags: UInt8) -> String {
        var text = ""
        if flags & 0x02 != 0 { text += "S" }
        if flags & 0x10 != 0 { text += "A" }
        if flags & 0x08 != 0 { text += "P" }
        if flags & 0x01 != 0 { text += "F" }
        if flags & 0x04 != 0 { text += "R" }
        return text.isEmpty ? "-" : text
    }

    private static func parseTcp(packet: [UInt8], time: Double) -> TcpPacket? {
        guard packet.count >= 20 else { return nil }
        let version = packet[0] >> 4
        var transport: Int
        var ipPayloadLength: Int
        if version == 6 {
            guard packet.count >= 40, packet[6] == 6 else { return nil }
            transport = 40
            ipPayloadLength = Int(packet[4]) << 8 | Int(packet[5])
        } else if version == 4 {
            let ihl = Int(packet[0] & 0x0f) * 4
            guard ihl >= 20, packet.count >= ihl, packet[9] == 6 else { return nil }
            transport = ihl
            ipPayloadLength = max(0, (Int(packet[2]) << 8 | Int(packet[3])) - ihl)
        } else {
            return nil
        }
        guard packet.count >= transport + 20 else { return nil }
        let sourcePort = beU16(packet, transport)
        let destinationPort = beU16(packet, transport + 2)
        let seq = beU32(packet, transport + 4)
        let ack = beU32(packet, transport + 8)
        let dataOffset = Int(packet[transport + 12] >> 4) * 4
        let flags = packet[transport + 13]
        let window = beU16(packet, transport + 14)
        let payloadLength = max(0, ipPayloadLength - dataOffset)
        return TcpPacket(time: time, sourcePort: sourcePort, destinationPort: destinationPort,
                         seq: seq, ack: ack, flags: flags, window: window,
                         payloadLength: payloadLength)
    }

    private static func leU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }

    private static func beU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    private static func beU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24
            | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8
            | UInt32(bytes[offset + 3])
    }
}
