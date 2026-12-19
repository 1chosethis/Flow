# Flow for macOS

[Русский](README.md) · [Build notes in Russian](docs/BUILD.md)

Flow brings Happ, TG WS Proxy and ZapretMac together in the macOS menu bar. Click an app name to manage it or its status to investigate a connection problem.

<p align="center">
  <img src="docs/images/panel-en.png" width="46%" alt="Flow connection dashboard">
  <img src="docs/images/startup-en.png" width="46%" alt="Flow startup and language settings">
</p>

## Getting started

The 0.5.0 prerelease targets macOS 13 or later on Apple Silicon and Intel. Tested on Apple Silicon running macOS 27.2.1, including the Intel executable under Rosetta. Testing on physical Intel hardware and macOS 13 is pending.

1. Install and configure the clients you use. Flow does not include a VPN subscription, proxy server or system service.
2. Build with `zsh build.sh` using Swift 6.2+ and the macOS 26+ SDK with both architectures. Run `build/Flow.app/Contents/MacOS/Flow --check`. Alternatively, if published, download `Flow-0.5.0-macOS-universal.zip` from Releases and extract it into Applications.
3. Open Flow from the menu bar. Click the blue logo or press `⌘,` in the panel. Use **Apps** to hide unused clients or choose an installed application. Choose **Startup → Flow language** for English, Russian or Match macOS. Other system languages default to English.
4. Click **Check** to test visible services. Click a red result for details, recovery steps and a retry button.

The prerelease is ad hoc signed and has no Developer ID signature or Apple notarization. [macOS may block downloaded builds](https://support.apple.com/en-us/102445). Verify the source before use. Keep macOS protections enabled.

## What gets checked

- **Happ** checks the system VPN profile and makes an HTTPS request to Apple through its active tunnel. Manage subscriptions and servers in Happ.
- **TG WS Proxy** checks the port, local Telegram connections, outbound TCP sessions and recent log errors. No messages are sent. Keep MTProto links private.
- **ZapretMac** checks the service, interface and lists. When running, a manual check tests Discord and YouTube endpoints. A VPN pause is expected. Calls and video playback are outside the scope of the test.

Flow only contacts those sites on a manual check. Local status refreshes do not change connections. Accessibility access is optional for two menu commands, Test strategies and Original settings. macOS may request administrator approval for service changes.

## Project history

Flow was created while testing **Astra 6/3**. The project started on December 19, 2026 at 19:39 Moscow time. The first app was built at 19:51. The bilingual universal build was completed on December 20 at 00:08. Local file timestamps span **4 hours and 29 minutes including breaks**.
