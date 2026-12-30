import Foundation
import Security

struct Key: Codable, Equatable { var key = "", secret = "" }
struct Zone { var id = "" }

/// The services that can list every record of a domain, which DNS itself can't. They are only ever read.
enum Provider: String, Codable, CaseIterable, Identifiable {
    case porkbun = "Porkbun", cloudflare = "Cloudflare"
    var id: String { rawValue }

    /// Who runs the DNS of a domain, going by its name servers.
    static func running(_ nameServers: [String]) -> Provider? {
        guard !nameServers.isEmpty else { return nil }
        return allCases.first { p in nameServers.allSatisfy { $0.hasSuffix(p == .porkbun ? ".ns.porkbun.com" : ".ns.cloudflare.com") } }
    }

    /// The domains in the account.
    func zones(_ key: Key, _ session: URLSession) async throws -> [String: Zone] {
        var all: [String: Zone] = [:]
        switch self {
        case .porkbun:
            struct Page: Decodable { struct D: Decodable { let domain: String }; let domains: [D] }
            var start = 0
            while true {
                let p: Page = try await get("https://api.porkbun.com/api/json/v3/domain/listAll?start=\(start)", key, session)
                for d in p.domains { all[d.domain.lowercased()] = Zone() }
                start += p.domains.count
                if p.domains.count < 1000 { return all }
            }
        case .cloudflare:
            struct Z: Decodable { let id: String, name: String }
            for z: Z in try await pages("https://api.cloudflare.com/client/v4/zones?per_page=50", key, session) { all[z.name.lowercased()] = Zone(id: z.id) }
            return all
        }
    }

    /// Every record of a domain, as "photos.example.com A" -> its values.
    func records(_ domain: String, _ zone: Zone, _ key: Key, _ session: URLSession) async throws -> [String: [String]] {
        var all: [String: [String]] = [:]
        func add(_ name: String, _ type: String, _ value: String) { all["\(name.lowercased()) \(type)", default: []].append(value) }
        switch self {
        case .porkbun:
            struct R: Decodable { let name: String, type: String, content: String; let prio: Loose? }
            struct Page: Decodable { let records: [R] }
            let p: Page = try await get("https://api.porkbun.com/api/json/v3/dns/retrieve/\(domain)", key, session)
            for r in p.records { add(r.name, r.type, (["MX", "SRV"].contains(r.type) ? "\(r.prio?.text ?? "0") " : "") + r.content) }
        case .cloudflare:
            struct R: Decodable { let name: String, type: String, content: String?; let proxied: Bool?; let priority: Loose? }
            for r: R in try await pages("https://api.cloudflare.com/client/v4/zones/\(zone.id)/dns_records?per_page=100", key, session) {
                add(r.name, r.type, (r.priority.map { "\($0.text) " } ?? "") + (r.content ?? "") + (r.proxied == true ? " (proxied)" : ""))
            }
        }
        return all.mapValues { $0.sorted() }
    }

    private func pages<T: Decodable>(_ url: String, _ key: Key, _ session: URLSession) async throws -> [T] {
        var all: [T] = [], n = 1
        while true {
            let p: Paged<T> = try await get("\(url)&page=\(n)", key, session)
            all += p.result
            if n >= p.result_info?.total_pages ?? 1 { return all }
            n += 1
        }
    }

    private func get<T: Decodable>(_ url: String, _ key: Key, _ session: URLSession) async throws -> T {
        var r = URLRequest(url: URL(string: url)!)
        r.setValue("Moorenest", forHTTPHeaderField: "User-Agent")
        switch self {
        case .porkbun: r.setValue(key.key, forHTTPHeaderField: "X-API-Key"); r.setValue(key.secret, forHTTPHeaderField: "X-Secret-API-Key")
        case .cloudflare: r.setValue("Bearer \(key.key)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let f = try? JSONDecoder().decode(Failure.self, from: data)
            if f?.code == "API_ACCESS_DISABLED" {
                throw DNSError("Your \(rawValue) key works, but \(rawValue) says API access is off for this domain. Turn it on there, then click Check Now.", isAccessOff: true)
            }
            throw DNSError("\(rawValue): \(f?.message ?? f?.errors?.first?.message ?? "no answer")")
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw DNSError("\(rawValue) sent something Moorenest can't read") }
    }

    /// A number that some answers send as text.
    struct Loose: Decodable {
        let text: String
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            text = try (try? c.decode(Int.self)).map(String.init) ?? c.decode(String.self)
        }
    }
}

private struct Paged<T: Decodable>: Decodable { struct Info: Decodable { let total_pages: Int? }; let result: [T]; let result_info: Info? }
private struct Failure: Decodable { struct E: Decodable { let message: String }; let message: String?; let code: String?; let errors: [E]? }

/// Keys are only kept in the login keychain, all in one item, so that macOS asks about them once.
enum Keychain {
    /// Per profile, per service.
    typealias All = [String: [String: Key]]
    private static func item(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.pislop.moorenest", kSecAttrAccount: name]
    }
    private static func read<T: Decodable>(_ name: String) throws -> T? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item(name).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let d = found as? Data, let v = try? JSONDecoder().decode(T.self, from: d) else {
            throw DNSError("Moorenest can't read its keys from the keychain (\(status)). Open it again and choose Always Allow.")
        }
        return v
    }
    static func load() throws -> All {
        if let all: All = try read("keys") { return all }
        // Before there were profiles, each service had an item of its own.
        var old: [String: Key] = [:]
        for p in Provider.allCases { if let k: Key = try read(p.rawValue) { old[p.rawValue] = k } }
        guard !old.isEmpty else { return [:] }
        try save([Saved.first: old])
        for p in old.keys { SecItemDelete(item(p) as CFDictionary) }
        return [Saved.first: old]
    }
    static func save(_ all: All) throws {
        let data = [kSecValueData: try JSONEncoder().encode(all)] as [CFString: Any]
        var status = SecItemUpdate(item("keys") as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item("keys").merging(data) { $1 }.merging([kSecAttrLabel: "Moorenest"]) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw DNSError("The keys couldn't be saved in the keychain (\(status))") }
    }
}
