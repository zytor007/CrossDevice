<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/crossdevice-dark.svg">
    <img src="docs/images/crossdevice.svg" width="370" alt="CrossDevice">
  </picture>
</p>

<p align="center"><strong>Send files, share text and collaborate on a local network.</strong></p>

<p align="center">
  <a href="README.md">简体中文</a> ·
  <a href="#platform-status">Quick start</a> ·
  <a href="docs/localization-en.md">Language and upgrades</a> ·
  <a href="docs/validation-2026-12-19.md#english">Test matrix</a> ·
  <a href="https://github.com/zytor007/CrossDevice/issues/new/choose">Report an issue</a>
</p>

> **0.2.0 is an unpublished test build.** Build both devices from the same commit. The [v0.1.0 Debian package](https://github.com/zytor007/CrossDevice/releases/tag/v0.1.0) uses the legacy Linux X11 protocol and cannot pair with current clients.

Updates require a manual download and replacement of the app or a rebuild from the selected commit. The client does not check for, download or install updates automatically. Keep the profile and inbox directories when replacing the application.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark-en.webp">
    <img src="docs/images/hero-en.webp" width="920" alt="CrossDevice on macOS with the pairing and shared note controls">
  </picture>
</p>

## Platform status

All three apps use the Rust `cd-peer` helper over QUIC with mutual TLS. Each device creates a separate identity. Both users verify a six-digit code before trusting a peer. Choose Simplified Chinese, English or System default under **This device**.

| Build from source | Desktop | Verified scope |
| --- | --- | --- |
| [macOS 13+](#macos-workspace) | SwiftUI | Apple Silicon and Rosetta builds and integration tests, pairing across profiles, files, notes and in-app handoff |
| [Linux](#linux-gtk-workspace) | GTK 4 | Xvfb, Weston, upgrades and rollback in Debian 13 arm64, with two-way transfers to the Mac host |
| [Windows x64](#windows-wpf-workspace) | WPF | Self-contained cross-build and C# core tests. Native execution and mixed DPI are pending |
| [Command line](#cross-platform-cli) | cd-peer | Pairing, receiving, sending and JSON events. The Mac app bundles the matching helper |

[Installation and upgrades](docs/localization-en.md) · [Firewall ports](docs/platforms.md#端口与防火墙) · [Test build notes](docs/RELEASE_NOTES.md#english) · [Legacy X11](#linux-x11-workspace)

Install [stable Rust](https://rustup.rs/) and the prerequisites for your platform below. Run the build commands from the repository root on each device.

```sh
git clone https://github.com/zytor007/CrossDevice.git
cd CrossDevice
git rev-parse --short HEAD
```

## Send your first file

1. **Pair the devices.** Wait on one device and connect from the other using discovery or a manual address. Check the six digits on both screens and enter the code shown on the other device.
2. **Open the inbox.** Choose a folder on the receiver and enable receiving. On the sender, select the paired device, confirm the address and drop files into the queue. Check the destination names. Each file can be up to 4 GiB. Existing files are preserved.
3. **Check the receipt.** Wait for **Saved by receiver**. If the progress bar reaches 100% without a receipt, check the inbox before retrying the same task with the original name. After a disconnect or restart, restore unfinished items and review the queue.

## Consent and privacy

- Text sharing starts disabled. Authorize one peer at a time for a single transfer or up to 60 seconds of automatic sharing. Each item is limited to 4096 UTF-8 bytes. Avoid sharing secrets.
- Both users must opt in to exchange display layouts. Each handoff needs fresh approval and stays inside the app. Press Esc or switch away to withdraw a request or take back control. System-wide input stays disabled.
- Closing the workspace quits by default. With background transfers enabled, hiding the window ends pairing, clipboard sharing and collaboration while file transfers continue. Quit from the menu bar or tray.

## macOS workspace

You need Rust stable and the Xcode Command Line Tools. The build script creates an app bundle for the current Mac architecture and includes `cd-peer`. macOS 13 is the minimum supported version.

```sh
./macos/build.sh
open target/macos/CrossDevice.app
```

The workspace includes multi-file sending, save receipts, an inbox, shared notes, device labels, activity history, and retry after failure. The receiving address is shown on the receiver's screen. See the [user guide](docs/guide.md) for setup steps, a two-Mac walkthrough, and CLI commands.

## Linux GTK workspace

If the GTK event loop stalls, the workspace discards input, requests or grants queued for 750 ms or longer and ends the control session. Reconnect and request fresh approval. A running file inbox stays available.

On Debian or Ubuntu, run these commands from the repository root to install the launcher for your user account.

```sh
sudo apt-get install python3-gi gir1.2-gtk-4.0 librsvg2-common
cargo build --locked --release -p cd-sync --bin cd-peer
/usr/bin/python3 linux/install.py target/release/cd-peer
```

Open **CrossDevice (cd-peer)** and compare the six digits on both screens in **Devices**. Choose a receiving folder in **Inbox**. On the sender, verify the fingerprint and address, then select or drop multiple files. Wait for **Saved by receiver** on each item. You can rename and retry a single file. The workspace remembers device aliases, addresses, the inbox, the theme and the last 100 activities.

![Pairing in the Linux GTK workspace](docs/images/gtk-first-en.webp)

## Windows WPF workspace

Install stable Rust MSVC, Visual Studio C++ Build Tools, Windows SDK, .NET 10 SDK and PowerShell 7.3 or later on Windows x64. Run these commands from the repository root in PowerShell.

```powershell
./windows/build.ps1
./target/windows/CrossDevice.exe
```

The app follows the system theme and uses native pickers, drag and drop, a send queue and per-file receipts. Keep the self-contained app alongside `cd-peer.exe`. Run `./windows/test.ps1` to rebuild and exercise the MSVC helper and WPF window, then `./windows/package.ps1` for separate desktop and CLI archives. Add `-InteractivePickers` to the test command on an interactive Windows desktop to exercise file and folder selection.

## Cross-platform CLI

`cd-peer` uses the current QUIC pairing protocol. It is suited to pairing and file transfer between Linux and Mac, and to machines without a graphical interface. The Mac app bundles the same version of the tool.

```sh
cargo build --locked --release -p cd-sync --bin cd-peer
./target/release/cd-peer --lang en-US --help
```

Wait for pairing on the receiver. Once both sides confirm, start the inbox in the same terminal.

```sh
peer=./target/release/cd-peer
profile="$HOME/.crossdevice/linux"
name="Linux workstation"
"$peer" "$profile" "$name" pair-listen 0.0.0.0:49180
"$peer" "$profile" "$name" serve 0.0.0.0:49181 "$HOME/Downloads/CrossDevice"
```

On the sender, replace the example IP and peer fingerprint. Run the last command after the receiver reports LISTENING.

```sh
peer=./target/release/cd-peer
profile="$HOME/.crossdevice/studio"
name="Studio Mac"
"$peer" "$profile" "$name" pair 192.168.1.20:49180
"$peer" "$profile" "$name" peers
"$peer" "$profile" "$name" send 192.168.1.20:49181 PEER_FINGERPRINT ./report.pdf
```

The receiver saves a file only after receiving it completely, checking its length and BLAKE3 digest, and confirming the peer is still trusted. Existing filenames are rejected. The single-file limit is 4 GiB. See the [setup guide](docs/platforms.md) for PowerShell commands.

## Linux X11 workspace

The same workspace also includes the earlier Linux X11 implementation. It covers shared-screen layouts, mouse and keyboard handoff, the system clipboard, directory transfer, device allowlisting, and a browser console. Its graphical shell uses Tauri.

This workspace can still be built from source. The historical [v0.1.0 Release](https://github.com/zytor007/CrossDevice/releases/tag/v0.1.0) contains a Debian package for Linux amd64 only. It targets the earlier Linux workspace and does not include the current macOS app.

See [Linux X11 development notes](docs/linux.md) for the legacy architecture, HTTP console, self-check commands, and known platform limitations.

## Architecture and trust

The workspace keeps two deliberate product paths.

| Directory | Purpose |
| --- | --- |
| `crates/cd-core`, `cd-proto`, `cd-transport`, `cd-sync`, `cd-store` | Shared protocol and transfer logic for SwiftUI, GTK, WPF and CLI |
| `crates/cd-x11-*`, `cd-daemon`, `cd-ui` | Linux X11 workspace, retaining its original Rust crate names |
| `windows/` | WPF app, C# event adapter, tests, MSVC build and packaging scripts |
| `linux/` | Current GTK workspace, user installer and two-window integration test |
| `macos/` | SwiftUI workspace, native notes, build scripts, and desktop integration tests |
| [`locales/messages.json`](locales/messages.json) | Shared Simplified Chinese and English messages for all three apps and CLI |
| `docs/` | User guide, platform notes, test results, and screenshots |

Current pairing uses a six-digit code verified by both users and a pinned device certificate. QUIC connections use mutual TLS. Device details and activity records are stored locally. Files are written to the inbox only after integrity and trust checks pass. The legacy X11 application maintains separate device records.

## Development and validation

[Contributing](CONTRIBUTING.md#english) · [Code of Conduct](CODE_OF_CONDUCT.md#english) · [Discussions](https://github.com/zytor007/CrossDevice/discussions) · [Security reports](SECURITY.md#english)

Run these checks from the repository root. The final command requires macOS.

```sh
python3 tools/check_docs.py
python3 tools/check_locales.py
cargo fmt --all -- --check
cargo test --locked --workspace --exclude cd-ui
cargo clippy --locked --workspace --exclude cd-ui --all-targets -- -D warnings
./macos/test.sh --windows
```

Building the Linux X11 graphical shell also requires WebKitGTK, X11, and indicator development packages. CI is configured to check Linux and GTK, build and test the macOS app, and test the MSVC helper and WPF app on Windows. See the [test matrix](docs/interop.md) for executed checks. The Linux input event loop requires an X11 desktop session. Native Mac panel tests also require macOS.

## Roadmap

The [December 19 matrix](docs/validation-2026-12-19.md#english) covers the three language modes, a resumed 4 GiB transfer and GTK stress tests. Two GTK runs stopped early. A separate 660-cycle run passed, with memory growth and tail latency still under investigation.

Next steps include native Windows tests, physical device pairs on a LAN, monitor and Wi-Fi changes, slow external storage and longer GTK runs. See [interoperability tests](docs/interop.md) for the scenarios and commands.

## License

This project is licensed under the [MIT License](LICENSE).
