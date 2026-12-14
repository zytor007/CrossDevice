## CrossDevice · 当前协议

macOS 原生工作台、Linux GTK 4 工作台和终端工具共享 `cd-peer`。首次配对请在两台设备上核对六位数字。文件传输支持 Unicode 文件名、完整性检查、保存回执和同名拒收。网络中断后可以使用原配对记录重新发送整个文件。

| 下载项 | 内容与限制 |
| --- | --- |
| macOS | 原生应用 zip 和命令行 tar.gz。未使用 Developer ID 签名和公证 |
| Linux x86_64 | tar.gz 包含 `cd-peer`、GTK 4 窗口和用户级安装器。可单独使用 CLI。图形界面需 Python 3、PyGObject、GTK 4 和 SVG 支持 |
| Windows x86_64 | zip 内为 MSVC 命令行程序。Windows 与 Mac、Linux 的实机互传仍待验收 |

请先用同平台的 `SHA256SUMS-*.txt` 核验归档。Mac 与 Debian 容器中的 GTK 已双向传输。旧版 `v0.1.0` Debian 包使用独立的 X11 协议，无法与这些程序配对。当前协议尚未提供跨平台系统剪贴板和全局键鼠共享。

## Current protocol

The macOS app, Linux GTK 4 workspace and CLI use `cd-peer`. Compare the six digits on both screens. Each transfer verifies the payload and reports a save receipt. Existing files are preserved. Retry interrupted transfers from the beginning.

Verify the archive against the platform’s `SHA256SUMS-*.txt`. The macOS build uses ad hoc signing and has no notarization. Linux users can run the CLI alone or install the GTK frontend with `/usr/bin/python3 install.py` after installing PyGObject, GTK 4 and SVG support. The Windows archive contains the MSVC CLI.

Bidirectional transfer was tested between a Mac and GTK in a Debian container. Real Windows transfers with Mac and Linux remain unverified. The old `v0.1.0` X11 Debian package uses a separate protocol and cannot pair with these builds.
