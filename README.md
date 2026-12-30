<img src="docs/slop-seal.png" width="130" align="right" alt="PiSlop seal: 100% certified slop, open source">
<img src="docs/icon.png" width="128" alt="Moorenest icon">

# Moorenest

A macOS app that remembers the DNS records of your domains and notifies you when one changes, for example because
somebody got into the account where you manage them. It opens at login and runs in the background, without a menu bar
icon. While its window is closed it has no Dock icon either: open Moorenest again to see the window.

`scripts/build.sh` builds and tests the app, moves it to `~/Applications`, and starts it on first install or if it was
running. Needs macOS 14 or later and only the Command Line Tools. `scripts/uninstall.sh` removes it.

## Use
- **Profiles** keep groups of domains apart, such as yours and those of each client. Each has its own domains, changes and
  accounts. Make, rename and delete them with **Edit Profiles** at the top. All of them are checked, whichever one is shown,
  and with more than one the notification starts with the name of the profile. The interval is the same for all.
- **Every record:** DNS has no way to list the records of a domain, but the service that runs it can. Under **Accounts & DNS**,
  connect Porkbun, Cloudflare or both with a read-only key. Your domains are then added by themselves, and every record is
  watched, also under subdomains that are created later.
  - Porkbun: an API key with the read-only permission, and API access turned on for each domain.
  - Cloudflare: a custom token with Zone: Read and DNS: Read, for all zones.
- **Without an account,** add the domain and each subdomain you use. Subdomains are shown under their domain. Moorenest also asks
  for `*` (the record for every other name), `www`, `_dmarc` and the `_acme-challenge` of each name, where proofs for certificates go, and for the domain's version number, which most DNS services
  raise with every edit. A new version tells that something changed, also when it can't show what.
- The records found first count as the known ones, so look at them once. When they change you get a notification, and the
  window shows the old and the new ones. If the change is yours, click **Accept**. If not, the known records stay there to
  compare with.
- It checks every 15 minutes at first; choose from 5 minutes to 24 hours at the bottom of the window. **Check Now** checks
  everything at once, and the round arrow beside a domain only that one.
- Quitting (⌘Q) stops the watching until you open it again or log in. Closing the window doesn't.

## How it works
- **With an account,** it reads the list of domains and the records of each from the service itself. TTLs, notes and Porkbun's
  URL forwards are not compared. The name servers always come from public DNS, so it also notices when a domain is pointed somewhere else.
- **Public DNS** is asked over HTTPS: Cloudflare (`1.1.1.1`), and Google (`8.8.8.8`) if that fails. A network in
  between can't fake those answers, and an old answer in this Mac's own cache doesn't matter. **So the names you watch are sent
  to Cloudflare, and sometimes to Google.** Under **Accounts & DNS** you can choose others: Quad9 (`9.9.9.10`, which doesn't filter), or a server of
  your own that speaks DNS over HTTPS. The DNS of your network can't be chosen, since it could hide a change.
- When an answer from public DNS differs, the other resolver is asked too. If both agree you hear about it at once; otherwise
  only if the next check says the same. Such a change can stay hidden for as long as its time to live (TTL).
- **Keys** are only kept in the login keychain, and only sent to the service they belong to. The app never changes a record,
  but a key that isn't read-only could be used for that by others. All profiles share one
  keychain item. After a rebuild macOS asks once whether Moorenest may use it; nothing is checked until you answer.
- **Battery:** between checks it does nothing. One timer is left, and macOS may move it a little to combine it with other
  work. A sleeping Mac isn't woken: the check runs after it wakes. Without a network it waits for one. The window only
  exists while it is open.
- If it can't check everything for a whole day while there is a network, it tells you.
- Records, changes and the interval are in `~/Library/Application Support/Moorenest/records.json`, written only when something changes.
- Without an account, names whose addresses rotate can give false alarms.
- It can't see changes at the registrar that don't show in DNS, or DNS that is faked on your network only.

## Checks
`~/Applications/Moorenest.app/Contents/MacOS/Moorenest` with:
- `--check` tests names, DNS answers, the rules for changes, saving, and accounts against made-up servers. The build runs it too.
- `--check-online` starts with a wrong record for example.com and expects one alarm.
- `--lookup <name>` prints what Cloudflare, Google and Quad9 say.
- `--render <dir>` saves pictures of the window in light and dark.

## Bugs and ideas
Open an issue. Pull requests are turned off.

## License
[MIT](LICENSE)

<p align="center"><a href="https://github.com/pislopcom"><img src="docs/pislop-banner.gif" width="468" height="60" alt="Welcome to PiSlop: free Mac apps, 100% open source, 100% slop"></a></p>
