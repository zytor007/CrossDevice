# 三端工作台验证记录 · 2026-12-14

本轮从 `abc2827` 开始。以下记录对应 `a345e1f` 的业务代码和打包脚本。两端均由各自程序初始化独立测试身份。未推送版本标签、未正式签名或发布。

## 实际执行

| 环境 | 验证方式 | 结果和范围 |
| --- | --- | --- |
| macOS 26.5.1 arm64，Rust 1.99.1 | `cargo test --locked --workspace`、全工作区 Clippy、rustfmt | 219 项通过，默认忽略的两项 AppKit 另行运行并通过 |
| macOS SwiftUI 与 AppKit | `./macos/test.sh --windows` | 真实进程配对与重试、批量传输与回执、活动与撤销、原生便笺、独立 NSPasteboard 与本机复制优先通过。使用临时身份检查了浅色与深色剪贴板页面以及切换设备的地址建议 |
| Docker Debian 13.3 arm64，Rust 1.100.1 | 默认成员 `cargo test --locked`、Clippy、release 构建 | 125 项通过，未在容器内执行旧 X11 图形壳全量测试 |
| GTK 4 | `linux/test.sh`、`linux/test-wayland.sh` | Xvfb 和无显示器 Weston 14.0.2 双窗口均通过。包含安装器、模拟文件拖放、队列冲突和逐项重试、设置恢复、隔离系统剪贴板、输入授权与抢回、停止与释放端口。Weston 报缺少拖放光标主题，实际桌面拖放仍待验收 |
| C# 业务层与 macOS 进程 | .NET 10 SDK 运行 `windows/Tests` | 两个独立资料目录、错码、文件、取消、模拟剪贴板写入、交接、撤销与进程退出通过。未运行 Windows UI 或 Windows 系统剪贴板 |
| Windows x64 交叉构建 | macOS 发布 win-x64 自包含 WPF，Debian 使用 MinGW 构建 GNU helper、Clippy 和 `quic_process --no-run` | 生成 GUI、CLI 和进程测试可执行文件。PowerShell 在 Mac 上解压比对两个 ZIP。无 MSVC 运行结果 |
| 打包 | macOS arm64、Linux aarch64、Windows x86_64 测试包 | 5 个归档、3 份 SHA-256 清单、两个内置 helper 与各自独立 CLI 一致。macOS 解压后验证临时签名，Linux 在独立用户目录验证全新安装和覆盖更新。错误版本、改动的归档、意外文件和缺项清单均被拒绝 |

## 双向互测

[互测步骤](interop.md)包含本机回环、Docker Desktop 和真实双机的命令。Mac 本机、Debian 容器内回环及 Mac ↔ Debian 三组都通过 `tools/interop.py`。配对发起方、文件发送方均交换方向。覆盖错误码、拒绝、端口占用、持久信任、Unicode 路径、空文件、重名改名、传输中断与清理、完整重送、撤销后拒收、合成剪贴板回执和应用内输入断线收回。

| 用例 | 字节数 | SHA-256 |
| --- | ---: | --- |
| 大文件重发 | 17,563,648 | `6b0c272f80b532248f0d09ae1bae3a249fea3f96b4e48bc1530fd7ece3e97dfe` |
| Mac 内置 helper ↔ GTK 窗口 | 1,638,425 | `2bcdd35c130e668c80993aed34e98609548ec700b896d00d0cd7bfbf305fd7e6` |

GTK 窗口在 Xvfb 中运行，供 `tools/gtk_interop.py` 启动。额外逐字节检查原文件、同名拒收后保持不变的文件和反向回传文件。大文件用例从头重发，不含断点续传。未做跨机 4 GiB 实传。

## 外部阻塞与发布条件

- [工作流运行 49241953954](https://github.com/zytor007/CrossDevice/actions/runs/49241953954) 的三个作业都未获得 runner，均执行零步。GitHub 注解明确标注账户账单锁定。macOS 的附加容量提示只涉及排队时间。工作流已通过本地 actionlint，代码在 GitHub runner 上的执行结果仍未知。
- 尚需 Windows x64 上的 MSVC 构建、真实进程、WPF 启动及界面检查，实体 Linux 桌面和三对实体局域网设备的双向验证。重点检查权限、系统剪贴板、锁屏、缩放、文件选择器、拖放、关闭进程和防火墙。应用内协作不启用全局输入。
- Cargo 与 macOS 应用均为 `0.1.0`。旧版 `v0.1.0` 标签已有独立 X11 版本。后续发布应使用新版本并复核[草稿说明](RELEASE_NOTES.md)。本机的 Linux 包为 arm64，Windows 包使用 GNU helper。工作流的目标分别是 Linux x86_64 和 Windows MSVC。
