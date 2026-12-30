import AppKit
import Network
import ServiceManagement
import UserNotifications

struct Change: Codable, Equatable {
    /// `record` is a name and a type: "photos.example.com A".
    var date: Date, domain: String, record: String, old: [String], new: [String]
    /// The record is back to what you know.
    var isBack: Bool
}

/// Per record ("photos.example.com A"): the values you accepted, the ones seen last, and a difference that isn't certain yet.
struct Records: Codable, Equatable {
    var known: [String: [String]] = [:], seen: [String: [String]] = [:], pending: [String: [String]] = [:]
    var isChanged: Bool { seen.contains { known[$0.key] ?? [] != $0.value } }

    /// Takes in one answer. Returns a change once: when it is confirmed, or when two checks in a row say the same.
    mutating func observe(_ record: String, _ values: [String], confirmed: Bool, domain: String, at date: Date) -> Change? {
        guard let old = seen[record] else { known[record] = values; seen[record] = values; return nil }
        if old == values { pending[record] = nil; return nil }
        guard confirmed || pending[record] == values else { pending[record] = values; return nil }
        pending[record] = nil
        seen[record] = values
        return Change(date: date, domain: domain, record: record, old: old, new: values, isBack: known[record] ?? [] == values)
    }

    /// Takes in a complete list: what isn't in it is gone, and what wasn't there before is new.
    mutating func observe(all list: [String: [String]], domain: String, at date: Date) -> [Change] {
        Set(seen.keys).union(list.keys).sorted().compactMap { r in
            if seen[r] == nil { seen[r] = [] }
            return observe(r, list[r] ?? [], confirmed: true, domain: domain, at: date)
        }
    }
    mutating func accept() { known = seen; pending = [:] }
}

struct Domain: Codable, Equatable, Identifiable {
    var id: String { name }
    let name: String
    /// Subdomains you added, for a domain without a complete list.
    var hosts: [String] = []
    /// What public DNS says. With a complete list that is only the name servers.
    var dns = Records()
    /// Every record, as the account of `source` lists them.
    var listing: Records?, source: Provider?
    /// Why a connected account can't list this domain.
    var trouble: String?
    var isChanged: Bool { dns.isChanged || listing?.isChanged == true }

    /// Names that many domains have. "*" is the record that answers for every name without one of its own.
    static let usual = ["*", "www", "_dmarc"]
    var questions: [(host: String, kind: Kind)] {
        if listing != nil { return [] }
        return ([.a, .aaaa, .mx, .txt, .caa, .soa] as [Kind]).map { (name, $0) }
            + hosts.flatMap { h in Kind.asked.map { (h, $0) } }
            // Where the proof for a certificate is put. Somebody who asks for one in your name needs it too.
            + ([name] + hosts).map { ("_acme-challenge.\($0)", .txt) }.filter { !hosts.contains($0.0) }
            + Self.usual.map { "\($0).\(name)" }.filter { !hosts.contains($0) }.flatMap { h in ([.a, .aaaa, .mx, .txt] as [Kind]).map { (h, $0) } }
    }

    /// Whether an answer about this name is still wanted: subdomains can be removed during a check.
    func asks(_ host: String) -> Bool { host == name || questions.contains { $0.host == host } }

    struct Row: Identifiable, Equatable { var id: String { host + type }; let host, type: String; let old, new: [String] }
    /// What the window shows: the domain itself first ("@"), then its subdomains.
    var rows: [Row] {
        func rows(_ r: Records) -> [Row] {
            r.seen.keys.compactMap { k in
                let p = k.split(separator: " ").map(String.init), old = r.known[k] ?? [], new = r.seen[k]!
                guard p.count == 2, !old.isEmpty || !new.isEmpty else { return nil }
                // A usual name that only repeats the answer of "*" has no record of its own.
                let wild = "*.\(name) \(p[1])"
                if listing == nil, !hosts.contains(p[0]), Self.usual.dropFirst().contains(where: { p[0] == "\($0).\(name)" }),
                   r.seen[wild] == new, r.known[wild] ?? [] == old { return nil }
                return Row(host: p[0] == name ? "@" : p[0].hasSuffix("." + name) ? String(p[0].dropLast(name.count + 1)) : p[0], type: p[1], old: old, new: new)
            }
        }
        let order = Kind.allCases.map(\.label)
        // Name servers can be in both; public DNS decides where the domain really points.
        let list = rows(dns) + (listing.map(rows) ?? []).filter { !($0.host == "@" && $0.type == "NS") }
        return list.sorted { ($0.host == "@" ? "" : $0.host, order.firstIndex(of: $0.type) ?? 99, $0.type) < ($1.host == "@" ? "" : $1.host, order.firstIndex(of: $1.type) ?? 99, $1.type) }
    }
}

/// A group of domains with accounts of its own, such as yours or those of a client.
struct ProfileData: Codable, Equatable {
    var id: String, name: String
    var domains: [Domain] = [], log: [Change] = []
    /// Domains you removed, so that an account doesn't bring them back.
    var ignored: [String] = []
}

struct Saved: Codable, Equatable {
    static let first = "main"
    var profiles = [ProfileData(id: first, name: "My domains")], current = first, minutes = 15
    /// The addresses of the two DNS services, if they aren't the usual ones.
    var resolvers: [String]?

    init(profiles: [ProfileData]? = nil) { if let profiles { self.profiles = profiles; current = profiles[0].id } }
    init(from d: Decoder) throws {
        enum Old: String, CodingKey { case domains, log, ignored }
        let c = try d.container(keyedBy: CodingKeys.self)
        minutes = try c.decode(Int.self, forKey: .minutes)
        resolvers = try? c.decodeIfPresent([String].self, forKey: .resolvers)
        if c.contains(.profiles) {
            profiles = try c.decode([ProfileData].self, forKey: .profiles)
            current = try c.decode(String.self, forKey: .current)
            guard !profiles.isEmpty else { throw DNSError("No profiles") }
            if !profiles.contains(where: { $0.id == current }) { current = profiles[0].id }
        } else {        // from before there were profiles
            let o = try d.container(keyedBy: Old.self)
            profiles[0].domains = try o.decode([Domain].self, forKey: .domains)
            profiles[0].log = try o.decode([Change].self, forKey: .log)
            profiles[0].ignored = try o.decode([String].self, forKey: .ignored)
        }
    }
}

@MainActor final class Profile: ObservableObject, Identifiable {
    nonisolated let id: String
    @Published var data: ProfileData
    @Published fileprivate(set) var keys: [Provider: Key] = [:]
    @Published var entry: [Provider: Key] = [:]
    @Published var accountProblem: [Provider: String] = [:]
    // What the window is doing. Kept here because @State needs a macro that only comes with Xcode.
    @Published var typed = ""
    @Published var wrong: String?
    @Published var removing: String?
    /// Domains without a full answer in the last check, and the last check of just one.
    @Published fileprivate(set) var unanswered: Set<String> = []
    @Published fileprivate(set) var checkedOne: (name: String, at: Date)?
    fileprivate weak var watch: Watch?
    var isChanged: Bool { data.domains.contains(where: \.isChanged) }

    init(_ d: ProfileData, _ w: Watch) { id = d.id; data = d; watch = w }

    // MARK: Checking

    private struct Found: Sendable { let domain: String, host: String, kind: Kind, records: [Kind: [String]]?, from: Resolver }

    /// Checks every domain of this profile, or just one. Returns what could not be checked.
    func check(_ session: URLSession, at now: Date, only: String? = nil) async -> [String] {
        let servers = watch?.resolvers ?? Resolver.usual
        func wanted() -> [Domain] { data.domains.filter { only == nil || $0.name == only } }
        var failed: [String] = [], trouble: [String: String] = [:], changes: [String: [Change]] = [:]

        // 1. The domains in your accounts.
        var zones: [Provider: [String: Zone]] = [:]
        let source = wanted().first?.source
        for (p, k) in keys where only == nil || source == nil || source == p {
            do { zones[p] = try await p.zones(k, session) } catch { failed.append(Self.text(error)) }
        }
        if only == nil { for name in Set(zones.filter { keys[$0.key] != nil }.values.flatMap(\.keys)).sorted()
        where !data.ignored.contains(name) && !data.domains.contains(where: { $0.name == name }) { data.domains.append(Domain(name: name)) } }
        data.domains.sort { $0.name < $1.name }

        // 2. Where each domain points, from public DNS. That also shows who can list its records.
        var found = await Self.askAll(wanted().map { ($0.name, $0.name, .ns) }, servers, session)
        for d in wanted() {
            let ns = found.first { $0.domain == d.name }?.records?[.ns] ?? d.dns.seen["\(d.name) NS"] ?? []
            guard let p = d.source ?? Provider.running(ns) else { continue }
            guard let key = keys[p] else {
                if d.source != nil { trouble[d.name] = "The \(p.rawValue) key can't be used, so these records may be old."; failed.append("no \(p.rawValue) key for \(d.name)") }
                continue
            }
            guard let list = zones[p] else { continue }     // the account didn't answer: already in `failed`
            guard let zone = list[d.name] else {
                trouble[d.name] = "This domain is not in the \(p.rawValue) account of your key."
                if d.source != nil { failed.append("\(d.name) can't be read from \(p.rawValue) any more") }
                continue
            }
            do {
                let records = try await p.records(d.name, zone, key, session)
                guard keys[p] == key, let i = data.domains.firstIndex(where: { $0.name == d.name }) else { continue }
                if data.domains[i].listing != nil { changes[d.name, default: []] += data.domains[i].listing!.observe(all: records, domain: d.name, at: now) }
                else {
                    data.domains[i].listing = Records(known: records, seen: records)
                    data.domains[i].source = p
                    let isNS = { (r: String) in r == "\(d.name) NS" }
                    data.domains[i].dns.known = data.domains[i].dns.known.filter { isNS($0.key) }
                    data.domains[i].dns.seen = data.domains[i].dns.seen.filter { isNS($0.key) }
                    data.domains[i].dns.pending = data.domains[i].dns.pending.filter { isNS($0.key) }
                }
            } catch {
                trouble[d.name] = Self.text(error)
                // Never having been allowed is a setting, not a failure: public DNS is used instead.
                if d.source != nil || (error as? DNSError)?.isAccessOff != true { failed.append(Self.text(error)) }
            }
        }

        // 3. Everything DNS can be asked, for the domains without a list.
        found += await Self.askAll(wanted().flatMap { d in d.questions.map { (d.name, $0.host, $0.kind) } }, servers, session)
        // Only a difference costs a second question, to the other resolver.
        var agreed: Set<String> = []
        for f in found {
            guard let records = f.records, let seen = data.domains.first(where: { $0.name == f.domain })?.dns.seen,
                  records.contains(where: { r in seen["\(f.host) \(r.key.label)"].map { $0 != r.value } ?? false }),
                  let second = try? await servers.first(where: { $0 != f.from })?.ask(f.host, f.kind, session) else { continue }
            for (k, v) in records where second[k] == v { agreed.insert("\(f.host) \(k.label)") }
        }
        guard let watch, watch.profiles.contains(where: { $0 === self }) else { return [] }     // deleted meanwhile

        for f in found {        // domains may have been removed meanwhile, or got a list
            guard let i = data.domains.firstIndex(where: { $0.name == f.domain }) else { continue }
            guard let records = f.records else { failed.append("\(f.host) \(f.kind.label) got no answer"); continue }
            guard data.domains[i].listing == nil || f.kind == .ns && f.host == f.domain else { continue }
            guard data.domains[i].asks(f.host) else { continue }
            for (k, v) in records {
                let r = "\(f.host) \(k.label)"
                if let c = data.domains[i].dns.observe(r, v, confirmed: agreed.contains(r), domain: f.domain, at: now) { changes[f.domain, default: []].append(c) }
            }
        }
        for (name, list) in changes.sorted(by: { $0.key < $1.key }) where !list.isEmpty && data.domains.contains(where: { $0.name == name }) {
            let list = list.sorted { $0.record < $1.record }
            data.log = Array((list + data.log).prefix(500))
            let m = Self.message(list)
            watch.send((watch.profiles.count > 1 ? "\(data.name): " : "") + m.title, m.body, id)
        }
        for i in data.domains.indices where only == nil || data.domains[i].name == only { data.domains[i].trouble = trouble[data.domains[i].name] }
        let silent = Set(found.filter { $0.records == nil }.map(\.domain))
        unanswered = only.map { silent.contains($0) ? unanswered.union([$0]) : unanswered.subtracting([$0]) } ?? silent
        return failed
    }

    nonisolated static func text(_ e: Error) -> String { (e as? DNSError)?.errorDescription ?? e.localizedDescription }

    nonisolated private static func askAll(_ questions: [(domain: String, host: String, kind: Kind)], _ servers: [Resolver], _ session: URLSession) async -> [Found] {
        await withTaskGroup(of: Found.self) { group in
            for q in questions {
                group.addTask {
                    for r in servers {
                        if let records = try? await r.ask(q.host, q.kind, session) { return Found(domain: q.domain, host: q.host, kind: q.kind, records: records, from: r) }
                    }
                    return Found(domain: q.domain, host: q.host, kind: q.kind, records: nil, from: servers[0])
                }
            }
            var all: [Found] = []
            for await f in group { all.append(f) }
            return all
        }
    }

    nonisolated static func message(_ changes: [Change]) -> (title: String, body: String) {
        func short(_ v: [String]) -> String {
            let s = v.isEmpty ? "none" : v.joined(separator: ", ")
            return s.count > 80 ? s.prefix(80) + "…" : s
        }
        let back = changes.allSatisfy(\.isBack)
        return ("\(changes[0].domain) \(back ? "is back to its known records" : "has changed DNS records")",
                changes.map { "\($0.record): \(short($0.old)) → \(short($0.new))" }.joined(separator: "\n"))
    }

    // MARK: What you do in the window

    /// Adds a domain, or a subdomain under its domain. Returns what is wrong with it.
    func add(_ typed: String) async -> String? {
        guard let name = DNS.clean(typed) else { return "That isn't a domain name. Type one like www.example.com." }
        // The domain is the shortest end of the name that has name servers of its own.
        let labels = name.split(separator: ".")
        var domain = data.domains.map(\.name).filter { name == $0 || name.hasSuffix("." + $0) }.max { $0.count < $1.count }
        if domain == nil {
            let session = Resolver.session()
            for n in 2...max(2, labels.count) where domain == nil {
                let part = labels.suffix(n).joined(separator: ".")
                if let r = try? await (watch?.resolvers ?? Resolver.usual)[0].ask(part, .ns, session), r[.ns]?.isEmpty == false { domain = part }
            }
            session.finishTasksAndInvalidate()
        }
        let top = domain ?? labels.suffix(2).joined(separator: ".")
        if let i = data.domains.firstIndex(where: { $0.name == top }) {
            if name == top || data.domains[i].hosts.contains(name) { return "\(name) is already on the list." }
            if data.domains[i].listing != nil { return "Every record of \(top) is watched already, so this name is included." }
            data.domains[i].hosts = (data.domains[i].hosts + [name]).sorted()
        } else {
            data.ignored.removeAll { $0 == top }
            data.domains.append(Domain(name: top, hosts: name == top ? [] : [name]))
            data.domains.sort { $0.name < $1.name }
        }
        watch?.save()
        Task { await watch?.check() }
        return nil
    }
    func remove(_ domain: String) {
        data.domains.removeAll { $0.name == domain }
        data.ignored.append(domain)
        watch?.save()
    }
    func remove(host: String, from domain: String) {
        guard let i = data.domains.firstIndex(where: { $0.name == domain }) else { return }
        data.domains[i].hosts.removeAll { $0 == host }
        let mine = { (r: String) in r.hasPrefix(host + " ") || r.hasPrefix("_acme-challenge.\(host) ") }
        data.domains[i].dns.known = data.domains[i].dns.known.filter { !mine($0.key) }
        data.domains[i].dns.seen = data.domains[i].dns.seen.filter { !mine($0.key) }
        data.domains[i].dns.pending = data.domains[i].dns.pending.filter { !mine($0.key) }
        watch?.save()
    }
    func accept(_ domain: String) {
        guard let i = data.domains.firstIndex(where: { $0.name == domain }) else { return }
        let ns = "\(domain) NS", moved = data.domains[i].dns.known[ns] != data.domains[i].dns.seen[ns]
        data.domains[i].dns.accept(); data.domains[i].listing?.accept()
        // You moved the domain to another DNS service: find out again who can list it.
        if moved { data.domains[i].listing = nil; data.domains[i].source = nil; Task { await watch?.check() } }
        watch?.save()
    }

    /// Tries the key, keeps it if it works, and brings in the domains of the account.
    func connect(_ p: Provider) async {
        var key = entry[p] ?? Key()
        key.key = key.key.trimmingCharacters(in: .whitespacesAndNewlines); key.secret = key.secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = Resolver.session()
        defer { session.finishTasksAndInvalidate() }
        do {
            _ = try await p.zones(key, session)
            guard let watch, watch.profiles.contains(where: { $0 === self }) else { return }
            try await watch.loadKeys()
            guard watch.profiles.contains(where: { $0 === self }) else { return }
            try watch.keep(key, p, for: id)
        } catch { accountProblem[p] = Self.text(error); return }
        accountProblem[p] = nil; entry[p] = nil
        keys[p] = key
        await watch?.check()
    }
    func disconnect(_ p: Provider) async {
        guard let watch else { return }
        do {
            try await watch.loadKeys()
            guard watch.profiles.contains(where: { $0 === self }) else { return }
            try watch.keep(nil, p, for: id)
        } catch { accountProblem[p] = Self.text(error); return }
        keys[p] = nil
        for i in data.domains.indices where data.domains[i].source == p { data.domains[i].source = nil; data.domains[i].listing = nil }
        watch.save()
        Task { await watch.check() }
    }
}

/// All profiles, and what they share: the timer, the file, the keychain and the settings.
@MainActor final class Watch: ObservableObject {
    @Published private(set) var profiles: [Profile] = []
    @Published private(set) var currentID = Saved.first
    @Published private(set) var minutes = 15
    @Published private(set) var checking = false
    @Published private(set) var lastCheck: Date?
    @Published var problem: String?
    @Published var notificationsOff = false
    @Published var loginProblem: String?
    @Published var showsAccounts = false
    /// The profile that is getting a name: an existing one, or "" for a new one.
    @Published var naming: String?
    @Published var newName = ""
    @Published var deleting = false
    /// The DNS service that is asked, and the one that confirms.
    @Published private(set) var resolvers = Resolver.usual
    @Published var dnsTyped = ["", ""]
    @Published var dnsOther: Set<Int> = []      // where an address is being typed
    @Published private(set) var dnsProblem: String?
    @Published private(set) var dnsTesting = false
    var current: Profile { profiles.first { $0.id == currentID } ?? profiles[0] }

    static let choices = [5, 15, 30, 60, 180, 360, 720, 1440]
    nonisolated static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Moorenest")
    private let file: URL?
    private var allKeys: Keychain.All = [:], last = Saved()
    private var loading: Task<Void, Error>?
    var readKeys: (() async throws -> Keychain.All)?
    var writeKeys: (Keychain.All) throws -> Void = { _ in }
    private var timer: Timer?, path: NWPathMonitor?, online = true
    private var due = Date.distantPast, failures = 0, failingSince: Date?, toldFailing = false, again = false
    /// Title, text, and the profile it is about.
    var send: (String, String, String?) -> Void = { _, _, _ in }

    /// Without a file nothing is read or kept, also not in the keychain: for tests and pictures.
    init(file: URL?, sample: Saved? = nil) {
        self.file = file
        if file != nil {
            readKeys = { try await Task.detached { try Keychain.load() }.value }
            writeKeys = Keychain.save
        }
        var saved = sample ?? Saved()
        if sample != nil { lastCheck = Date() }
        if let file, let raw = try? Data(contentsOf: file) {
            do { saved = try JSONDecoder().decode(Saved.self, from: raw) } catch {
                let aside = file.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: file, to: aside)
                problem = "The saved records were damaged, so Moorenest started again. The old file is kept as \(aside.lastPathComponent)."
            }
        }
        resolvers = Resolver.pair(saved.resolvers)
        last = saved; minutes = saved.minutes; currentID = saved.current
        profiles = saved.profiles.map { Profile($0, self) }
    }

    /// What is written to the file.
    var saved: Saved {
        var s = Saved(profiles: profiles.map(\.data))
        s.current = currentID; s.minutes = minutes
        s.resolvers = resolvers == Resolver.usual ? nil : resolvers.map(\.url)
        return s
    }
    func save() {
        objectWillChange.send()     // the window also shows which profiles have changes
        let now = saved
        guard let file, now != last || !FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(now).write(to: file, options: .atomic)
            last = now
        } catch { problem = "The records couldn't be saved: \(error.localizedDescription)" }
    }

    // MARK: Profiles

    func pick(_ id: String) { guard profiles.contains(where: { $0.id == id }) else { return }; currentID = id; save() }
    /// Gives the profile in `naming` its name, or makes a new one.
    func name() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { naming = nil }
        guard let naming, !name.isEmpty else { return }
        if let p = profiles.first(where: { $0.id == naming }) { p.data.name = name; save(); return }
        let p = Profile(ProfileData(id: UUID().uuidString, name: name), self)
        profiles.append(p)
        pick(p.id)
    }
    /// Deletes the shown profile with its domains, changes and keys. One is always left.
    func deleteCurrent() async {
        let p = current
        guard profiles.count > 1 else { return }
        do {
            try await loadKeys()
            guard profiles.count > 1, profiles.contains(where: { $0 === p }) else { return }
            var all = allKeys
            all[p.id] = nil
            try writeKeys(all)
            allKeys = all
        } catch { problem = "The profile wasn't deleted: \(Profile.text(error))"; return }
        profiles.removeAll { $0 === p }
        pick(currentID == p.id ? profiles[0].id : currentID)
    }

    // MARK: Keys

    /// Share the first read (which can also migrate old keys). Retry after a failure.
    fileprivate func loadKeys() async throws {
        guard let readKeys else { return }
        if let loading { return try await loading.value }
        let task = Task {
            defer { loading = nil }
            allKeys = try await readKeys()
            self.readKeys = nil
            for p in profiles { for k in Provider.allCases { p.keys[k] = allKeys[p.id]?[k.rawValue] } }
        }
        loading = task
        try await task.value
    }
    /// No suspension between taking the latest keys and saving the change.
    fileprivate func keep(_ key: Key?, _ p: Provider, for id: String) throws {
        var all = allKeys
        all[id, default: [:]][p.rawValue] = key
        if all[id]?.isEmpty == true { all[id] = nil }
        try writeKeys(all)
        allKeys = all
    }

    // MARK: DNS services

    /// Uses this service as the first or second one, if it answers. Choosing the one in the other place swaps them.
    func use(_ r: Resolver?, at i: Int) async {
        guard !dnsTesting else { return }
        dnsProblem = nil
        guard let r else { dnsProblem = "Type an address that starts with https://, like https://dns.example.com/dns-query."; return }
        if resolvers[i] != r {
            if resolvers[1 - i] == r { resolvers.swapAt(0, 1) }
            else {
                dnsTesting = true
                let session = Resolver.session()
                let answer = try? await r.ask("example.com", .ns, session)
                session.finishTasksAndInvalidate()
                dnsTesting = false
                guard answer?[.ns]?.isEmpty == false else { dnsProblem = "\(r.name) didn't answer, so nothing was changed."; return }
                guard resolvers[1 - i] != r else { return }
                resolvers[i] = r
            }
            save()
            Task { await check() }
        }
        dnsOther.remove(i); dnsTyped[i] = ""
    }

    // MARK: When to check

    /// Checks now, then on a timer. A sleeping Mac is never woken: a check that came due meanwhile runs after it wakes.
    func start() {
        Task {
            let waiting = "Moorenest is waiting for macOS to let it use its keys."
            problem = problem ?? waiting
            do { try await loadKeys(); if problem == waiting { problem = nil } } catch { problem = Profile.text(error) }
            watchNetwork()
        }
    }
    private func watchNetwork() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        let p = NWPathMonitor()
        p.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated { self?.online = path.status == .satisfied; self?.checkIfDue() }
        }
        p.start(queue: .main)
        path = p
    }

    func checkIfDue() {
        guard online, Date() >= due else { return }
        Task { await check() }
    }

    func every(_ minutes: Int) { self.minutes = minutes; save(); if lastCheck != nil { schedule() } }

    /// After a failure it tries again sooner: 2, 4, 8… minutes, up to the normal time.
    nonisolated static func delay(minutes: Int, failures: Int) -> TimeInterval {
        let normal = Double(minutes) * 60
        return failures == 0 ? normal : min(normal, 120 * pow(2, Double(min(failures, 10) - 1)))
    }

    private func schedule() {
        let wait = Self.delay(minutes: minutes, failures: failures)
        due = Date().addingTimeInterval(wait)
        timer?.invalidate()
        let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.checkIfDue() } }
        t.tolerance = min(wait / 5, 1800)      // lets macOS do it together with other work
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Checks all profiles, whichever one is shown.
    func check() async {
        if checking { again = true; return }
        guard profiles.contains(where: { !$0.data.domains.isEmpty || !$0.keys.isEmpty }) else { timer?.invalidate(); due = .distantPast; return }
        checking = true
        let session = Resolver.session(), now = Date()
        var failed: [String] = []
        for p in profiles { failed += await p.check(session, at: now) }
        session.finishTasksAndInvalidate()
        save()

        if failed.isEmpty {
            failures = 0; failingSince = nil; toldFailing = false; lastCheck = now
            if problem?.hasPrefix("Couldn't check") == true { problem = nil }
        } else {
            failures += 1
            failingSince = failingSince ?? now
            problem = "Couldn't check everything. Moorenest will try again by itself. (\(failed[0]))"
            if !toldFailing, now.timeIntervalSince(failingSince!) > 86400 {
                toldFailing = true
                send("Moorenest can't check all your records", "It hasn't had a full answer for a day, so a change could go unnoticed. \(failed[0])", nil)
            }
        }
        checking = false
        schedule()
        if again { again = false; await check() }
    }

    /// Checks one domain of the shown profile. The timer and the time of the last full check stay as they are.
    func check(only name: String) async {
        guard !checking, current.data.domains.contains(where: { $0.name == name }) else { return }
        checking = true
        let p = current, session = Resolver.session(), now = Date()
        p.checkedOne = nil
        let failed = await p.check(session, at: now, only: name)
        session.finishTasksAndInvalidate()
        save()
        if failed.isEmpty { p.checkedOne = (name, now) }
        else { problem = "Couldn't check everything. Moorenest will try again by itself. (\(failed[0]))" }
        checking = false
        if again { again = false; await check() }
    }

    var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                loginProblem = nil
            } catch { loginProblem = error.localizedDescription }
            objectWillChange.send()
        }
    }
}
