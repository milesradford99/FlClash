<div align="center">

<img src="assets/images/icon.png" alt="FlClash" width="88">

# FlClash ISP

A fork of [FlClash](https://github.com/chen08209/FlClash) with fixed ISP routing on macOS and Linux.

**English** · [简体中文](README_zh_CN.md)

[![Release](https://img.shields.io/github/v/release/chen08209/FlClash?style=flat-square&label=release)](https://github.com/chen08209/FlClash/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/chen08209/FlClash/total?style=flat-square&logo=github)](https://github.com/chen08209/FlClash/releases)
[![License](https://img.shields.io/github/license/chen08209/FlClash?style=flat-square)](LICENSE)
[![Telegram](https://img.shields.io/badge/Telegram-channel-26A5E4?style=flat-square&logo=telegram&logoColor=white)](https://t.me/FlClash)

[macOS ISP guide](macos/NetworkProtection/README.md) · [Fork maintenance](UPSTREAM_SYNC.md) · [Upstream downloads](#upstream-downloads) · [Build from source](#build-from-source)

</div>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="snapshots/preview-dark.png">
    <img alt="FlClash dashboard on a MacBook and a phone" src="snapshots/preview.png" width="92%">
  </picture>
</p>

## Fixed ISP on macOS

One Mihomo Core runs TUN. Regular apps follow the subscription rules. Chrome spaces and selected apps can use fixed ISP or the local network directly. Fixed ISP and regular VPN routes share one VPN node selection.

1. Quit upstream FlClash and stop its TUN if it is running. Open `FlClash ISP.app` and choose **Profiles → Add → Set up VPN and fixed ISP**.
2. Paste an HTTPS subscription link and a `socks5://user:password@host:port` connection string. You can also enter the expected public exit IP.
3. Open **App routing** from the fixed ISP profile card. Create a Chrome space or add an app, choose its route, and complete the macOS TUN authorization prompt.

When the ISP fails, new fixed ISP connections can use another healthy VPN node with the same ISP. If all candidates fail, those connections fail without falling back to plain VPN. An automatic switch leaves existing connections open. Scheduled checks are off by default. When enabled, the default interval is 120 seconds and can be changed in **Link check settings**.

See the [macOS guide](macos/NetworkProtection/README.md) for local signing, packaging, diagnostics and acceptance checks.

## Fixed ISP on Linux

Routing, setup and failover work as on macOS, with these differences:

- The first time TUN starts, polkit asks for an administrator and installs the FlClash Helper service.
- **Add app** lists the programs in the desktop menu and can also take an executable. A snap matches as a whole. Flatpaks and scripts run by a shared interpreter cannot be told apart, so they are not listed.
- Chrome spaces need the `.deb` build of Google Chrome.
- SOCKS5 credentials are stored in `~/.local/share/com.follow.clash/managed_isp/` with mode `0600`, unencrypted.
- The WebRTC policy is written to `/etc/opt/chrome/policies/managed/flclash-isp-webrtc.json`; delete the file to undo it.

Build the Ubuntu 26.04 package with `dart tool/package.dart linux --targets deb --env stable --repository milesradford99/FlClash`.

## Features

- **One app for Android, Windows, macOS and Linux**, with x64 and ARM64 builds on the desktop.
- **mihomo (Clash.Meta) core** with rule routing, proxy groups, latency tests, system proxy and TUN mode.
- **Profiles** from a subscription link or a file, with a built-in editor, override scripts, and custom rules,
  proxies and proxy groups.
- **Live views** of connections, requests, DNS queries and logs.
- **Material You design with Apple-style interaction**: dynamic color, light and dark themes, continuous corners,
  sheets that snap between heights, and layouts that adapt from phones to desktops.
- **Backup and restore** through WebDAV or a local file.
- **Platform touches**: a Quick Settings tile, per-app proxy and Android TV support on Android; a tray menu and
  global hotkeys on the desktop.
- **Open source and ad-free**, licensed under GPL-3.0.

## Upstream downloads

For FlClash ISP, build and sign the single macOS App using the [macOS guide](macos/NetworkProtection/README.md#本机签名与打包).
The downloads below are for upstream FlClash. See its [GitHub Releases](https://github.com/chen08209/FlClash/releases/latest)
and [website](https://chen08209.github.io/FlClash#download).

| Platform | Packages | Notes |
| --- | --- | --- |
| Android | APK for `arm64` (arm64-v8a), `armv7` (armeabi-v7a) and `amd64` (x86_64) | Most phones use `arm64`. Also on the F-Droid repository below. |
| Windows 10 and later | Installer (`.exe`) or portable `.zip`, for x64 and ARM64 | Pick ARM64 on Snapdragon and other ARM laptops. |
| macOS 12 and later | DMG for Apple Silicon and Intel | Also on Homebrew. |
| Linux | `.deb`, `.rpm` and AppImage, for x64 and ARM64 | See the tray note below. |

<p>
  <a href="https://chen08209.github.io/FlClash-fdroid-repo/repo?fingerprint=789D6D32668712EF7672F9E58DEEB15FBD6DCEEC5AE7A4371EA72F2AAE8A12FD"><img alt="Get it on F-Droid" src="snapshots/get-it-on-fdroid.svg" height="56"></a>
  <a href="https://github.com/chen08209/FlClash/releases/latest"><img alt="Get it on GitHub" src="snapshots/get-it-on-github.svg" height="56"></a>
</p>

**Homebrew**

```bash
brew tap chen08209/tap
brew install --cask flclash
```

**macOS first launch**

The app is not notarized, so macOS refuses to open it the first time. After dragging it to Applications, run
`xattr -dr com.apple.quarantine /Applications/FlClash*.app`, or choose Open Anyway under System Settings > Privacy &
Security. Later updates install from inside the app.

**Linux tray icon**

The tray icon is a StatusNotifierItem. KDE Plasma, XFCE and most panels show it as is; GNOME needs the
AppIndicator and KStatusNotifierItem Support extension.

**Unattended desktop**

On Windows and Linux, FlClash starts the core after the disclaimer is accepted. For unattended installs such as a
container, set `FLCLASH_ACCEPT_DISCLAIMER=1` in the app's environment.

## Usage

**Import a profile from a link.** Opening a link in this form imports the subscription into FlClash. The `clashmeta://`
and `flclash://` schemes work the same way.

```text
clash://install-config?url=<URL-encoded subscription link>
```

**Automate on Android.** Tasker, MacroDroid and similar apps can start, stop or toggle the proxy by starting an
activity with one of these actions:

```text
com.follow.clash.action.START
com.follow.clash.action.STOP
com.follow.clash.action.TOGGLE
```

From a computer, the same works over adb:

```bash
adb shell am start -a com.follow.clash.action.TOGGLE
```

## Build from source

You need [Flutter](https://docs.flutter.dev/get-started/install) 3.50 (release builds use 3.50.1),
[Go](https://go.dev/dl/) 1.27 and [Rust](https://rustup.rs/) installed through rustup. Each platform builds on its own
host, except Android, which builds anywhere.

```bash
git clone https://github.com/milesradford99/FlClash.git
cd FlClash
git -c url.https://github.com/.insteadOf=git@github.com: submodule update --init --recursive
flutter pub get
dart run tool/package.dart android   # or windows, macos, linux
```

Packages land in `dist/`. The Go core and the Rust libraries are compiled as part of the Flutter build.

| Platform | Also needed |
| --- | --- |
| Android | Android SDK with the NDK. Add `--arch arm64` to build a single ABI. |
| Windows | GCC (MinGW-w64) for the core and [Inno Setup](https://jrsoftware.org/isinfo.php) 6 for the installer. |
| macOS | Xcode and Node.js. The script installs `appdmg` through npm. |
| Linux | Debian or Ubuntu. The script installs the build packages with apt and downloads `appimagetool`. |

Run `dart run tool/package.dart --help` for the remaining options, such as `--targets` to build only some package formats or `--dry-run` to list the files a run would write.

## Support

Use the [fork pull requests](https://github.com/milesradford99/FlClash/pulls) for ISP changes and the [sync guide](UPSTREAM_SYNC.md) to bring in upstream updates.
For upstream FlClash, see its [Telegram channel](https://t.me/FlClash), [issues](https://github.com/chen08209/FlClash/issues) and [changelog](CHANGELOG.md).

<a href="https://star-history.com/#chen08209/FlClash&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=chen08209/FlClash&type=Date&theme=dark">
    <img alt="Star history" src="https://api.star-history.com/svg?repos=chen08209/FlClash&type=Date" width="640">
  </picture>
</a>

## License

FlClash is released under the [GPL-3.0 license](LICENSE).
