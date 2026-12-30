import SwiftUI

/// `Moorenest --check` tests everything that needs no window and no network.
@MainActor func runChecks() async -> Bool {
    var good = true
    func expect(_ ok: Bool, _ what: String) { print(ok ? "ok    \(what)" : "FAIL  \(what)"); if !ok { good = false } }

    expect(["https://WWW.Example.com:8/x?y", " example.com. ", "_acme-challenge.a.example.com", "bücher.example"].map(DNS.clean)
           == ["www.example.com", "example.com", "_acme-challenge.a.example.com", "xn--bcher-kva.example"], "names are cleaned up")
    expect(["", "localhost", "10.0.0.1", "a b.com", "a..com", String(repeating: "a", count: 64) + ".com", "ex%61mple.com"].allSatisfy { DNS.clean($0) == nil }, "other text is refused")

    // Answers built by hand: the question, then records whose owner is a pointer (c00c) to the name in it.
    func answer(_ kind: Kind, _ records: [(owner: [UInt8], type: UInt16, data: [UInt8])], code: UInt8 = 0) -> Data {
        var d = DNS.query("a.example.com", kind)
        d[2] = 0x81; d[3] = 0x80 | code; d[7] = UInt8(records.count)
        for r in records { d.append(contentsOf: r.owner + [UInt8(r.type >> 8), UInt8(r.type & 255), 0, 1, 0, 0, 0, 60, UInt8(r.data.count >> 8), UInt8(r.data.count & 255)] + r.data) }
        return d
    }
    func read(_ kind: Kind, _ d: Data) -> [Kind: [String]]? { try? DNS.parse(d, name: "a.example.com", kind: kind) }
    let own: [UInt8] = [0xc0, 12], parent: [UInt8] = [0xc0, 14]
    expect(read(.a, answer(.a, [(own, 1, [10, 0, 0, 2]), (own, 1, [10, 0, 0, 1])])) == [.a: ["10.0.0.1", "10.0.0.2"], .cname: []], "addresses, in a fixed order")
    expect(read(.a, answer(.a, [(own, 5, [1, 66] + parent), (parent, 1, [1, 2, 3, 4])])) == [.a: [], .cname: ["b.example.com"]], "a CNAME, without the records of its target")
    expect(read(.aaaa, answer(.aaaa, [(own, 28, [0x20, 1, 0xd, 0xb8] + [UInt8](repeating: 0, count: 11) + [1])])) == [.aaaa: ["2001:db8::1"]], "IPv6 addresses")
    expect(read(.mx, answer(.mx, [(own, 15, [0, 10, 4] + "mail".utf8 + parent)])) == [.mx: ["10 mail.example.com"]], "mail servers")
    expect(read(.txt, answer(.txt, [(own, 16, [2] + "ab".utf8 + [1] + "c".utf8), (own, 16, [1, 7])])) == [.txt: ["\\x07", "abc"]], "text, joined and made visible")
    expect(read(.caa, answer(.caa, [(own, 257, [0, 5] + "issue".utf8 + "x.org".utf8)])) == [.caa: ["0 issue \"x.org\""]], "certificate authorities")
    expect(read(.ns, answer(.ns, [], code: 3)) == [.ns: []], "a name that is gone has no records")
    expect(read(.a, answer(.a, [], code: 2)) == nil && read(.ns, answer(.a, [])) == nil, "errors and wrong answers are not taken for records")
    let whole = answer(.mx, [(own, 15, [0, 10, 4] + "mail".utf8 + parent)])
    expect((0..<whole.count).allSatisfy { read(.mx, whole.prefix($0)) == nil }, "cut-off answers are refused")
    expect(read(.ns, answer(.ns, [(own, 2, [0xc0, UInt8(DNS.query("a.example.com", .ns).count + 12)])])) == nil, "a name that points at itself is refused")
    var random = SystemRandomNumberGenerator()
    for _ in 0..<20_000 { var d = whole; for _ in 0..<3 { d[Int.random(in: 0..<d.count, using: &random)] = .random(in: 0...255, using: &random) }; _ = read(.mx, d) }
    expect(true, "damaged answers never crash it")

    expect(read(.soa, answer(.soa, [(own, 6, [1, 97] + parent + [1, 98] + parent + [0, 0, 1, 2] + [UInt8](repeating: 0, count: 16))])) == [.soa: ["258"]], "the version of a domain")

    let now = Date(timeIntervalSince1970: 0)
    var w = Records()
    func see(_ v: String?, sure: Bool = false) -> Change? { w.observe("x.example A", v.map { [$0] } ?? [], confirmed: sure, domain: "x.example", at: now) }
    expect(see("1") == nil && see("1") == nil && !w.isChanged, "the first records are the known ones")
    expect(see("2") == nil && !w.isChanged && see("1") == nil && see("2") == nil && w.pending["x.example A"] == ["2"], "one odd answer is not a change")
    expect(see("2").map { $0.old == ["1"] && $0.new == ["2"] && !$0.isBack } == true && w.isChanged && w.pending.isEmpty, "the same odd answer twice is")
    expect(see("2") == nil && see("2", sure: true) == nil, "a change is told once")
    expect(see(nil, sure: true)?.new == [], "a change both resolvers agree on is told at once, also when a record is gone")
    expect(see("1", sure: true)?.isBack == true && !w.isChanged, "going back is told too")
    _ = see("3", sure: true); w.accept()
    expect(!w.isChanged && see("3") == nil && w.known["x.example A"] == ["3"], "accepted records are the known ones")
    var l = Records(known: ["a.x A": ["1"], "b.x A": ["2"]], seen: ["a.x A": ["1"], "b.x A": ["2"]])
    let moved = l.observe(all: ["a.x A": ["1"], "c.x TXT": ["new"]], domain: "x", at: now)
    expect(moved.map(\.record) == ["b.x A", "c.x TXT"] && moved.map(\.new) == [[], ["new"]] && l.isChanged && l.observe(all: ["a.x A": ["1"], "c.x TXT": ["new"]], domain: "x", at: now).isEmpty, "in a complete list, new and removed records are told once")
    expect(l.observe(all: ["a.x A": ["1"], "b.x A": ["2"]], domain: "x", at: now).allSatisfy(\.isBack) && !l.isChanged, "and going back there too")
    let m = Profile.message([Change(date: now, domain: "x.example", record: "a.x.example A", old: ["1"], new: [], isBack: false)])
    expect(m.title == "x.example has changed DNS records" && m.body == "a.x.example A: 1 → none", "what the notification says")
    let wild = ["*.x.example CNAME": ["p"], "www.x.example CNAME": ["p"], "_dmarc.x.example TXT": ["v"], "x.example NS": ["n"], "a.x.example A": ["1"], "x.example MX": []]
    let shown = Domain(name: "x.example", hosts: ["a.x.example"], dns: Records(known: wild, seen: wild))
    expect(shown.rows.map { "\($0.host) \($0.type)" } == ["@ NS", "* CNAME", "_dmarc TXT", "a A"], "subdomains are listed under their domain")
    expect(shown.asks("_acme-challenge.a.x.example") && shown.asks("_acme-challenge.x.example") && !shown.asks("_acme-challenge.b.x.example"), "certificate proofs are asked for")
    expect(Provider.running(["a.ns.porkbun.com"]) == .porkbun && Provider.running(["a.ns.cloudflare.com", "b.ns.cloudflare.com"]) == .cloudflare
           && Provider.running(["a.ns.cloudflare.com", "evil.example"]) == nil && Provider.running([]) == nil && Provider.running(["xns.porkbun.com"]) == nil, "who runs the DNS of a domain")
    expect([0, 1, 2, 3, 4, 99].map { Watch.delay(minutes: 15, failures: $0) } == [900, 120, 240, 480, 900, 900], "it tries again sooner after a failure")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), file = folder.appendingPathComponent("r.json")
    defer { try? FileManager.default.removeItem(at: folder) }
    let one = Watch(file: file)
    one.every(1440)
    expect(Watch(file: file).saved == one.saved && one.minutes == 1440, "it is remembered after a restart")
    try? Data("broken".utf8).write(to: file)
    let two = Watch(file: file)
    expect(two.current.data.domains.isEmpty && two.problem != nil && ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains { $0.contains("damaged") }, "a damaged file is set aside")

    try? Data(#"{"domains":[{"name":"old.example","hosts":[],"dns":{"known":{},"seen":{},"pending":{}},"source":"Porkbun"}],"log":[],"minutes":60,"ignored":["x.example"]}"#.utf8).write(to: file)
    let from = Watch(file: file)
    expect(from.problem == nil && from.minutes == 60 && from.profiles.map(\.id) == [Saved.first] && from.current.data.domains.map(\.name) == ["old.example"] && from.current.data.ignored == ["x.example"], "records from before there were profiles are kept")

    // Accounts, against made-up servers.
    Resolver.testing = FakeNetwork.self
    defer { Resolver.testing = nil }
    let all = Watch(file: nil), w3 = all.current
    var told: [String] = []
    all.send = { title, body, _ in told.append(title + "\n" + body) }
    w3.entry = [.porkbun: Key(key: "bad", secret: "s"), .cloudflare: Key(key: " t ")]
    await w3.connect(.porkbun)
    expect(w3.keys.isEmpty && w3.accountProblem[.porkbun] == "Porkbun: Invalid API key. (001)" && w3.data.domains.isEmpty, "a wrong key is refused, with the reason")
    w3.entry[.porkbun] = Key(key: "k", secret: "s")
    await w3.connect(.porkbun)
    func domain(_ n: String) -> Domain? { w3.data.domains.first { $0.name == n } }
    expect(w3.data.domains.map(\.name) == ["closed.example", "flare.example", "pork.example"] && all.problem == nil, "the domains of the account are added")
    expect(domain("pork.example")?.source == .porkbun && domain("pork.example")?.rows.map { "\($0.host) \($0.type) \($0.new.joined(separator: "|"))" }
           == ["@ NS a.ns.porkbun.com", "@ MX 10 mx1.example|20 mx2.example", "deep.sub A 10.0.0.1", "sub A 10.0.0.1|10.0.0.2"], "every record is listed, also under names nobody added")
    expect(domain("flare.example")?.source == nil && domain("closed.example")?.source == nil && domain("closed.example")?.trouble?.contains("API access is off") == true, "domains that can't be listed say so")
    await w3.connect(.cloudflare)
    expect(domain("flare.example")?.source == .cloudflare && domain("flare.example")?.listing?.seen == ["flare.example A": ["1.1.1.1 (proxied)"], "flare.example MX": ["5 mx.example"], "p2.flare.example TXT": ["\"x\""]], "Cloudflare is read too, page by page")
    expect(told.isEmpty, "connecting raises no alarm")
    FakeNetwork.tampered = true
    await all.check(); await all.check()
    expect(told == ["pork.example has changed DNS records\nevil.pork.example CNAME: none → bad.example\nsub.pork.example A: 10.0.0.1, 10.0.0.2 → 10.0.0.1"], "a new and a changed record are told together, once")
    FakeNetwork.down = true
    await all.check()
    expect(all.problem?.contains("Couldn't check everything") == true && told.count == 1 && domain("pork.example")?.listing?.seen["evil.pork.example CNAME"] == ["bad.example"], "an account that fails is no change")
    FakeNetwork.down = false; FakeNetwork.moved = true
    await all.check(); await all.check()
    expect(told.count == 2 && told[1] == "pork.example has changed DNS records\npork.example NS: a.ns.porkbun.com → ns.evil.example" && all.problem == nil, "a domain that points to other name servers is told")
    w3.remove("pork.example"); await all.check()
    expect(domain("pork.example") == nil, "a removed domain stays away")
    await w3.disconnect(.cloudflare)
    expect(domain("flare.example")?.source == nil && w3.keys[.cloudflare] == nil, "an account can be disconnected")

    // Disconnecting checks by itself; a check asked for meanwhile would only be queued.
    func settle() async { repeat { try? await Task.sleep(nanoseconds: 50_000_000) } while all.checking }
    await settle()

    // One domain
    FakeNetwork.tampered = false; FakeNetwork.moved = false
    let few = Watch(file: nil, sample: Saved(profiles: [ProfileData(id: "f", name: "F", domains: [Domain(name: "a.example"), Domain(name: "b.example")])]))
    few.send = { _, _, _ in }
    func seen(_ n: String) -> Bool { few.current.data.domains.first { $0.name == n }?.dns.seen.isEmpty == false }
    FakeNetwork.silent = true
    await few.check(only: "a.example")
    expect(!seen("a.example") && few.current.unanswered == ["a.example"] && few.problem != nil && few.current.checkedOne == nil && !few.checking, "a domain without an answer says so")
    FakeNetwork.silent = false
    let last = few.lastCheck
    await few.check(only: "a.example")
    expect(seen("a.example") && !seen("b.example") && few.current.unanswered.isEmpty && few.current.checkedOne?.name == "a.example" && few.lastCheck == last, "only the chosen domain is checked")
    await few.check()
    expect(seen("b.example") && few.problem == nil && few.lastCheck != last, "and a full check does the rest")

    // DNS services
    expect(["https://DNS.example/x", "dns.example", "https://dns.example/"].map { Resolver.custom($0)?.url } == ["https://dns.example/x", "https://dns.example/dns-query", "https://dns.example/dns-query"]
           && ["http://dns.example", "", "https://", "ftp://a.example", "https://u:p@dns.example", "https://dns.example/?q=1"].allSatisfy { Resolver.custom($0) == nil }, "only encrypted DNS servers")
    expect(Resolver.pair(nil) == Resolver.usual && Resolver.pair(["https://a.example/q", "https://a.example/q"]) == Resolver.usual
           && Resolver.pair(["https://a.example/q", "http://b.example"]) == Resolver.usual && Resolver.pair([Resolver.quad9.url, "https://a.example/q"]).map(\.name) == ["Quad9", "a.example"], "always two different ones")
    FakeNetwork.silent = true
    await few.use(.quad9, at: 0)
    expect(few.resolvers == Resolver.usual && few.dnsProblem?.hasPrefix("Quad9 didn't answer") == true, "a service that doesn't answer isn't used")
    FakeNetwork.silent = false
    await few.use(.google, at: 0)
    expect(few.resolvers == [.google, .cloudflare], "choosing the other one swaps them")
    await few.use(Resolver.custom("dns.example"), at: 1)
    expect(few.resolvers.map(\.name) == ["Google", "dns.example"] && few.saved.resolvers == [Resolver.google.url, "https://dns.example/dns-query"] && few.dnsProblem == nil
           && (try? JSONDecoder().decode(Saved.self, from: JSONEncoder().encode(few.saved)))?.resolvers == few.saved.resolvers, "your own server is kept")
    while few.checking { try? await Task.sleep(nanoseconds: 20_000_000) }

    // Profiles
    all.newName = " Client "; all.naming = ""; all.name()
    let client = all.current
    expect(all.profiles.map(\.data.name) == ["My domains", "Client"] && client !== w3 && client.data.domains.isEmpty && client.keys.isEmpty, "a new profile starts empty")
    client.entry[.porkbun] = Key(key: "k", secret: "s")
    await client.connect(.porkbun)
    expect(client.data.domains.count == 3 && !w3.data.domains.contains { $0.name == "pork.example" } && w3.keys[.porkbun] != nil, "profiles keep their domains apart")
    all.pick(w3.id); told = []; FakeNetwork.tampered = true
    await all.check()
    expect(told.count == 1 && told[0].hasPrefix("Client: pork.example has changed DNS records\n") && client.isChanged && !w3.isChanged, "a profile that isn't shown is checked too, and named in the notification")
    all.pick(client.id); all.newName = "Shop"; all.naming = client.id; all.name()
    let again = try? JSONDecoder().decode(Saved.self, from: JSONEncoder().encode(all.saved))
    expect(again == all.saved && again?.profiles.map(\.name) == ["My domains", "Shop"] && again?.current == client.id, "profiles are renamed and remembered")
    // A profile can be deleted before its keys appear in the window.
    let test = Watch(file: nil, sample: all.saved), removed = test.current
    let other = [w3.id: ["other": Key(key: "a")]]
    var item = other, writes = 0
    item[removed.id] = ["Porkbun": Key(key: "b"), "unknown": Key(key: "c")]
    test.readKeys = { throw DNSError("read failed") }
    test.writeKeys = { item = $0; writes += 1 }
    await test.deleteCurrent()
    expect(test.current === removed && test.problem?.contains("read failed") == true && writes == 0, "an unreadable keychain prevents deletion")
    test.readKeys = { item }
    test.writeKeys = { _ in throw DNSError("save failed") }
    await test.deleteCurrent()
    expect(test.current === removed && test.problem?.contains("save failed") == true, "a failed save keeps the profile")
    test.writeKeys = { item = $0; writes += 1 }
    await test.deleteCurrent()
    expect(test.profiles.count == 1 && item == other && writes == 1, "one save removes every key of just that profile")
    removed.entry[.cloudflare] = Key(key: "t")
    await removed.connect(.cloudflare)
    expect(item == other && writes == 1 && removed.keys[.cloudflare] == nil, "a late connection can't bring back a deleted profile's keys")

    let cold = Watch(file: nil, sample: all.saved)
    var saves = 0
    cold.readKeys = { await Task.yield(); return [removed.id: ["unknown": Key(key: "c")]] }
    cold.writeKeys = { item = $0; saves += 1 }
    async let deletion: Void = cold.deleteCurrent()
    await cold.deleteCurrent()
    await deletion
    expect(cold.profiles.count == 1 && item.isEmpty && saves == 1, "overlapping deletions during the first read remove the keys once")

    let pair = Watch(file: nil), account = pair.current
    var reads = 0
    pair.readKeys = { reads += 1; await Task.yield(); return other }
    pair.writeKeys = { item = $0 }
    account.entry = [.porkbun: Key(key: "k", secret: "s"), .cloudflare: Key(key: "t")]
    async let first: Void = account.connect(.porkbun)
    async let second: Void = account.connect(.cloudflare)
    _ = await (first, second)
    expect(reads == 1 && item[account.id]?.count == 3 && account.keys.count == 2, "concurrent connections share a read and keep both keys")

    await all.deleteCurrent()
    expect(all.profiles.count == 1 && all.current === w3 && all.saved.profiles.count == 1, "a profile can be deleted")
    await all.deleteCurrent()
    expect(all.profiles.count == 1, "but not the last one")
    w3.data.domains[0].source = .cloudflare
    await all.check()
    expect(all.problem?.contains("Couldn't check everything") == true && w3.data.domains[0].trouble?.contains("key can't be used") == true, "a missing key is told, not passed over")
    return good
}

/// Answers like Porkbun, Cloudflare and the resolvers do.
final class FakeNetwork: URLProtocol {
    nonisolated(unsafe) static var tampered = false, down = false, moved = false, silent = false
    override class func canInit(with r: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func stopLoading() {}
    override func startLoading() {
        let (code, body) = answer()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    private func answer() -> (Int, Data) {
        let url = request.url!, text = url.absoluteString
        func json(_ s: String) -> (Int, Data) { (200, Data(s.utf8)) }
        switch url.host {
        case "api.porkbun.com":
            if Self.down { return (503, Data()) }
            guard request.value(forHTTPHeaderField: "X-API-Key") == "k", request.value(forHTTPHeaderField: "X-Secret-API-Key") == "s" else {
                return (400, Data(#"{"status":"ERROR","message":"Invalid API key. (001)"}"#.utf8))
            }
            if text.contains("listAll") { return json(#"{"status":"SUCCESS","domains":[{"domain":"pork.example","apiAccess":0},{"domain":"flare.example","apiAccess":"1"},{"domain":"closed.example","apiAccess":0}]}"#) }
            if text.hasSuffix("/closed.example") { return (400, Data(#"{"status":"ERROR","code":"API_ACCESS_DISABLED","message":"Domain is not opted in to API access."}"#.utf8)) }
            guard text.hasSuffix("/dns/retrieve/pork.example") else { return (400, Data()) }
            let second = Self.tampered ? #"{"id":"9","name":"evil.pork.example","type":"CNAME","content":"bad.example","ttl":"600","prio":null}"# : #"{"id":"2","name":"sub.pork.example","type":"A","content":"10.0.0.2","ttl":"600","prio":"0"}"#
            return json(#"{"status":"SUCCESS","records":[{"id":"1","name":"sub.pork.example","type":"A","content":"10.0.0.1","ttl":"600","prio":"0"},{"id":"3","name":"deep.sub.pork.example","type":"A","content":"10.0.0.1"},{"id":"4","name":"pork.example","type":"MX","content":"mx2.example","prio":20},{"id":"5","name":"pork.example","type":"MX","content":"mx1.example","prio":"10"},"# + second + "]}")
        case "api.cloudflare.com":
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer t" else { return (400, Data()) }
            if text.contains("dns_records") {
                return text.hasSuffix("&page=1") ? json(#"{"success":true,"result":[{"name":"flare.example","type":"A","content":"1.1.1.1","proxied":true},{"name":"flare.example","type":"MX","content":"mx.example","priority":5,"proxied":false}],"result_info":{"total_pages":2}}"#)
                    : json(#"{"success":true,"result":[{"name":"p2.flare.example","type":"TXT","content":"\"x\""}],"result_info":{"total_pages":2}}"#)
            }
            return json(#"{"success":true,"result":[{"id":"z1","name":"flare.example"}],"result_info":{"total_pages":1}}"#)
        default:        // a resolver: name servers for NS, and no records for anything else
            var q = Data()
            if let s = request.httpBodyStream { s.open(); var b = [UInt8](repeating: 0, count: 512); let n = s.read(&b, maxLength: 512); q = Data(b.prefix(max(0, n))) } else { q = request.httpBody ?? Data() }
            guard q.count > 16, !Self.silent else { return (400, Data()) }
            q[2] = 0x81; q[3] = 0x80
            if q[q.count - 3] == 2 {
                let server = q.contains(Data("flare".utf8)) ? "a.ns.cloudflare.com" : Self.moved && q.contains(Data("pork".utf8)) ? "ns.evil.example" : "a.ns.porkbun.com"
                let name: [UInt8] = server.split(separator: ".").flatMap { (l: Substring) -> [UInt8] in [UInt8(l.utf8.count)] + Array(l.utf8) } + [0]
                q[7] = 1
                q.append(contentsOf: [0xc0, 12, 0, 2, 0, 1, 0, 0, 0, 60, 0, UInt8(name.count)] as [UInt8])
                q.append(contentsOf: name)
            }
            return (200, q)
        }
    }
}

/// `Moorenest --check-online` starts with a wrong record for a real name, and expects one alarm about it.
@MainActor func runOnlineChecks() async -> Bool {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), file = folder.appendingPathComponent("r.json")
    defer { try? FileManager.default.removeItem(at: folder) }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let ns = "example.com NS", wrong = [ns: ["wrong.example.net"], "example.com MX": ["0 ."]]
    try? JSONEncoder().encode(Saved(profiles: [ProfileData(id: "x", name: "X", domains: [Domain(name: "example.com", dns: Records(known: wrong, seen: wrong))])])).write(to: file)
    let watch = Watch(file: file)
    var told: [String] = []
    watch.send = { title, body, _ in told.append(title + "\n" + body) }
    await watch.check(); await watch.check()
    told.forEach { print($0) }
    let w = watch.current.data.domains[0].dns, kept = Watch(file: file).saved
    let ok = told.count == 1 && told[0].contains("NS: wrong.example.net → ") && w.isChanged && w.known[ns] == wrong[ns] && w.seen[ns]!.count > 1
        && !(w.seen["example.com TXT"] ?? []).isEmpty && w.seen["example.com Version"]?.count == 1 && kept == watch.saved && watch.problem == nil
    print(ok ? "ok    a changed record is found, told once and remembered" : "FAIL  \(watch.problem ?? "") \(w)")
    return ok
}

/// Development aid: `Moorenest --render DIR` saves the window with made-up records in both themes.
@MainActor func renderWindow(to dir: String) {
    let all = ["example.com A": ["203.0.113.4"], "example.com MX": ["10 mx1.example.net", "20 mx2.example.net"], "example.com TXT": ["v=spf1 -all"], "photos.example.com A": ["10.0.0.5"], "www.example.com CNAME": ["example.com"]]
    let bad = all.merging(["photos.example.com A": ["203.0.113.9"], "login.example.com A": ["203.0.113.9"]]) { $1 }
    let servers = ["example.com NS": ["a.ns.porkbun.com", "b.ns.porkbun.com"]], other = ["example.org NS": ["a.ns.cloudflare.com", "b.ns.cloudflare.com"], "example.org Version": ["2400000000"], "_dmarc.example.org TXT": ["v=DMARC1; p=none"]]
    let sample = Saved(profiles: [ProfileData(id: "a", name: "My domains", domains: [Domain(name: "example.com", dns: Records(known: servers, seen: servers), listing: Records(known: all, seen: bad), source: .porkbun),
                                 Domain(name: "example.org", hosts: ["shop.example.org"], dns: Records(known: other, seen: other), trouble: "Your Cloudflare key works, but API access is off for this domain. Turn it on at Cloudflare, then click Check Now.")],
                       log: [Change(date: Date(), domain: "example.com", record: "photos.example.com A", old: ["10.0.0.5"], new: ["203.0.113.9"], isBack: false)]),
                                  ProfileData(id: "b", name: "Client", domains: [Domain(name: "example.net", dns: Records(known: [:], seen: ["example.net A": ["1"]]))])])
    for (file, data) in [("window", sample), ("empty", Saved()), ("accounts", Saved())] {
        for (theme, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let watch = Watch(file: nil, sample: data)
            watch.showsAccounts = file == "accounts"
            let height: CGFloat = file == "accounts" ? 900 : 640
            let v = NSHostingView(rootView: WindowView(watch: watch).frame(width: 780, height: height).background(Color(nsColor: .windowBackgroundColor)))
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: height), styleMask: .borderless, backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: look)
            w.contentView = v
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/\(file)-\(theme).png"))
        }
    }
}
