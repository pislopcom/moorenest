# Moorenest

A macOS app in Swift that watches DNS records and notifies about changes. `README.md` says what it does and why; read it first.

## Build and test
- `scripts/build.sh --no-install` builds and runs the checks. The result is `build/Moorenest.app`: delete it when you are done,
  or macOS may open that copy at login.
- `scripts/build.sh` does the same, then **quits the running app, replaces the one in `~/Applications` and starts it again**.
- There is no Xcode project, Swift package or XCTest. `swiftc` compiles `Sources/*.swift` with only the Command Line Tools, for
  macOS 14 and later. No dependencies.
- The tests are in `Sources/Checks.swift`, with a made-up network (`FakeNetwork`). Add one for each change in behavior.
- After a change to the window, look at the pictures from `Moorenest --render <dir>`, in light and dark.

## Files in `Sources`
- `main.swift`: start, command line options, window, menu, notifications, and the lock that allows one copy.
- `Watch.swift`: saved data, the rules for changes, profiles, and the timer.
- `DNS.swift`: DNS messages and the two public resolvers.
- `Accounts.swift`: Porkbun, Cloudflare and the keychain.
- `Window.swift`: the SwiftUI views.

## Keep it this way
- Porkbun and Cloudflare are only ever read. Never add a request that changes something there.
- Keys are only kept in the login keychain and only sent to their own service. Never save, print or log them. Redirects stay refused.
- DNS answers are untrusted: the parser must refuse damaged ones and never crash.
- `records.json` holds the user's known records. Files saved by older versions must still load.
- Between checks the app does nothing: no polling, one timer. The window only exists while it is open.
- One running copy, and one `Moorenest.app` on the Mac.

## Changes
- Update `README.md` when behavior changes.
- No GitHub Actions, CI, or builds on push.
