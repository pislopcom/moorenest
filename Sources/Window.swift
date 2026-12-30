import SwiftUI

struct WindowView: View {
    @ObservedObject var watch: Watch

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Picker("Profile", selection: Binding(get: { watch.currentID }, set: watch.pick)) {
                        ForEach(watch.profiles) { Text(verbatim: $0.data.name + ($0.isChanged ? " (changed)" : "")).tag($0.id) }
                    }.fixedSize()
                    Menu("Edit Profiles") {
                        Button("New Profile…") { watch.newName = ""; watch.naming = "" }
                        Button("Rename…") { watch.newName = watch.current.data.name; watch.naming = watch.currentID }
                        Button("Delete…") { watch.deleting = true }.disabled(watch.profiles.count < 2)
                    }.fixedSize()
                    Spacer()
                    // A change in a profile you aren't looking at must not go unseen.
                    ForEach(watch.profiles.filter { $0.isChanged && $0.id != watch.currentID }) { p in
                        Button { watch.showsAccounts = false; watch.pick(p.id) } label: {
                            Label { Text(verbatim: "Changed: \(p.data.name)") } icon: { Image(systemName: "exclamationmark.triangle.fill") }.foregroundStyle(.red)
                        }
                    }
                }
                if let p = watch.problem { Label(p, systemImage: "exclamationmark.triangle").font(.callout) }
                if watch.notificationsOff {
                    HStack {
                        Label("Notifications are off, so you won't hear about changes.", systemImage: "bell.slash").font(.callout)
                        Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) }
                    }
                }
            }.padding()
            Divider()
            ProfileView(profile: watch.current, watch: watch, showsAccounts: watch.showsAccounts).id(watch.currentID)
            Divider()
            HStack(spacing: 14) {
                Picker("Check every", selection: Binding(get: { watch.minutes }, set: watch.every)) {
                    ForEach(Watch.choices, id: \.self) { Text(verbatim: $0 < 60 ? "\($0) minutes" : $0 == 60 ? "hour" : "\($0 / 60) hours").tag($0) }
                }.fixedSize()
                Toggle("Open at login", isOn: $watch.openAtLogin).help(watch.loginProblem ?? "Runs in the background from login")
                Button(watch.showsAccounts ? "Done" : "Accounts & DNS…") { watch.showsAccounts.toggle() }
                Spacer()
                Text(watch.checking ? "Checking…" : watch.lastCheck.map { "Checked \($0.formatted(date: .omitted, time: .shortened))" } ?? "")
                    .foregroundStyle(.secondary)
                Button("Check Now") { Task { await watch.check() } }.disabled(watch.checking).help("Checks all profiles")
            }.padding(.horizontal).padding(.vertical, 10)
            if let p = watch.loginProblem { Text(p).foregroundStyle(.red).font(.callout).padding([.horizontal, .bottom]) }
        }
        .frame(minWidth: 680, minHeight: 400)
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
        .alert(watch.naming == "" ? "New profile" : "Rename profile", isPresented: Binding(get: { watch.naming != nil }, set: { if !$0 { watch.naming = nil } })) {
            TextField("Name", text: $watch.newName)
            Button(watch.naming == "" ? "Create" : "Rename") { watch.name() }
            Button("Cancel", role: .cancel) { watch.naming = nil }
        }
        .confirmationDialog(Text(verbatim: "Delete \(watch.current.data.name)?"), isPresented: $watch.deleting) {
            Button("Delete Profile", role: .destructive) { Task { await watch.deleteCurrent() } }
        } message: { Text("Its domains, changes and saved keys are removed from this Mac. Nothing changes at Porkbun or Cloudflare.") }
    }
}

struct ProfileView: View {
    @ObservedObject var profile: Profile
    let watch: Watch
    let showsAccounts: Bool

    var body: some View {
        if showsAccounts {
            ScrollView { VStack(spacing: 28) { AccountsView(profile: profile); DNSView(watch: watch) }.padding() }.frame(maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Name", text: $profile.typed, prompt: Text(verbatim: "Add a domain or subdomain, like www.example.com")).textFieldStyle(.roundedBorder).onSubmit(add)
                    Button("Add", action: add).disabled(profile.typed.isEmpty)
                }
                if let wrong = profile.wrong { Text(wrong).foregroundStyle(.red).font(.callout) }
            }.padding([.horizontal, .top])
            if profile.data.domains.isEmpty {
                Text("No domains in this profile yet. Connect Porkbun or Cloudflare under Accounts & DNS to watch every record, or add a domain above.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView { DomainsView(profile: profile, watch: watch).padding() }
            }
        }
    }
    private func add() {
        Task {
            profile.wrong = await profile.add(profile.typed)
            if profile.wrong == nil { profile.typed = "" }
        }
    }
}

private func list(_ v: [String]) -> String { v.isEmpty ? "none" : v.joined(separator: ", ") }

struct DomainsView: View {
    @ObservedObject var profile: Profile
    let watch: Watch
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(profile.data.domains) { DomainCard(profile: profile, watch: watch, item: $0) }
            if !profile.data.log.isEmpty {
                Text("Changes").font(.headline).padding(.top, 8)
                ForEach(Array(profile.data.log.prefix(50).enumerated()), id: \.offset) { _, c in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(c.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
                        Text(verbatim: "\(c.record): \(list(c.old)) → \(list(c.new))").textSelection(.enabled)
                    }.font(.callout)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DomainCard: View {
    @ObservedObject var profile: Profile
    @ObservedObject var watch: Watch
    let item: Domain

    private var note: String {
        if item.trouble != nil { return "Not every record" }
        if let s = item.source { return "Every record, from \(s.rawValue)" }
        guard !item.dns.seen.isEmpty else { return profile.unanswered.contains(item.name) ? "No answer from public DNS" : "Not checked yet" }
        if let p = Provider.running(item.dns.seen["\(item.name) NS"] ?? []) { return "Not every record: connect \(p.rawValue) under Accounts & DNS to see them all" }
        return "Not every record: only the names below can be watched"
    }

    var body: some View {
        let rows = item.rows
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: item.name).font(.headline).textSelection(.enabled)
                Label(note, systemImage: item.source != nil && item.trouble == nil ? "checkmark.circle" : "exclamationmark.circle").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if let c = profile.checkedOne, c.name == item.name { Text("Checked \(c.at.formatted(date: .omitted, time: .shortened))").font(.callout).foregroundStyle(.secondary) }
                if item.isChanged {
                    Label("Changed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).fontWeight(.semibold)
                    Button("Accept") { profile.accept(item.name) }.help("These records are right: use them as the known ones")
                }
                Button { Task { await watch.check(only: item.name) } } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless)
                    .disabled(watch.checking).help("Check only this domain").accessibilityLabel("Check \(item.name)")
                Button { profile.removing = item.name } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    .help("Stop watching").accessibilityLabel("Stop watching \(item.name)")
                    .confirmationDialog("Stop watching \(item.name) and its subdomains?", isPresented: Binding(get: { profile.removing == item.name }, set: { if !$0 { profile.removing = nil } })) {
                        Button("Stop Watching", role: .destructive) { profile.remove(item.name) }
                    }
            }
            if let t = item.trouble {
                Label(t, systemImage: "exclamationmark.triangle.fill").fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
            }
            if !item.dns.seen.isEmpty, profile.unanswered.contains(item.name) {
                Text("The last check got no full answer from public DNS, so records may be old.").font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(verbatim: i > 0 && rows[i - 1].host == r.host ? "" : r.host).fontWeight(.semibold).textSelection(.enabled).frame(width: 150, alignment: .leading)
                        Text(r.type).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array((r.new.isEmpty ? ["none"] : r.new).enumerated()), id: \.offset) { _, v in
                                Text(verbatim: v).foregroundStyle(r.new == r.old || r.old.contains(v) ? Color.primary : .red)
                            }
                            if r.new != r.old { Text(verbatim: r.old.isEmpty ? "is new" : "was \(list(r.old))").foregroundStyle(.secondary) }
                        }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                ForEach(item.source == nil ? item.hosts : [], id: \.self) { h in
                    if !rows.contains(where: { $0.host + "." + item.name == h }) {
                        HStack(spacing: 14) { Text(verbatim: String(h.dropLast(item.name.count + 1))).fontWeight(.semibold).frame(width: 150, alignment: .leading); Text("no records").foregroundStyle(.secondary) }
                    }
                }
            }.font(.system(.body, design: .monospaced))
            if item.source == nil, !item.hosts.isEmpty {
                Menu("Remove a subdomain") { ForEach(item.hosts, id: \.self) { h in Button(h) { profile.remove(host: h, from: item.name) } } }.fixedSize().font(.callout)
            }
            if !item.dns.pending.isEmpty {
                Text(verbatim: "A different answer for \(item.dns.pending.keys.sorted().joined(separator: ", ")) is not certain yet. The next check decides.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(item.isChanged ? Color.red : Color(nsColor: .separatorColor)))
    }
}

struct DNSView: View {
    @ObservedObject var watch: Watch
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Public DNS, for all profiles").font(.headline)
            Text("These services are asked where your domains point, always encrypted. So they see the names you watch. The second one is asked if the first doesn't answer, and to confirm a change.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                row(0, "First"); row(1, "Second")
                if watch.dnsTesting { Text("Testing…").font(.callout).foregroundStyle(.secondary) }
                if let p = watch.dnsProblem { Text(verbatim: p).font(.callout).foregroundStyle(.red) }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func row(_ i: Int, _ title: String) -> some View {
        let now = watch.resolvers[i], all = Resolver.known + (Resolver.known.contains(now) ? [] : [now])
        return HStack {
            Text(title).frame(width: 60, alignment: .leading)
            Picker(title, selection: Binding<Resolver?>(get: { watch.dnsOther.contains(i) ? nil : now }, set: { r in
                if let r { watch.dnsOther.remove(i); Task { await watch.use(r, at: i) } } else { watch.dnsOther.insert(i) }
            })) {
                ForEach(all, id: \.self) { Text(verbatim: $0.name).tag(Optional($0)) }
                Text("Other…").tag(Resolver?.none)
            }.labelsHidden().fixedSize()
            if watch.dnsOther.contains(i) {
                TextField("Address", text: $watch.dnsTyped[i], prompt: Text(verbatim: "https://dns.example.com/dns-query")).textFieldStyle(.roundedBorder).onSubmit { apply(i) }
                Button("Use") { apply(i) }.disabled(watch.dnsTyped[i].isEmpty)
            }
        }.disabled(watch.dnsTesting)
    }
    private func apply(_ i: Int) { Task { await watch.use(Resolver.custom(watch.dnsTyped[i]), at: i) } }
}

struct AccountsView: View {
    @ObservedObject var profile: Profile
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: "Accounts of \(profile.data.name)").font(.headline)
            Text("DNS can't list the records of a domain, but the service that runs it can. With a read-only key Moorenest watches every record there. Keys are kept in your keychain.")
                .fixedSize(horizontal: false, vertical: true)
            section(.porkbun, "Create an API key and give it only the read-only permission. Then turn on API access for your domains.", "https://porkbun.com/account/api")
            section(.cloudflare, "Create a custom token with two permissions, Zone: Read and DNS: Read, for all zones.", "https://dash.cloudflare.com/profile/api-tokens")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func field(_ p: Provider, _ path: WritableKeyPath<Key, String>, _ title: String) -> some View {
        SecureField(title, text: Binding(get: { profile.entry[p]?[keyPath: path] ?? "" }, set: { profile.entry[p, default: Key()][keyPath: path] = $0 }), prompt: Text(title))
            .textFieldStyle(.roundedBorder)
    }
    private func section(_ p: Provider, _ how: String, _ url: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(p.rawValue).font(.headline)
                Spacer()
                if profile.keys[p] != nil { Label("Connected", systemImage: "checkmark.circle"); Button("Disconnect") { Task { await profile.disconnect(p) } } }
            }
            if profile.keys[p] == nil {
                Text(how).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                field(p, \.key, p == .porkbun ? "API key" : "API token")
                if p == .porkbun { field(p, \.secret, "Secret key") }
                HStack {
                    Button("Connect") { Task { await profile.connect(p) } }
                        .disabled((profile.entry[p]?.key ?? "").isEmpty || p == .porkbun && (profile.entry[p]?.secret ?? "").isEmpty)
                    Button("Open \(p.rawValue)") { NSWorkspace.shared.open(URL(string: url)!) }
                }
            }
            if let t = profile.accountProblem[p] { Text(t).foregroundStyle(.red).font(.callout) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
    }
}
