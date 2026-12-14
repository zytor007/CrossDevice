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
  <a href="#cross-platform-cli">Cross-platform CLI</a> ·
  <a href="#linux-x11-workspace">Linux X11 workspace</a> ·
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

CrossDevice connects two devices on the same network. Mac users can pair devices, send files in batches, and co-edit a UTF-8 note in the native workspace. The shared `cd-peer` command-line tool establishes trusted connections and transfers files between macOS and Linux. The Rust workspace also retains the earlier Linux X11 workspace so cross-platform development can continue in one repository.

> **Know which version you are using.** The repository currently contains two independent protocol families. The macOS workspace and `cd-peer` use the current pairing protocol. The Linux X11 workspace and the `v0.1.0` Debian package in Releases belong to the earlier `crossdev` version and use a different protocol. They cannot connect directly to `cd-peer`. The current Windows target covers the Rust CLI build. A native Windows desktop workspace and input backend are still in development.

## Platform status

| Platform | Current entry point | Status |
| --- | --- | --- |
| macOS 13 or later | Native workspace and `cd-peer` | Workspace, pairing, file transfer, and shared notes verified |
| Linux | `cd-peer` and the Linux X11 `crossdev` workspace | Bidirectional file transfer between Mac and Linux `cd-peer` verified |
| Windows | Rust CLI target | Target compilation is verified. Real Windows transfer testing is still pending |

See the [cross-platform installation and transfer guide](docs/platforms.md) for first-time pairing, PowerShell examples, and firewall ports. Future version tags build all three platforms and create a draft Release with binaries and checksums.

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

## Cross-platform CLI

`cd-peer` uses the current QUIC pairing protocol. It is suited to pairing and file transfer between Linux and Mac, and to machines without a graphical interface. The Mac app bundles the same version of the tool.

```sh
cargo build --locked --release -p cd-sync --bin cd-peer
```

Start a receiver. Replace the address with the receiver's LAN IP address.

```sh
peer=./target/release/cd-peer
profile="$HOME/.crossdevice/linux"
name="Linux workstation"
"$peer" "$profile" "$name" serve 0.0.0.0:49181 "$HOME/Downloads/CrossDevice"
```

After enabling the inbox in the Mac workspace and approving pairing, the sender can send a file.

```sh
peer=./target/release/cd-peer
profile="$HOME/.crossdevice/studio"
name="Studio Mac"
"$peer" "$profile" "$name" pair 192.168.1.20:49180
"$peer" "$profile" "$name" peers
"$peer" "$profile" "$name" send 192.168.1.20:49181 PEER_FINGERPRINT ./report.pdf
```

The receiver saves a file only after receiving it completely, checking its length and BLAKE3 digest, and confirming the peer is still trusted. Existing filenames are rejected. The single-file limit is 4 GiB. The Windows build status is checked by CI. See [platform status](#platform-status) for current CLI and native workspace support.

## Linux X11 workspace

The same workspace also includes the earlier Linux X11 implementation. It covers shared-screen layouts, mouse and keyboard handoff, the system clipboard, directory transfer, device allowlisting, and a browser console. Its graphical shell uses Tauri.

This workspace can still be built from source. The historical [v0.1.0 Release](https://github.com/zytor007/CrossDevice/releases/tag/v0.1.0) contains a Debian package for Linux amd64 only. It targets the earlier Linux workspace and does not include the current macOS app.

See [Linux X11 development notes](docs/linux.md) for the legacy architecture, HTTP console, self-check commands, and known platform limitations. The original [product specification](docs/PRODUCT_SPEC.md) and [implementation plan](docs/IMPLEMENTATION_PLAN.md) are also available.

## Architecture and trust

The workspace keeps two deliberate product paths.

| Directory | Purpose |
| --- | --- |
| `crates/cd-core`, `cd-proto`, `cd-transport`, `cd-sync`, `cd-store` | Main path for the macOS workspace and cross-platform `cd-peer` |
| `crates/cd-x11-*`, `cd-daemon`, `cd-ui` | Linux X11 workspace, retaining its original Rust crate names |
| `macos/` | SwiftUI workspace, native notes, build scripts, and desktop integration tests |
| `docs/` | User guide, platform notes, specifications, and screenshots |

Current pairing uses a six-digit code verified by both users and a pinned device certificate. QUIC connections use mutual TLS. Device details and activity records are stored locally. Files are written to the inbox only after integrity and trust checks pass. The two workspaces still have separate protocols, device records, and implementation entry points. Interoperability across versions needs its own design and validation.

## Development and validation

Common checks:

```sh
cargo fmt --all -- --check
cargo test --locked --workspace --exclude cd-ui
cargo clippy --locked --workspace --exclude cd-ui --all-targets -- -D warnings
./macos/test.sh
```

Building the Linux X11 graphical shell also requires WebKitGTK, X11, and indicator development packages. CI checks the Linux workspace, builds and tests the macOS app, and compiles and tests the Windows MSVC CLI target on a Windows runner. The Linux input event loop requires an X11 desktop session. Native Mac panel tests also require macOS.

## Roadmap

- Continue Linux support in the current main path while preserving the Linux X11 desktop workspace.
- Expand Windows verification for pairing and file transfer through the Rust CLI build.
- Design device interoperability and data migration between the two existing QUIC implementations.
- Design and validate native Windows input and desktop backends.

## License

This project is licensed under the [MIT License](LICENSE).
