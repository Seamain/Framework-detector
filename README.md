# Framework Detector

[中文](README_zh.md) | **English**

<p align="center">
  <img src="Framework detector/Assets.xcassets/AppIcon.appiconset/app_icon.png" width="128" alt="App Icon">
</p>

Framework Detector is a powerful and elegant macOS application built with SwiftUI that helps you quickly identify the CPU architectures of your installed applications and command-line tools.

## ✨ Features

- **Deep Architecture Detection**: Instantly know if an app is compiled for **Intel**, **Apple Silicon**, or **Universal**.
- **Package Manager Support**: Seamlessly scans software installed via **Homebrew** and **MacPorts**, resolving symlinks to inspect the actual Mach-O binaries.
- **Dynamic Hardware Icons**: The Apple Silicon icon dynamically adapts to match your current Mac model (MacBook, Mac mini, Mac Studio, iMac, Mac Pro).
- **Multi-language Support**: Fully localized in English, Simplified Chinese, and Traditional Chinese.
- **Auto-Updates**: Integrated with **Sparkle** for seamless, automatic OTA updates.
- **Quick Actions**: Right-click any app or package to reveal it in Finder or copy its path.

## 🚀 Installation

1. Download the latest `.zip` release from the [Releases](../../releases) page.
2. Unzip and drag the `Framework detector.app` into your `/Applications` folder.
3. Launch the app!

*(Note: If you encounter a Gatekeeper warning, go to System Settings -> Privacy & Security -> Open Anyway).*

## 🛠️ Build from Source

1. Clone this repository:
   ```bash
   git clone https://github.com/Seamain/Framework-detector.git
   ```
2. Open `Framework detector.xcodeproj` in Xcode 15 or later.
3. Ensure the target device is set to **My Mac**.
4. Press `Cmd + R` to build and run the application.

## 🔐 Permissions

To scan package managers like Homebrew and MacPorts, Framework Detector may require **Full Disk Access** due to macOS sandbox restrictions.
- The app will gently prompt you with instructions to grant this permission in `System Settings -> Privacy & Security -> Full Disk Access` if necessary.

## 🔄 Sparkle Updates

This app supports OTA updates via the [Sparkle Framework](https://sparkle-project.org). 
If you are compiling this project yourself and want to distribute it:
1. Ensure the Sparkle dependency is added via Swift Package Manager.
2. Generate your EdDSA keys (`generate_keys` tool) and place the **`SUPublicEDKey`** in your `Info.plist`.
3. Set your **`SUFeedURL`** in the `Info.plist` to point to your `appcast.xml` hosted on GitHub Pages or your own server.

## 🤖 Automated builds & releases

Two GitHub Actions workflows live in `.github/workflows/`:

- **`ci.yml`** — builds the app in Release and runs the unit tests (`swift test`) on every push to `master`/`develop` and on every pull request.
- **`release.yml`** — builds, signs, notarises and packages the DMG.

The unit tests are shared between the Xcode test target and `Package.swift`. CI runs them through SwiftPM because GitHub-hosted macOS runners never finish the app-hosted test handshake; locally you can use either `⌘U` in Xcode or `swift test`.

How to trigger a release:

| Trigger | Result |
| --- | --- |
| Push a tag such as `v1.1.2` | Publishes a GitHub Release with `Framework-detector-1.1.2.dmg`, and commits a refreshed `appcast.xml` to the default branch (served at the `SUFeedURL`, `https://fd.seamain.org/appcast.xml`) |
| *Actions → Release DMG → Run workflow* | Uploads the DMG as a workflow artifact. Tick **publish** to also create a release. |

The tag drives the version: `v1.2.3` is built as `MARKETING_VERSION = 1.2.3` and `CURRENT_PROJECT_VERSION = 10203` — a build number that always grows, which is what Sparkle compares when deciding whether an update is newer.

### Repository secrets

| Secret | Needed for | Purpose |
| --- | --- | --- |
| `SPARKLE_PRIVATE_KEY` | publishing | EdDSA private key matching `SUPublicEDKey` in `Framework-detector-Info.plist` (export it with Sparkle's `generate_keys -x`). The workflow refuses to publish if the key does not match the app. |
| `MACOS_CERTIFICATE` | signing | base64 of the *Developer ID Application* `.p12` |
| `MACOS_CERTIFICATE_PASSWORD` | signing | password of that `.p12` |
| `APPLE_TEAM_ID` | signing | optional — derived from the certificate when omitted |
| `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`, `APPLE_API_PRIVATE_KEY` | notarising | App Store Connect API key (`.p8`, base64-encoded) |

Without the certificate secrets the app is still built and packaged, but only ad-hoc signed: Gatekeeper warns on first launch and the build is not notarised. Without `SPARKLE_PRIVATE_KEY` no appcast is produced and the workflow refuses to publish a release, because existing installs would never see the update.

## 📄 License

This project is licensed under the MIT License. Feel free to use, modify, and distribute it.
