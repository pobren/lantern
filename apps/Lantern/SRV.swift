// Finds a domain's JMAP server from its _jmap._tcp SRV record (RFC 8620 2.2), the way Faivelo and other hosts
// point a customer's own domain at their server: _jmap._tcp.example.com SRV 0 1 443 mx.faivelo.com. Asked of the
// device's own DNS, like any other lookup, so the domain goes nowhere else.

import Foundation
import dnssd

enum SRV {
    /// The session addresses named by the domain's _jmap._tcp records, best first. Empty if there are none, or if
    /// DNS doesn't answer within a few seconds.
    static func jmapSessions(for domain: String) async -> [String] {
        let records = await lookup("_jmap._tcp." + domain)
        return records
            .sorted { ($0.priority, -Int($0.weight)) < ($1.priority, -Int($1.weight)) }
            .compactMap { r in
                // A target of "." means the service is deliberately not offered (RFC 2782).
                guard !r.target.isEmpty, r.target != "." else { return nil }
                let host = r.target.hasSuffix(".") ? String(r.target.dropLast()) : r.target
                return r.port == 443 ? "https://\(host)/.well-known/jmap" : "https://\(host):\(r.port)/.well-known/jmap"
            }
    }

    struct Record { let priority: UInt16; let weight: UInt16; let port: UInt16; let target: String }

    private final class Box: @unchecked Sendable {
        var records: [Record] = []
        var answered = false
    }

    private static func lookup(_ name: String) async -> [Record] {
        await withCheckedContinuation { (done: CheckedContinuation<[Record], Never>) in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: query(name)) }
        }
    }

    /// Blocking: asks DNS and waits up to three seconds for the answers.
    private static func query(_ name: String) -> [Record] {
        let box = Box()
        var ref: DNSServiceRef?
        let context = Unmanaged.passUnretained(box).toOpaque()
        let callback: DNSServiceQueryRecordReply = { _, flags, _, error, _, _, _, length, rdata, _, context in
            guard let context else { return }
            let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            // No such record also arrives here, as an error: that's an answer too.
            if flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 { box.answered = true }
            guard error == kDNSServiceErr_NoError, let rdata else { return }
            if let r = SRV.parse(Data(bytes: rdata, count: Int(length))) { box.records.append(r) }
        }
        let err = DNSServiceQueryRecord(&ref, 0, 0, name, UInt16(kDNSServiceType_SRV), UInt16(kDNSServiceClass_IN), callback, context)
        guard err == kDNSServiceErr_NoError, let ref else { return [] }
        defer { DNSServiceRefDeallocate(ref) }
        let socket = DNSServiceRefSockFD(ref)
        let deadline = Date().addingTimeInterval(3)
        // Read answers until the first batch is in (the reply flags say more are coming) or time runs out.
        while Date() < deadline {
            var fds = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
            let wait = Int32(max(0, deadline.timeIntervalSinceNow) * 1000)
            guard poll(&fds, 1, wait) > 0 else { break }
            guard DNSServiceProcessResult(ref) == kDNSServiceErr_NoError else { break }
            if box.answered { break }
        }
        return box.records
    }

    /// SRV record data: priority, weight, port (two bytes each) then the target as DNS labels.
    static func parse(_ data: Data) -> Record? {
        let b = [UInt8](data)
        guard b.count >= 7 else { return nil }
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) << 8 | UInt16(b[i + 1]) }
        var labels: [String] = []
        var i = 6
        while i < b.count {
            let n = Int(b[i])
            if n == 0 { break }
            guard n < 64, i + 1 + n <= b.count else { return nil }   // SRV targets are never compressed
            labels.append(String(decoding: b[(i + 1)..<(i + 1 + n)], as: UTF8.self))
            i += 1 + n
        }
        return Record(priority: u16(0), weight: u16(2), port: u16(4), target: labels.isEmpty ? "." : labels.joined(separator: "."))
    }
}
