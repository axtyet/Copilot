import Foundation
import dnssd

/// A DNS server on loopback that asks the system over the device's own network. Inside a running
/// tunnel the system names only the tunnel's resolver, so the network's servers cannot be read,
/// but a query from the extension still goes to them, whichever network the device is on.
/// It listens on ::1: in an extension, a socket bound to 0.0.0.0 as the Core's are cannot send
/// to 127.0.0.1 once connected.
final class SystemResolver: @unchecked Sendable {
    private static let timeout: TimeInterval = 5
    private static let maxMessage = 4096
    private let queue = DispatchQueue(label: "tunnel.dns")
    private var source: DispatchSourceRead?
    private var queries: Set<Query> = []
    let address: String

    init() throws {
        let fd = socket(AF_INET6, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw CoreError("dns socket: \(String(cString: strerror(errno)))") }
        var local = sockaddr_in6()
        local.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        local.sin6_family = sa_family_t(AF_INET6)
        local.sin6_addr = in6addr_loopback
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let bound = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            let reason = String(cString: strerror(errno))
            close(fd)
            throw CoreError("dns socket: \(reason)")
        }
        address = "[::1]:\(UInt16(bigEndian: local.sin6_port))"
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.receive(fd) }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func stop() {
        queue.async { [self] in
            source?.cancel()
            source = nil
            queries.forEach { $0.cancel() }
            queries.removeAll()
        }
    }

    private func receive(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: Self.maxMessage)
        while true {
            var peer = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let count = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buffer, buffer.count, 0, $0, &length)
                }
            }
            guard count > 0 else { return }
            guard let question = Question(Array(buffer[..<count])) else { continue }
            let query = Query(question)
            queries.insert(query)
            query.start(on: queue, timeout: Self.timeout) { [weak self] reply in
                guard let self, self.source != nil else { return }
                self.queries.remove(query)
                withUnsafePointer(to: &peer) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        _ = sendto(fd, reply, reply.count, 0, $0, length)
                    }
                }
            }
        }
    }
}

/// The one question of a DNS message.
private struct Question {
    static let headerLength = 12
    let id: ArraySlice<UInt8>
    let recursionDesired: UInt8
    let wire: ArraySlice<UInt8>
    let name: String
    let type: UInt16
    let klass: UInt16

    init?(_ message: [UInt8]) {
        guard message.count > Self.headerLength, message[2] & 0xF8 == 0, message[4] == 0, message[5] == 1 else {
            return nil
        }
        var name = ""
        var offset = Self.headerLength
        while true {
            guard offset < message.count else { return nil }
            let length = Int(message[offset])
            offset += 1
            if length == 0 { break }
            guard length < 64, offset + length <= message.count else { return nil }
            for byte in message[offset..<offset + length] { name += Self.escaped(byte) }
            name += "."
            offset += length
        }
        guard offset + 4 <= message.count else { return nil }
        id = message[..<2]
        recursionDesired = message[2] & 1
        wire = message[Self.headerLength..<offset + 4]
        self.name = name.isEmpty ? "." : name
        type = UInt16(message[offset]) << 8 | UInt16(message[offset + 1])
        klass = UInt16(message[offset + 2]) << 8 | UInt16(message[offset + 3])
    }

    private static func escaped(_ byte: UInt8) -> String {
        switch byte {
        case UInt8(ascii: "."), UInt8(ascii: "\\"): return "\\" + String(UnicodeScalar(byte))
        case 0x21...0x7E: return String(UnicodeScalar(byte))
        default: return String(format: "\\%03d", byte)
        }
    }
}

private final class Query: Hashable {
    private enum Code: UInt8 { case success = 0, failure = 2, noName = 3 }
    private let question: Question
    private var ref: DNSServiceRef?
    private var records: [UInt8] = []
    private var count: UInt16 = 0
    private var finish: (([UInt8]) -> Void)?

    init(_ question: Question) { self.question = question }

    static func == (left: Query, right: Query) -> Bool { left === right }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    /// The caller holds the query until `finish` runs or it cancels it, both on `queue`.
    func start(on queue: DispatchQueue, timeout: TimeInterval, finish: @escaping ([UInt8]) -> Void) {
        self.finish = finish
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = DNSServiceQueryRecord(
            &ref, DNSServiceFlags(kDNSServiceFlagsReturnIntermediates), 0, question.name, question.type, question.klass,
            { _, flags, _, error, _, type, _, length, data, ttl, context in
                guard let context else { return }
                Unmanaged<Query>.fromOpaque(context).takeUnretainedValue()
                    .receive(flags, error, type, UnsafeRawBufferPointer(start: data, count: data == nil ? 0 : Int(length)), ttl)
            }, context)
        guard error == kDNSServiceErr_NoError, let ref, DNSServiceSetDispatchQueue(ref, queue) == kDNSServiceErr_NoError else {
            return end(.failure)
        }
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.end(.failure) }
    }

    func cancel() {
        finish = nil
        if let ref { DNSServiceRefDeallocate(ref) }
        ref = nil
    }

    private func receive(
        _ flags: DNSServiceFlags, _ error: DNSServiceErrorType, _ type: UInt16, _ data: UnsafeRawBufferPointer, _ ttl: UInt32
    ) {
        switch Int(error) {
        case kDNSServiceErr_NoError:
            // An alias on the way is left out: every answer is written under the name asked for.
            guard type == question.type else { return }
            append(type, data, ttl)
            if flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 { end(.success) }
        case kDNSServiceErr_NoSuchRecord: end(.success)
        case kDNSServiceErr_NoSuchName: end(.noName)
        default: end(.failure)
        }
    }

    private func append(_ type: UInt16, _ data: UnsafeRawBufferPointer, _ ttl: UInt32) {
        records += [0xC0, UInt8(Question.headerLength)]
        records += Self.bytes(type) + Self.bytes(question.klass) + Self.bytes(ttl) + Self.bytes(UInt16(data.count))
        records += data
        count += 1
    }

    private func end(_ code: Code) {
        guard let finish else { return }
        cancel()
        var reply = Array(question.id)
        reply += [0x80 | question.recursionDesired, 0x80 | code.rawValue, 0, 1]
        reply += Self.bytes(count) + [0, 0, 0, 0]
        finish(reply + question.wire + records)
    }

    private static func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian, Array.init)
    }
}
