import Foundation

/// The kinds of record that are watched, with their numbers in the DNS protocol.
enum Kind: UInt16, CaseIterable {
    case soa = 6, ns = 2, a = 1, aaaa = 28, cname = 5, mx = 15, txt = 16, caa = 257
    var label: String { self == .soa ? "Version" : String(describing: self).uppercased() }
    /// A CNAME is not asked for: it comes with the answer for A.
    static let asked: [Kind] = [.a, .aaaa, .ns, .mx, .txt, .caa]
}

struct DNSError: LocalizedError {
    let errorDescription: String?
    /// The account works, but it doesn't let keys read this domain.
    var isAccessOff = false
    init(_ s: String, isAccessOff: Bool = false) { errorDescription = s; self.isAccessOff = isAccessOff }
}

/// DNS messages as in RFC 1035, sent over HTTPS (RFC 8484).
enum DNS {
    static func query(_ name: String, _ kind: Kind) -> Data {
        var d = Data([0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0])
        for label in name.split(separator: ".") { d.append(UInt8(label.utf8.count)); d.append(contentsOf: label.utf8) }
        d.append(contentsOf: [0, UInt8(kind.rawValue >> 8), UInt8(kind.rawValue & 255), 0, 1])
        return d
    }

    /// The records that belong to `name` itself: what a CNAME points at has its own owner and is left out.
    static func parse(_ data: Data, name: String, kind: Kind) throws -> [Kind: [String]] {
        var r = Reader(bytes: [UInt8](data))
        _ = try r.u16()
        let flags = try r.u16(), questions = try r.u16(), answers = try r.u16()
        r.at += 4
        guard flags & 0x8000 != 0, questions == 1 else { throw DNSError("The answer is not a DNS answer") }
        let asked = try r.name(), type = try r.u16()
        r.at += 2
        guard asked.lowercased() == name, type == kind.rawValue else { throw DNSError("The answer is for another question") }
        // 3 is "no such name": a real answer, without records.
        guard [0, 3].contains(flags & 15), flags & 0x0200 == 0 else { throw DNSError("The DNS server reported error \(flags & 15)") }
        var found: [Kind: Set<String>] = [kind: []]
        if kind == .a { found[.cname] = [] }
        for _ in 0..<answers {
            let owner = try r.name(), type = try r.u16(), cls = try r.u16()
            r.at += 4
            let length = Int(try r.u16()), end = r.at + length
            guard end <= r.bytes.count else { throw DNSError("The answer is cut off") }
            if cls == 1, owner.lowercased() == name, let k = Kind(rawValue: type), found[k] != nil {
                found[k]!.insert(try value(k, &r, end))
            }
            r.at = end
        }
        return found.mapValues { $0.sorted() }
    }

    private static func value(_ kind: Kind, _ r: inout Reader, _ end: Int) throws -> String {
        switch kind {
        case .a: return try r.take(4, end).map(String.init).joined(separator: ".")
        case .aaaa:
            var raw = try r.take(16, end), text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &raw, &text, socklen_t(text.count)) != nil else { throw DNSError("An address can't be read") }
            return String(cString: text)
        case .ns, .cname: return try r.name().lowercased()
        case .mx: let order = try r.u16(); return "\(order) \(try r.name().lowercased())"
        // Only the number that DNS services raise with every edit: it tells that something changed, also under a name nobody asked for.
        case .soa: _ = try r.name(); _ = try r.name(); return String(try r.take(4, end).reduce(0) { $0 << 8 | UInt32($1) })
        case .txt:
            var all: [UInt8] = []
            while r.at < end { let n = Int(try r.take(1, end)[0]); all += try r.take(n, end) }
            return printable(all)
        case .caa:
            let flag = try r.take(1, end)[0], n = Int(try r.take(1, end)[0]), tag = try r.take(n, end)
            return "\(flag) \(printable(tag)) \"\(printable(try r.take(end - r.at, end)))\""
        }
    }

    /// Control characters and broken text are shown as \x00, so that two different values never look the same.
    private static func printable(_ b: [UInt8]) -> String {
        if let s = String(validatingUTF8: b.map { CChar(bitPattern: $0) } + [0]), !b.contains(where: { $0 < 32 || $0 == 127 }) { return s }
        return b.map { $0 >= 32 && $0 < 127 ? String(UnicodeScalar($0)) : String(format: "\\x%02x", $0) }.joined()
    }

    struct Reader {
        let bytes: [UInt8]
        var at = 0
        mutating func take(_ n: Int, _ end: Int) throws -> [UInt8] {
            guard n >= 0, at + n <= min(end, bytes.count) else { throw DNSError("The answer is cut off") }
            defer { at += n }
            return Array(bytes[at..<at + n])
        }
        mutating func u16() throws -> UInt16 { let b = try take(2, bytes.count); return UInt16(b[0]) << 8 | UInt16(b[1]) }
        mutating func name() throws -> String {
            var labels: [String] = [], back: Int?, jumps = 0
            while true {
                let n = Int(try take(1, bytes.count)[0])
                if n == 0 { break }
                if n & 0xC0 == 0xC0 {
                    let low = Int(try take(1, bytes.count)[0])
                    if back == nil { back = at }
                    jumps += 1
                    guard jumps < 64 else { throw DNSError("The answer goes round in circles") }
                    at = (n & 0x3F) << 8 | low
                } else {
                    guard n < 64 else { throw DNSError("A name can't be read") }
                    labels.append(DNS.printable(try take(n, bytes.count)))
                }
            }
            if let back { at = back }
            return labels.isEmpty ? "." : labels.joined(separator: ".")
        }
    }

    /// "https://WWW.example.com/x" -> "www.example.com". Nil if it isn't a domain name.
    static func clean(_ typed: String) -> String? {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        s = String(s.prefix { !"/:?#".contains($0) })
        if s.hasSuffix(".") { s.removeLast() }
        // Names in other scripts get the form DNS uses (xn--…).
        guard !s.isEmpty, !s.contains("%"), let host = URLComponents(string: "https://\(s)")?.encodedHost?.lowercased() else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_")
        guard labels.count > 1, host.utf8.count <= 253, labels.allSatisfy({ (1...63).contains($0.count) && $0.allSatisfy(allowed.contains) }),
              labels.last!.contains(where: \.isLetter) else { return nil }
        return host
    }
}

/// Two public resolvers. HTTPS means that a network in between can't change what they say.
/// By address, which their certificates cover: some networks don't let you look up their names.
enum Resolver: String, CaseIterable {
    case cloudflare = "https://1.1.1.1/dns-query", google = "https://8.8.8.8/dns-query"
    var other: Resolver { self == .cloudflare ? .google : .cloudflare }

    func ask(_ name: String, _ kind: Kind, _ session: URLSession) async throws -> [Kind: [String]] {
        var r = URLRequest(url: URL(string: rawValue)!)
        r.httpMethod = "POST"
        r.httpBody = DNS.query(name, kind)
        r.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
        r.setValue("application/dns-message", forHTTPHeaderField: "Accept")
        r.setValue("Moorenest", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw DNSError("The DNS server didn't answer") }
        return try DNS.parse(data, name: name, kind: kind)
    }

    /// Stands in for the network in the checks.
    nonisolated(unsafe) static var testing: AnyClass?

    /// One connection per server, nothing kept on disk.
    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 15; c.timeoutIntervalForResource = 30
        c.httpMaximumConnectionsPerHost = 1
        c.protocolClasses = (testing.map { [$0] } ?? []) + (c.protocolClasses ?? [])
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }
}

/// Keys go to the address they are meant for and nowhere else.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
