import SwiftUI
import UserNotifications

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let watch = Watch(file: Watch.folder.appendingPathComponent("records.json"))
    var window: NSWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = menu()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in DispatchQueue.main.async { self.watch.notificationsOff = !ok } }
        watch.send = { title, body, profile in
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body; c.sound = .default
            if let profile { c.userInfo = ["profile": profile] }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
        // On from the first start; after that the choice in the window counts.
        if !UserDefaults.standard.bool(forKey: "askedLogin") { UserDefaults.standard.set(true, forKey: "askedLogin"); watch.openAtLogin = true }
        _ = watch.openAtLogin   // macOS opens the copy that last asked for this at login: make that the one in use.
        watch.start()
        let e = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = e?.eventID == kAEOpenApplication && e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin && !CommandLine.arguments.contains("--background") { show() }
    }

    /// The window only exists while it is open, so in the background there is nothing to draw or keep up to date.
    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: WindowView(watch: watch)))
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = "Moorenest"
            w.animationBehavior = .none
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 780, height: 640))
            w.delegate = self
            // Always on the built-in display, if it is on.
            let screen = NSScreen.screens.first { s in
                (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { CGDisplayIsBuiltin($0) != 0 } ?? false
            } ?? NSScreen.main
            if let f = screen?.visibleFrame { w.setFrameOrigin(NSPoint(x: f.midX - w.frame.width / 2, y: f.midY - w.frame.height / 2)) }
            window = w
        }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            DispatchQueue.main.async { if s.authorizationStatus != .notDetermined { self.watch.notificationsOff = s.authorizationStatus == .denied } }
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    /// Closing the window leaves Moorenest running, without a Dock icon.
    func windowWillClose(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        DispatchQueue.main.async { self.window?.contentViewController = nil; self.window = nil }
    }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { show(); return false }

    /// macOS hides notifications of the app in front unless asked.
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([.banner, .list, .sound]) }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let profile = r.notification.request.content.userInfo["profile"] as? String
        DispatchQueue.main.async { if let profile { self.watch.showsAccounts = false; self.watch.pick(profile) }; self.show(); done() }
    }

    private func menu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector?, String)]) {
            let m = NSMenu(title: title), i = NSMenuItem()
            for (t, a, k) in items { m.addItem(t == "-" ? .separator() : NSMenuItem(title: t, action: a, keyEquivalent: k)) }
            i.submenu = m
            bar.addItem(i)
        }
        add("Moorenest", [("About Moorenest", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), ("-", nil, ""),
                        ("Hide Moorenest", #selector(NSApplication.hide(_:)), "h"), ("Quit and Stop Watching", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Undo", Selector(("undo:")), "z"), ("-", nil, ""), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                     ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return bar
    }
}

func option(_ name: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: name), a.count > i + 1 else { return nil }
    return a[i + 1]
}

if let folder = option("--render-app-icon") { try renderAppIcon(to: folder); exit(0) }
if CommandLine.arguments.contains("--check") {
    Task { @MainActor in exit(await runChecks() ? 0 : 1) }
    RunLoop.main.run()
}
if CommandLine.arguments.contains("--check-online") {
    Task { @MainActor in exit(await runOnlineChecks() ? 0 : 1) }
    RunLoop.main.run()
}

let app = NSApplication.shared
if let dir = option("--render") { app.setActivationPolicy(.accessory); MainActor.assumeIsolated { renderWindow(to: dir) }; exit(0) }
// `Moorenest --lookup www.example.com` prints what each resolver says.
if let typed = option("--lookup") {
    guard let name = DNS.clean(typed) else { print("Not a domain name"); exit(1) }
    Task {
        let session = Resolver.session()
        var ok = true
        for r in Resolver.known {
            print("\(r.name), \(r.url)")
            for k in Kind.asked {
                do { for (t, v) in try await r.ask(name, k, session).sorted(by: { $0.key.rawValue < $1.key.rawValue }) where !v.isEmpty { print("  \(t.label): \(v.joined(separator: " | "))") } }
                catch { ok = false; print("  \(k.label): \(error.localizedDescription)") }
            }
        }
        exit(ok ? 0 : 1)
    }
    RunLoop.main.run()
}

/// Held until the app ends, also after a crash. False if another copy has it.
func isOnlyCopy() -> Bool {
    try? FileManager.default.createDirectory(at: Watch.folder, withIntermediateDirectories: true)
    let lock = open(Watch.folder.appendingPathComponent("running.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    return lock < 0 || flock(lock, LOCK_EX | LOCK_NB) == 0 || errno != EWOULDBLOCK
}
if !isOnlyCopy() {
    // Opening the running copy again makes it show its window.
    let other = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").first { $0 != .current }
    if let path = other?.bundleURL?.path { try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: [path]).waitUntilExit() }
    exit(0)
}

let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
