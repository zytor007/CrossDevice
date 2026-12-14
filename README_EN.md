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

CrossDevice transfers files between trusted devices on the same network. The native macOS app and Linux GTK 4 workspace share <code>cd-peer</code> for pairing, sending and receiving. Mac users can also send batches and collaborate on a UTF-8 note.

> **Before downloading** — Build both devices from the same revision for now. The current three-platform packages have not been published. The <code>v0.1.0</code> Debian package on Releases uses the legacy Linux X11 <code>crossdev</code> protocol and cannot pair with current clients.

## Platform status

| Platform | Current protocol | Tested scope |
| --- | --- | --- |
| macOS 13 or later | SwiftUI app and <code>cd-peer</code> | Local pairing, transfers, native notes and bidirectional Mac ↔ Linux transfers passed |
| Linux | GTK 4 workspace and <code>cd-peer</code> | Tested with Xvfb and headless Wayland in a Debian arm64 container. GTK exchanged files with the Mac app’s bundled peer |
| Windows x86_64 | <code>cd-peer.exe</code> CLI | GNU executable and tests cross-linked. MSVC execution and transfers on real Windows machines remain unverified |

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

On Debian or Ubuntu, run these commands from the repository root to install the launcher for your user account.

<pre><code>sudo apt-get install python3-gi gir1.2-gtk-4.0 librsvg2-common
cargo build --locked --release -p cd-sync --bin cd-peer
/usr/bin/python3 linux/install.py target/release/cd-peer</code></pre>

Open **CrossDevice (cd-peer)**. Use **Pair** to compare the six digits on both screens. In **Inbox**, choose a folder and start receiving. On the sender, choose the trusted fingerprint, enter the inbox address and send one file. Wait for **Saved by receiver**. The legacy Debian package is independent of this workspace.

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

See [Linux X11 development notes](docs/linux.md) for the legacy architecture, HTTP console, self-check commands, and known platform limitations. The original [product specification](docs/PRODUCT_SPEC.md) and [implementation plan](docs/IMPLEMENTATION_PLAN.md) are also available.

## Architecture and trust

The workspace keeps two deliberate product paths.

| Directory | Purpose |
| --- | --- |
| `crates/cd-core`, `cd-proto`, `cd-transport`, `cd-sync`, `cd-store` | Shared protocol and transfer logic for macOS, GTK and CLI |
| `crates/cd-x11-*`, `cd-daemon`, `cd-ui` | Linux X11 workspace, retaining its original Rust crate names |
| `linux/` | Current GTK workspace, user installer and two-window integration test |
| `macos/` | SwiftUI workspace, native notes, build scripts, and desktop integration tests |
| `docs/` | User guide, platform notes, specifications, and screenshots |

Current pairing uses a six-digit code verified by both users and a pinned device certificate. QUIC connections use mutual TLS. Device details and activity records are stored locally. Files are written to the inbox only after integrity and trust checks pass. The legacy X11 application maintains separate device records.

## Development and validation

Run the Rust checks on a development machine and the app test on macOS.

```sh
cargo fmt --all -- --check
cargo test --locked --workspace --exclude cd-ui
cargo clippy --locked --workspace --exclude cd-ui --all-targets -- -D warnings
./macos/test.sh
```

Building the Linux X11 graphical shell also requires WebKitGTK, X11, and indicator development packages. CI is configured to check Linux and GTK, build and test the macOS app, and run the MSVC CLI tests on Windows. See the [test matrix](docs/interop.md) for executed checks. The Linux input event loop requires an X11 desktop session. Native Mac panel tests also require macOS.

## Roadmap

Verify the MSVC build and all three OS pairs on real machines. Next steps include device management and a file queue on Linux, a native Windows workspace using the same events, and opt-in clipboard and input support. See the [desktop acceptance criteria](docs/interop.md#桌面能力的下一步).

## License

This project is licensed under the [MIT License](LICENSE).
