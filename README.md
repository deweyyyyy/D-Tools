<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="D-Tools icon">
</p>

<h1 align="center">D-Tools</h1>

<p align="center">
  <b>Your computer, a little more magic.</b><br>
  A Liquid Glass drag shelf, per-app volume, FlexDrop sharing and everyday file tools for macOS and Windows.
</p>

<p align="center">
  <a href="https://d-tools.deweysworld.app"><b>Download</b></a> ·
  <a href="#features">Features</a> ·
  <a href="#build-it-yourself">Build</a> ·
  <a href="#code-signing-policy">Code signing</a> ·
  <a href="#privacy">Privacy</a>
</p>

---

D-Tools is a small, free app that lives in your menu bar (Mac) or system tray (Windows) and handles the little things:
moving files between apps, sending them to your phone or a friend, and quick conversions you'd otherwise open three apps for.

## Features

### Mac
- **Drag shelf** – drag anything toward any screen corner and a Liquid Glass shelf appears. Drop files there, then drag them out into any app. Pinned shelves, and new screenshots land on the shelf automatically.
- **Per-app volume** – set the volume and output device for each app, plus system input and output, from the menu bar. Per-app EQ presets and a hotkey (⌥⌘M) that mutes every mic. Event-driven, so it doesn't drain your battery.
- **FlexDrop sharing** – send anything with a big PIN and a QR code, with expiry, burn-after-read and passwords. Get a notice when it's downloaded. Receive by PIN. ⌥⌘D sends the Finder selection.
- **My devices** – sign in with Google and your phone, laptop and other Macs show up in D-Tools. Drop files on one to send; Macs on the same Wi-Fi get them directly.
- **Phone → Mac** – scan a QR code to send from your phone over Wi-Fi, or from anywhere through FlexDrop.
- **File tools** – compress, convert and resize images, OCR (Thai and English), translate, remove backgrounds, merge/split/rotate PDFs, video to MP4 or GIF, rename in bulk. On the shelf, in Finder's right-click menu and in the macOS Share menu.
- **Updates itself** – no reinstalling.

### Windows
- **FlexDrop sharing** – big PIN and QR code, expiry, burn-after-read, passwords, one PIN for many files, receive by PIN, "Downloaded" alerts. Ctrl+Alt+D sends the files selected in File Explorer.
- **File tools** – right-click files → *Show more options* → **D-Tools**: compress, convert and resize images, OCR, merge/split/rotate/compress PDFs, video to MP4, extract audio, ZIP, rename in bulk.
- Installs per user (no admin rights) and updates itself.

Sign in with Google (optional) to send FlexDrop files up to 500 MB instead of 200 MB.

## Install

Get the latest version from **[d-tools.deweysworld.app](https://d-tools.deweysworld.app)**.

| | Requirements |
|---|---|
| Mac | Apple Silicon, macOS 14.2 or later (Liquid Glass on macOS 26) |
| Windows | Windows 10 (version 2004) or Windows 11, 64-bit |

## Build it yourself

### Mac (no Xcode needed)
Needs only the Xcode Command Line Tools (`xcode-select --install`). With `pip3 install dmgbuild` the DMG gets its styled background; without it you get a plain DMG.

```sh
./build.sh
```

This builds `dist/D-Tools.dmg` and installs D-Tools into `/Applications`. If a code-signing identity named
**D-Tools Local Signing** exists in your login keychain the app is signed with it (so macOS keeps its permissions
across updates); otherwise it is signed ad hoc. Publishing to the release site only happens when a publish token is
configured, so a fresh clone never uploads anything.

### Windows (build from Windows, macOS or Linux)
Needs the [.NET 10 SDK](https://dotnet.microsoft.com/download). No Visual Studio needed.

```sh
cd windows
./build-windows.sh          # or: dotnet publish DTools.Windows -c Release
```

The result is a single self-installing `windows/dist/D-Tools.exe`. Every push to `main` is also built by
[GitHub Actions](.github/workflows/build.yml).

## Project layout

```
Sources/DTools/          Mac app (SwiftUI + AppKit): Audio/, Shelf/, UI/, App/
Sources/FlexDropKit/     FlexDrop client shared by the Mac app and its Share extension
Sources/FlexDropShare/   macOS Share-menu extension
Resources/               Info.plist, icons, DMG artwork
windows/DTools.Windows/  Windows app (.NET 10, WPF): Core/, FlexDrop/, Tools/, UI/
updates-worker/          Cloudflare Worker behind d-tools.deweysworld.app (downloads + update feeds)
```

## Privacy

D-Tools does not collect analytics or telemetry, and it has no account of its own. It only connects to the internet for:

- **Update checks** – `d-tools.deweysworld.app/latest.json` (Mac) or `/latest-win.json` (Windows). You can turn automatic updates off.
- **FlexDrop** – only when you send or receive something, sign in, or turn on Phone → Mac "Anywhere" / My devices. Files go to [drop.deweysworld.app](https://drop.deweysworld.app).
- **Google sign-in** – optional, handled in your browser. D-Tools keeps only a sign-in token, in the macOS Keychain or encrypted with your Windows account.

Everything else — the shelf, audio, OCR, image, PDF and video tools — runs entirely on your computer.

## Code signing policy

Windows releases are signed so Windows can verify they really come from this project.

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org).

- **Committers and reviewers:** [Dewey (@deweyyyyy)](https://github.com/deweyyyyy)
- **Approvers:** [Dewey (@deweyyyyy)](https://github.com/deweyyyyy)

Only binaries built by this repository's GitHub Actions workflow from the public source are signed. Every release is
approved manually before signing.

## License

[MIT](LICENSE) © 2026 Dewey’s World

D-Tools uses [QRCoder](https://github.com/codebude/QRCoder) and [PDFsharp](https://github.com/empira/PDFsharp) (both MIT) on Windows.
It isn't affiliated with Apple or Microsoft.
