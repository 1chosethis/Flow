# Flow for macOS

[**Download Flow 1.2.0 for Mac**](https://github.com/1chosethis/Flow/releases/download/v1.2.0/Flow-1.2.0-macOS-universal.zip) · [SHA-256](https://github.com/1chosethis/Flow/releases/download/v1.2.0/SHA256SUMS.txt) · [Русский](README.md) · [Build notes in Russian](docs/BUILD.md) · [Windows](https://github.com/1chosethis/Flow-Windows) · [Arch Linux](https://github.com/1chosethis/Flow-Arch)

Flow brings Happ, TG WS Proxy and ZapretMac together in the macOS menu bar. Click an app name to manage it or its status to investigate a connection problem.

<p align="center">
  <img src="docs/images/panel-en.png" width="46%" alt="Flow connection dashboard">
  <img src="docs/images/startup-en.png" width="46%" alt="Flow startup and language settings">
</p>

## Flow 1.2.0 · Flow Relay (beta)

Open the fifth row to manage per-site profiles. Relay starts off. Choose System to check a homepage, or save two trusted HTTPS CONNECT or loopback SOCKS5 endpoints. Select a proxy and run Compare. Manual pins one path, Suggest recommends a change, and Auto makes a temporary choice after two connection failures and three successful alternative probes. With a detected VPN or uncertain route, only the selected path is checked.

Checks sample homepage HTML, not playback or calls. Relay affects its own window only. No DNS changes or system-wide traffic interception. macOS 14+ is required for proxies and the site window. macOS 13 supports system checks and profiles. Disable any active experimental Flow DNS service before updating.

[Release notes in Russian](docs/RELEASE.md) · [Previous release](https://github.com/1chosethis/Flow/releases/tag/v1.1.1)

## Flow 1.1.1 · DNS stability

- Fixes relay behavior around shortened deadlines, stale timeout results, malformed DNS replies, and TCP load.
- While Flow is running, it rechecks system DNS after network changes and wake. Rollback after confirmed repeated loss is limited to Flow’s own confirmed registration from the current app session; ambiguous DNS events may require manual activation again.
- Before updating from 1.0.0 or 1.1.0, turn off any active Flow automatic DNS protection and confirm removal. **Live VPN compatibility is not yet verified in 1.1.1; keep automatic DNS protection off until a separate live check.** Local and independent regression tests passed but do not validate macOS service registration.

[1.1.1 release notes (Russian)](https://github.com/1chosethis/Flow/releases/tag/v1.1.1) · [Previous release](https://github.com/1chosethis/Flow/releases/tag/v1.1.0)

## Flow 1.1.0 · Reliability and privacy

Service DNS failover now covers only the explicitly listed Apple, YouTube, Discord and GitHub zones. Other names remain with existing macOS/VPN resolvers. Relay deadlines and overload handling, DNS privacy, proxy navigation, stale diagnostics, wake handling, and update/rollback checks were improved.

Before upgrading from 1.0.0, turn off the old automatic DNS protection if it was enabled. After installing 1.1.0, we recommend keeping the scoped service off until your network is validated. If you choose to enable it, wait for the activation check after macOS approval. If previously available fixed DNS names stop resolving in two consecutive checks, Flow attempts to unregister only the new service. If Flow shows **Check DNS scope**, the old registration has not been confirmed to use the new scope. A universal binary is available for Apple Silicon and Intel, ad-hoc signed; it is not Developer ID signed or notarized. The revised privileged service registration, VPN/profile interaction and physical Intel runtime still require separate testing.

[1.1.0 release notes (Russian)](https://github.com/1chosethis/Flow/releases/tag/v1.1.0) · [Changelog (Russian)](CHANGELOG.md)

## A second route for websites

On macOS 14 or later, open **Flow Shield → Protection → Open via proxy**. Enter a site and your own HTTPS CONNECT proxy, such as `https://proxy.example.org:443`, or a running local SOCKS5 client such as `socks5://127.0.0.1:1080`. Replace the examples with real endpoints. Credentials and subscription links are not accepted.

**Check** requests headers through each configured proxy. **Open site** opens the HTTPS homepage in a separate temporary WebKit window. On an initial connection failure Flow can retry once through your optional backup. Direct fallback is disabled. Certificate failures stop the request. **Remember** saves the proxy addresses locally. **Clear** forgets them.

This feature requires your own endpoint. It does not route other apps. SOCKS5 alone does not provide encryption. Your provider can see connection metadata and traffic volume. Flow cannot guarantee access or change how data is billed.

<img src="docs/images/route-en.png" width="426" alt="Proxy window settings from Flow 1.0.0">

Screenshots show the 1.0.0 interface with demonstration data; 1.1.0 updates explanations and error handling.

## Flow Shield

Use the pulse icon to compare recent checks, view events or consult GitHub and Discord status pages. The clock opens optional 5, 15 and 30 minute schedules. Compare short reports manually or use an optional [self-hosted summary server](CommunityServer/README.md). No reports are submitted automatically.

**Connected to Wi-Fi but a site will not load?** Open **Flow Shield**. You can run both checks without installing any other apps or changing your network settings.

- **Network → Check** compares Apple, YouTube, Discord and GitHub using your Mac’s settings and an encrypted DNS lookup (DoH). DNS turns a name like `github.com` into a network address. If the first column shows DNS and the second shows OK, retry. A repeated difference suggests a lookup problem but does not prove tampering. Click a row for details.
- **Test a site** checks the HTTPS homepage of a domain. Paths and query parameters are discarded. The selected DNS service receives the hostname. Use only external names: Flow validates the hostname syntax, not the public reachability of its IP. Do not enter internal or confidential names. The site sees the connecting IP address.
- **DNS protection** offers automatic failover only for the explicitly listed Apple, YouTube, Discord and GitHub zones in 1.1.0. Other names remain with existing macOS/VPN resolvers. A separate macOS profile can cover only these zones or, as an explicit risk choice, all names; the latter may share internal names with a public provider and disrupt LAN/VPN lookup. Profiles have no automatic failover.

<p align="center">
  <img src="docs/images/shield-check-en.png" width="46%" alt="Sample results comparing system and encrypted DNS for GitHub">
  <img src="docs/images/panel-en.png" width="46%" alt="Flow 1.0.0 dashboard example">
</p>

The images above show 1.0.0 demonstration data; the narrower DNS scope in 1.1.0 is described here, not in the older screenshot.

**Service DNS protection is off by default.** Version 1.1.0 limits the daemon to known public service zones, not all DNS. Remove any old Flow DNS profile first. Only if you choose to enable it after a separate compatibility check, turn on **Service DNS protection**, allow Flow under Login Items in System Settings, then return to Flow and wait for the activation result. The service stays active after you quit Flow. Use the same switch to turn it off before moving or removing the app.

When macOS sends a lookup for an allowed service zone to Flow, the daemon asks Quad9 over HTTPS. Other names are refused by the daemon and remain with the existing macOS resolvers under scoped registration. If the request fails, it tries Cloudflare, then Google. The primary provider regains priority after 45 seconds. A valid “domain does not exist” reply does not trigger failover. If all providers fail, the service returns a prompt error while providers are cooling down; there is no plaintext fallback in the daemon. An early local test on one Mac found that the scoped service answered a direct www.apple.com query but macOS failed to resolve the name; turning off Flow restored access. The precise cause remains unconfirmed, and 1.1.1’s activation and network-change safeguards were tested with injected results rather than a second live activation. Turn protection off to restore the previous DNS setup. The provider receives domain names. Flow does not keep a DNS history.

VPNs and custom resolvers can bypass system DNS. Changing DNS cannot guarantee access to a site. Failover was tested in isolation on a Mac.

## Local assistant

Click the **book icon** in chat to browse 14 offline topics for TG WS Proxy and ZapretMac. Click Check separately to run diagnostics.

Type “Why is Telegram not connecting?” or “Why is ZapretMac paused?” in the main panel and press Return. A small built-in neural classifier recognizes troubleshooting topics in Russian and English. Flow combines local checks with written guidance. Ask “How is my network?” for a summary of recent Flow Shield results. The assistant may misunderstand unusual questions. It runs offline without Gemma or LM Studio. Website checks run on demand or on a schedule you enable.

The conversation stays in memory for up to eight exchanges. Clear it with the trash button. Sleep also clears it. Keep keys and subscription links out of chat.

<img src="docs/images/chat-en.png" width="426" alt="Flow explains why ZapretMac is paused">

## Getting started

**Flow 1.2.0** targets macOS 13 or later on Apple Silicon and Intel. Build and regression checks were run on Apple Silicon. The build checks that every bundled Mach-O file includes arm64 and x86_64. Testing on physical Intel hardware and macOS 13 is pending.

1. [Download the universal ZIP](https://github.com/1chosethis/Flow/releases/download/v1.2.0/Flow-1.2.0-macOS-universal.zip), extract it into Applications and open Flow. To build locally, run `zsh build.sh` and then `build/Flow.app/Contents/MacOS/Flow --check` with Swift 6.2+ and the macOS 26+ SDK.
2. Click **Install** next to a missing client. Flow installs [TG WS Proxy](https://github.com/Flowseal/tg-ws-proxy) and [ZapretMac](https://github.com/Flowseal/zapret-mac-discord-youtube) from official releases and lets you choose the [Mac App Store](https://apps.apple.com/app/id6504287215?platform=mac) or [GitHub](https://github.com/Happ-proxy/happ-desktop/releases/latest) for Happ. Open each client once to complete setup. ZapretMac 1.1.2 requires macOS 14+. Bring your own subscription for Happ.
3. Open Flow from the menu bar. Click the blue logo or press `⌘,` in the panel. Use **Apps** to hide unused clients or choose an installed application. Choose **Startup → Flow language** for English, Russian or Match macOS. Other system languages default to English.
4. Click **Check** to test visible services. Click a red result for details, recovery steps and a retry button.

5. Starting with 0.8.2, Flow checks GitHub for its own releases at launch and hourly. A **blue down arrow** appears at the top right when a newer build is available. Hover for its version or click to open Updates. On older builds, or to check all apps, go to **Settings → Updates → Check for updates**. Flow includes prereleases and restarts after a confirmed update. Quit external clients before replacing them. Happ updates through the App Store.

### If macOS blocks Flow

Use these steps only if **Apple can’t verify Flow** or macOS can’t identify the developer. This build has an ad hoc signature and lacks Developer ID signing and Apple notarization. Proceed only if you trust the [download source](https://github.com/1chosethis/Flow/releases) and have verified the ZIP. To check the file in Downloads, run `shasum -a 256 ~/Downloads/Flow-1.2.0-macOS-universal.zip` in Terminal. Compare the result with [SHA256SUMS.txt](https://github.com/1chosethis/Flow/releases/download/v1.2.0/SHA256SUMS.txt). Stop if the hashes differ.

1. Unzip the download, move **Flow.app** to **Applications** and double-click it. Click **Done** in the alert.
2. Open **Apple menu → System Settings → Privacy & Security** and scroll down to **Security**.
3. Find the message naming **Flow**. Click **Open**, then **Open Anyway**. Some macOS versions show **Open Anyway** immediately. Confirm the prompt and enter your Mac login password if requested.
4. Click the three-dot Flow icon in the menu bar at the top of the screen. macOS remembers the exception for this copy.

**No button?** It’s available for [about an hour after a launch attempt](https://support.apple.com/en-us/guide/mac-help/mh40616/mac). Try opening Flow again, then return to settings. On a managed Mac, contact your administrator if opening apps is restricted.

> **If macOS says Flow is damaged or will harm your Mac, don’t open it.** [Compare Apple’s warnings](https://support.apple.com/en-us/102445). Keep macOS protections enabled.

## What gets checked

Click a failed check to see what happened and how to fix it. For example, after recent Telegram connection errors, try opening a new photo. If it loads, wait two minutes and click **Retry**. If it hangs, click **Restart proxy** in the help panel, wait for Telegram to reconnect and try the photo again. **All results** shows technical details.

- **Happ** checks the system VPN profile and makes an HTTPS request to Apple and GitHub through its active tunnel. Manage subscriptions and servers in Happ.
- **TG WS Proxy** checks the port, local Telegram connections, outbound TCP sessions and recent log errors. No messages are sent. Keep MTProto links private.
- **ZapretMac** checks the service, interface and lists. When running, a manual check tests Discord and YouTube endpoints. A VPN pause is expected. Calls and video playback are outside the scope of the test.

Client diagnostics contact those sites on a manual check. Local status refreshes do not change connections. Accessibility access is optional for two menu commands, Test strategies and Original settings. macOS may request administrator approval for service changes.

## Project history

Flow began as an experiment with **Astra 6.3**. [1chosethis](https://github.com/1chosethis) designed the app and tested it on a Mac. **OpenAI Codex** helped write the code, prepare tests and set up the GitHub release workflow.

| Milestone | Moscow time (UTC+3) |
| --- | --- |
| Work started | December 19, 2026, 19:39 |
| **0.1.0** · first menu bar panel | December 19, 2026, 19:51 |
| **0.4.2** · opening and closing animations | December 19, 2026, 23:51 |
| **0.5.0** · bilingual universal build | December 20, 2026, 00:08 |
| **0.6.0** · local troubleshooting assistant | December 20, 2026, 02:48 |
| **0.6.1** · resume a previous troubleshooting topic | December 20, 2026, 02:57 |
| [**0.7.0**](https://github.com/1chosethis/Flow/releases/tag/v0.7.0) · first public prerelease with client installation and update checks | December 20, 2026, 03:23 |
| [**0.7.1**](https://github.com/1chosethis/Flow/releases/tag/v0.7.1) · first stable release with a fix for clipped settings tabs | December 20, 2026, 16:22 |

The first public prerelease took **7 hours and 44 minutes including breaks**, measured from the start of work to publication on GitHub.

Thanks to [Flowseal](https://github.com/Flowseal) for the two projects that inspired Flow. Flow is independently maintained.

## Compatibility and feedback

Flow targets macOS 13 or later. ZapretMac 1.1.2 requires macOS 14 or later. We tested the universal build on Apple Silicon, including the Intel version under Rosetta. Testing on physical Intel hardware and macOS 13 is still pending.

[Report a bug](https://github.com/1chosethis/Flow/issues/new?template=bug.md) · Include your processor, macOS version and the affected app versions. Remove keys, subscription links and personal information before sharing screenshots.

---

If Flow helped, you can chip in for a ChatGPT subscription ☕

**USDT · TRON (TRC-20)**

`TFVdJc4nJQWbQUPbE6Shwr2TdThKKYzDeM`

© 2026 1chosethis
