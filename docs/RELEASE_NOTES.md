# CrossDevice 0.2.0 · 测试版说明草稿

当前版本尚未发布。macOS SwiftUI、Linux GTK 4、Windows WPF 和终端工具共用 `cd-peer`。首次配对请在双方分别核对六位数字。旧版 `v0.1.0` 的 Debian 包属于独立的 Linux X11 协议，无法与本版本配对。每台设备应独立生成身份，不要复制资料目录。

## 本次更新

- 可选的局域网发现显示附近的配对与收件服务。支持手填地址。连接时仍验证已配对设备的固定指纹。
- 支持拖到设备、批量暂停、速度和预计时间、历史搜索与按设备恢复未完成项。恢复后仍需确认发送。
- 在兼容设备间，至少 1 MiB 的文件可从已核验的完整块继续。单文件上限 4 GiB。拒收同名文件，完整校验并保存后返回回执。请为暂存和最终保存预留磁盘空间。
- 剪贴板默认关闭。可单次分享或按设备临时自动同步新复制的纯文本。最长 60 秒，每条最多 4096 个 UTF-8 字节。请勿复制私密内容，过滤不能识别所有秘密。
- 可拖动预览屏幕方向，调整边缘死区。对端屏幕按同尺寸估算。输入交接仅在应用内有效，每次都需批准。

## 安装与验收

请先按相应的 `SHA256SUMS-*.txt` 校验归档。构建与安装细节见[平台指南](platforms.md)。

| 平台 | 测试包和限制 |
| --- | --- |
| macOS 13+ | 对应 CPU 架构的 DMG、应用 ZIP 和独立 CLI。仅本地临时签名，未经 Developer ID 签名或公证 |
| Linux | 便携 tar.gz 含 GTK 启动器和 CLI，另有 `crossdevice-peer` Debian 包。已测 Debian arm64 容器 |
| Windows x86_64 | 自包含工作台 ZIP 需保留两个 EXE，另有独立 CLI ZIP。本地使用 GNU helper，等待 MSVC 和原生窗口验证 |

[验证记录](validation-2026-12-14.md)区分 Mac 回环、Debian 容器互测、交叉编译和实体设备验证。尚未完成三组实体局域网互测。

## English

This is an unpublished 0.2.0 test build. All three desktops share the Rust `cd-peer` helper. Use separate identities, check the six digits on both devices and verify the SHA-256 manifest for your platform. The original `v0.1.0` X11 package uses an incompatible protocol.

- Enable nearby discovery when needed. Manual IP entry remains available. Each connection still checks the paired certificate.
- Restore unfinished items for one device and review the queue before sending. Files of 1 MiB or more can resume from verified blocks on compatible peers. Each file is limited to 4 GiB. Existing files are preserved. Wait for a save receipt.
- Text sharing is disabled by default. Choose a one-time transfer or authorize new text for up to 60 seconds. Each item is limited to 4096 UTF-8 bytes. Avoid secrets.
- Screen placement is a preview with an estimated remote display. Input stays inside the app and requires a separate grant.

The macOS DMG and ZIP use ad hoc signatures. Debian arm64 packages were tested in a container. The local Windows x64 ZIP combines a self-contained WPF build with a GNU helper. Native Windows, MSVC and physical LAN tests are pending.
