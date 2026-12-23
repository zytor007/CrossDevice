# Language, installation and profile retention

[简体中文](localization.md) · [Acceptance matrix](validation-2026-12-23.md#english) · [Release notes](RELEASE_NOTES.md#english)

## Choose a language

Open **This device** and use **Language**. System default selects Simplified Chinese for a Chinese system preference and English otherwise. Choose Simplified Chinese, English or the pseudo-localized test option per profile. The test option doubles vowels in English and adds ⟦ ⟧ to expose clipping.

The app saves the selection in a separate `language.txt` inside the device profile. Invalid content falls back to the system setting. Check profile write permissions if saving fails. Changing languages preserves identities, pairing digits, typed addresses and filenames. In GTK, new saved and reconfirmed receipts switch languages with the interface. Searches match the displayed status. Older entries, errors and some live messages retain their original language. Revisit a GTK page to refresh it. End collaboration before reopening a Mac input panel. The OS controls permission prompts, native pickers and notification chrome.

For a single command, use one of the following without changing preferences.

```sh
cd-peer --lang zh-CN --help
cd-peer --lang en-US --help
cd-peer --lang qps-ploc --help
```

For profile commands, the leading `--lang` overrides `CROSSDEVICE_LANG`, then the profile selection and the system language. Use `system` to follow the OS. Mac and GTK also accept the environment override on startup. WPF uses its profile. For automation, consume `--events` JSON. Event names, protocol values, error codes and low-level diagnostics remain stable. Never parse translated captions for port numbers or authorization.

## Install, roll back or remove

Version 0.2.0 is an unpublished test build. Check the platform SHA-256 manifest, stop transfers and collaboration, then quit the app including its tray process. Use disposable test profiles. Keep the inbox and the profile when replacing the app. Each device needs its own identity.

The app does not check for, download or install updates automatically. Commits in the GitHub repository are not pushed to installed clients, and no package repository or background updater is configured. Source builds, DMGs, portable archives, Debian packages and Windows ZIPs require a manual download and replacement. Quit first, verify SHA-256 and keep the profile directory. The Debian package has no automatic update channel.

| Platform | Application files | Default profile to keep |
| --- | --- | --- |
| macOS 13+ | Pick the DMG or ZIP for your CPU. Extract into an empty folder and replace the entire CrossDevice.app. Merging a downgrade can leave resources that break signature verification. Remove only the bundle to uninstall. Ad hoc signature, no notarization | `~/Library/Application Support/CrossDevice/Device` or your chosen directory |
| Linux arm64 | Extract the portable archive and run `/usr/bin/python3 -I install.py` there, or install the matching crossdevice-peer Debian package. To remove a per-user install, remove only `crossdevice/bin` and `applications/app.crossdevice.Peer.desktop` under the data root | `$XDG_DATA_HOME/crossdevice/peer`, usually under `~/.local/share` |
| Windows x64 | Quit from the tray. Extract the desktop ZIP to a new folder. Replace CrossDevice.exe and cd-peer.exe together. Remove only the app folder to uninstall. The GNU helper was cross-built and native checks are pending | `%LOCALAPPDATA%\CrossDevice\Desktop` |

After each change verify identity, trust, language, aliases, inbox and history. Older builds ignore the language selection. Reinstalling the test build should restore it. The migration fixture uses historical source for this protocol. The published X11 package has a different protocol.

## Work with a peer using another language

1. Wait on one device and connect from the other. Compare all six digits before confirming. Clipboard and system input start disabled. Both users must agree to exchange screen information and approve each new control handoff.
2. Check filenames, bytes and estimated time left. Wait for a save receipt after progress reaches 100%. For a missing receipt, check the inbox and retry the same task with its original file and destination name. Preserve existing files on a name conflict. Recheck a changed source and make space on both the staging and destination volumes.
3. Request fresh consent after disconnect or revocation. Stale approvals and input are rejected. Closing exits by default. If background transfers are enabled, hiding the window ends collaboration. Use the menu or tray to quit. Filter activity by direction.

## Extend and test

The [catalog](../locales/messages.json) uses stable keys and numbered slots. A missing translation falls back to English, then to the key. Register new choices, display names, OS mapping and plural forms in the four loaders and update the catalog checks. Insert user values once, after pseudo-localization.

Run `python3 tools/check_locales.py` to check keys, placeholders, Unicode and line breaks. Add `--peer PATH` for CLI help, errors and JSON. With Pillow and Tesseract eng and chi_sim installed, pass `--screenshots DIR` with three locale folders containing the real Mac and GTK first screens. The Mac status check uses the 1040 × 720 point light fixture. On Linux, `linux/test.sh` measures pseudo-localized labels on seven pages at two window sizes. On an interactive Windows desktop, run `./windows/test.ps1` for language changes, resize, tray and port reuse.
