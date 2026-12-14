## CrossDevice · 当前协议草稿

macOS SwiftUI、Linux GTK 4、Windows WPF 和 CLI 共用 `cd-peer`。两端核对六位数字后建立信任。可维护设备备注和地址、批量收发、检查逐项保存回执、改名重试或撤销信任。文件按长度与 BLAKE3 摘要校验。单文件最大 4 GiB，保留已有同名文件，中断后需从头发送。

| 系统 | 草稿附件与使用方法 |
| --- | --- |
| macOS 13+ | `CrossDevice-macos-<架构>.zip` 和 `cd-peer-macos-<架构>.tar.gz`。应用仅使用本地临时签名，未经 Developer ID 签名或公证 |
| Linux x86_64 | `cd-peer-linux-x86_64.tar.gz` 包含 CLI、GTK 窗口和安装器。安装系统 Python 3、PyGObject、GTK 4.8+ 与 SVG 支持后，解压运行 `/usr/bin/python3 install.py` |
| Windows x86_64 | `CrossDevice-windows-x86_64.zip` 包含自带 .NET 运行时的 WPF 窗口和 MSVC helper，保留两个程序在同一目录。独立 CLI 包 `cd-peer-windows-x86_64.zip` 内为 `cd-peer.exe`。未使用正式代码签名 |

请先用相应平台的 `SHA256SUMS-*.txt` 核验归档。每台设备首次启动时独立生成身份，切勿跨设备复制资料目录。旧版 `v0.1.0` Debian 包使用独立的 X11 协议，无法与这些客户端配对。

剪贴板默认关闭。仅支持双方明确同意的单次纯文本，最多 4096 个 UTF-8 字节，授权最多 60 秒。避免发送敏感内容。输入协作仅限应用内文字和指针，需逐次接受，未开启全局键鼠。Mac 与同机 Debian 容器已双向传输。Windows 窗口、系统集成与实体网络互传仍需验收。

## Current protocol draft

Compare the six digits on both devices before pairing. The SwiftUI, GTK 4 and WPF desktops share the CLI's protocol. Files are verified by length and BLAKE3 before a save receipt is returned. The limit is 4 GiB per file. Existing files are preserved. Retry interrupted transfers from the beginning.

Verify each archive using the platform's `SHA256SUMS-*.txt`. The macOS app uses ad hoc signing and has no notarization. On Linux, install Python 3, PyGObject, GTK 4.8+ and SVG support before running `/usr/bin/python3 install.py`. On Windows, extract the complete self-contained desktop zip and keep both executables together. A separate zip contains only the MSVC CLI.

Clipboard sharing is off by default. Both devices must authorize a single plain text transfer of up to 4096 UTF-8 bytes within 60 seconds. Avoid sensitive data. Input handoff requires explicit approval and is confined to CrossDevice. Transfers between a Mac and a Debian container have passed. Windows and real LAN combinations still need device testing. The legacy `v0.1.0` X11 Debian package uses a separate protocol and cannot pair with these clients.
