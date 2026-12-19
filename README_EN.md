<p align="center">
  <a href="https://github.com/zytor007/CrossDevice">
    <img src="docs/images/crossdevice.svg" width="410" alt="CrossDevice">
  </a>
</p>

<p align="center"><strong>Connect trusted devices. Let files and collaboration flow.</strong></p>

<p align="center">
  <a href="README.md">简体中文</a> ·
  <a href="https://github.com/zytor007/CrossDevice/releases">Releases</a> ·
  <a href="docs/platforms.md">Cross-platform setup</a> ·
  <a href="#macos-workspace">macOS workspace</a> ·
  <a href="#linux-gtk-workspace">Linux GTK workspace</a> ·
  <a href="#windows-wpf-workspace">Windows workspace</a> ·
  <a href="#cross-platform-cli">Cross-platform CLI</a> ·
  <a href="#linux-x11-workspace">Legacy Linux X11</a> ·
  <a href="#development-and-validation">Development</a>
</p>

<p align="center">
  <img src="docs/images/hero.webp#gh-light-mode-only" alt="CrossDevice macOS workspace in light mode">
  <img src="docs/images/hero-dark.webp#gh-dark-mode-only" alt="CrossDevice macOS workspace in dark mode">
</p>

<p align="center">
  <img alt="Rust stable" src="https://img.shields.io/badge/Rust-stable-DEA584?logo=rust&logoColor=white">
  <img alt="macOS 13 or later" src="https://img.shields.io/badge/macOS-13%2B-1D2928?logo=apple&logoColor=white">
  <img alt="QUIC transport" src="https://img.shields.io/badge/Transport-QUIC-277E73">
  <img alt="MIT license" src="https://img.shields.io/badge/License-MIT-BBE46A?labelColor=1D2928">
</p>

CrossDevice connects trusted devices on the same network. The macOS SwiftUI, Linux GTK 4 and Windows WPF workspaces share `cd-peer`. **0.2.0 is an unpublished test build.**

Choose Simplified Chinese, English or System default under **This device**. Each device profile keeps its own language. See [language and upgrade instructions](docs/localization-en.md) and the [acceptance matrix](docs/validation-2026-12-19.md#english).

- Opt in to nearby discovery on both devices or enter an IP and port. DNS-SD advertises active pairing and inbox services. Choose among a paired device’s advertised addresses on the send page. Manual choices survive discovery refreshes and alias edits for the same recipient. Listening addresses refresh after an interface change, and an offline device does not recommend loopback to another device. Verify the address again when changing recipients. Check the six digits on both screens before trusting a device.
- Drop files on a device, pause a batch or restore unfinished items after a restart. Review the destination before sending again. Keep the same peer, source path, target name and inbox. Compatible clients verify the source and the received prefix before resuming in 1 MiB blocks. The receiver checks staging and destination space when available. The queue distinguishes source verification, connection setup, inbox negotiation, resume checks and delivery. A five-second pause in progress prompts you to check the source drive or the network. A full progress bar still requires a save receipt. If it is missing, check the recipient’s inbox before retrying.
- Share text once or authorize automatic sharing of new text for up to 60 seconds with one peer. Both sides must agree on the direction. Sharing starts disabled, requires fresh consent after disconnect and is limited to 4096 UTF-8 bytes per item. Avoid sensitive data. Filtering cannot detect every secret.
- Both users can opt in to [display layout exchange](docs/input.md) for one session. The preview uses reported display sizes or estimates them from logical dimensions. Select a monitor on each device, drag to adjust placement and offset, set dead zones and save. The preview marks the usable part of the edge. Reduce the offset if the overlap is too small. Moving to the chosen edge inside the app requests a handoff. After approval, motion continues from the landing point. Press Esc or switch away to withdraw a request or take back control.
- The requester can keep moving while consent is pending. The first approved point uses the latest valid position. Moving through a dead zone preserves the last valid point. After approval near a corner, move back through the center of the pad to regain access to both ends. A stale layout reply cannot re-enable an edge after editing, disabling or saving again.
- Inspect and discard individual transfer checkpoints under **This device**. Receipt notifications and background transfers are optional for the current run. By default, closing the workspace exits the app.

> **Before downloading** — Build both devices from the same revision for now. The current three-platform packages have not been published. The <code>v0.1.0</code> Debian package on Releases uses the legacy Linux X11 <code>crossdev</code> protocol and cannot pair with current clients.

## Platform status

| Platform | Current protocol | Tested scope |
| --- | --- | --- |
| macOS 13 or later | SwiftUI app and <code>cd-peer</code> | Apple Silicon and Rosetta tests covered transfers, native notes, display exchange and pointer placement after approval |
| Linux | GTK 4 workspace and <code>cd-peer</code> | Xvfb and headless Weston tests passed in a Debian 13 arm64 container. Tests covered two-way transfers with the Mac host, recovery after receipt loss, portable upgrades and Debian reinstall and removal |
| Windows x86_64 | WPF and <code>cd-peer.exe</code> | Cross-published a self-contained WPF single-file ZIP with .NET 10.0.405 and passed C# core process tests on macOS. The GNU peer and test executable were cross-linked. Native Windows execution remains unverified because the GitHub runner is blocked by an account billing lock |

[Setup and firewall ports](docs/platforms.md) · [Test matrix](docs/interop.md) · [Upcoming release notes](docs/RELEASE_NOTES.md)

## macOS workspace

You need Rust stable and the Xcode Command Line Tools. The build script creates an app bundle for the current Mac architecture and includes `cd-peer`. macOS 13 is the minimum supported version.

```sh
./macos/build.sh
open target/macos/CrossDevice.app
```

For first-time pairing, one device selects **Wait on this Mac** and the other selects **Connect to a device**. Verify the same six-digit code on both devices to establish trust. If nearby-device discovery is unavailable, enter the peer's IP address and port manually.

The workspace includes multi-file sending, save receipts, an inbox, shared notes, device labels, activity history, and retry after failure. The receiving address is shown on the receiver's screen. See the [user guide](docs/guide.md) for setup steps, a two-Mac walkthrough, and CLI commands.

### Screenshots

| Paired devices | Pairing flow |
| --- | --- |
| ![CrossDevice paired devices](docs/images/devices.png) | ![CrossDevice pairing screen](docs/images/pairing.png) |

| File activity and save receipts | Dark workspace |
| --- | --- |
| ![CrossDevice file activity](docs/images/activity.png) | ![CrossDevice workspace in dark mode](docs/images/workspace-dark.png) |

## Linux GTK workspace

If the GTK event loop stalls, the workspace discards input, requests or grants queued for 750 ms or longer and ends the control session. Reconnect and request fresh approval. A running file inbox stays available.

On Debian or Ubuntu, run these commands from the repository root to install the launcher for your user account.

<pre><code>sudo apt-get install python3-gi gir1.2-gtk-4.0 librsvg2-common
cargo build --locked --release -p cd-sync --bin cd-peer
/usr/bin/python3 linux/install.py target/release/cd-peer</code></pre>

Open **CrossDevice (cd-peer)** and compare the six digits on both screens in **Devices**. Choose a receiving folder in **Inbox**. On the sender, verify the fingerprint and address, then select or drop multiple files. Wait for **Saved by receiver** on each item. You can rename and retry a single file. The workspace remembers device aliases, addresses, the inbox, the theme and the last 100 activities.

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
| `docs/` | User guide, platform notes, test results, and screenshots |

Current pairing uses a six-digit code verified by both users and a pinned device certificate. QUIC connections use mutual TLS. Device details and activity records are stored locally. Files are written to the inbox only after integrity and trust checks pass. The legacy X11 application maintains separate device records.

## Development and validation

Run the Rust checks on a development machine and the app test on macOS.

```sh
cargo fmt --all -- --check
cargo test --locked --workspace --exclude cd-ui
cargo clippy --locked --workspace --exclude cd-ui --all-targets -- -D warnings
./macos/test.sh --windows
```

Building the Linux X11 graphical shell also requires WebKitGTK, X11, and indicator development packages. CI is configured to check Linux and GTK, build and test the macOS app, and test the MSVC helper and WPF app on Windows. See the [test matrix](docs/interop.md) for executed checks. The Linux input event loop requires an X11 desktop session. Native Mac panel tests also require macOS.

## Roadmap

The December 18 test build shows usable screen edges, dead zones and the projected entry point while dragging. Center or reset the layout before saving. The batch counter only advances on save receipts. When an inbox advertises several addresses, the app prefers the last successful one if it is still advertised for that device. Manual choices stay pinned until you restore the suggestion or change recipients.

Before reporting a send as complete, the helper rechecks the source file identity, length and modification time. An equal-size rewrite or path replacement aborts the send. If a save receipt is lost, check the inbox and retry with the same name. Compatible peers can confirm the original save when the record is still valid and the file matches. The [validation report](docs/validation-2026-12-18.md) covers Mac loopback, Debian on the same host, receipt loss, simulated jitter and Windows cross-compilation. Native MSVC and WPF, physical display changes and all three physical LAN combinations still need validation. System-wide input remains disabled. The local Windows ZIP uses a GNU helper. Version 0.2.0 remains unpublished, without production signing or notarization.

## License

This project is licensed under the [MIT License](LICENSE).
