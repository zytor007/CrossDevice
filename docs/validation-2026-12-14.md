# 三端工作台验证记录 · 2026-12-14

## 0.2.0 测试版

本轮基于 `6048cd1`，应用与测试包对应 `f5a4734e95f4fde4680c21b9ea78ccb1466d369a`。未推送版本标签、未公开发布、未使用正式代码签名。设备均以独立临时资料启动，剪贴板测试仅使用合成数据和隔离剪贴板。

| 环境 | 实际执行和结果 |
| --- | --- |
| macOS 26.5.1 arm64，Rust 1.99.1 | 全工作区 223 项通过，另跑 2 项离屏 AppKit 和 1 项组播测试通过。fmt、全工作区 Clippy、Ruff、actionlint、文档与版本检查通过 |
| SwiftUI、AppKit | arm64 原生和 x86_64 Rosetta 执行 `./macos/test.sh --windows` 通过。配对、收据、冲突、暂停、按设备重开队列、独立 NSPasteboard 双向同步、敏感标记、便笺和撤销均覆盖。Intel 实机待验收 |
| Debian 13.3 arm64 容器，Rust 1.92.0 | 默认成员 129 项和额外 1 项组播通过，Clippy 与 release 构建通过。未在容器执行旧 X11 图形壳全工作区测试 |
| GTK 4 | Xvfb 和 Weston Wayland 双窗口通过。覆盖手动地址优先、重开未完成项、模拟拖放、保存回执、隔离文本同步、模拟 logind 锁定、输入抢回和停止监听。Weston 提示缺少拖放光标主题，实体桌面仍需检查 |
| Windows 业务层 | 在 Mac 用 .NET 10 和本机真实 helper 跑两个独立身份。恢复前重新读取信任、冲突改名、取消、临时文本管道、应用内交接、撤销和端口释放通过 |
| Windows 交叉构建 | Debian 上 GNU x64 Clippy、release helper 与 `quic_process --no-run` 链接通过。Mac 上 WPF win-x64 自包含发布与 PowerShell 双 ZIP 解压比对通过。未执行 Windows 二进制文件 |

### 传输证据

| 场景 | 实际字节数 | SHA-256 |
| --- | ---: | --- |
| Mac arm64 回环，4 GiB 中断后从 1 MiB 继续 | 4,294,967,296 | `feeef8d544c60010f8eb77a4172b1810c9d5f2755f62eadd348223b4bd390316` |
| Mac 与同机 Debian 容器，双向中断并重启 | 17,563,648 | `6b0c272f80b532248f0d09ae1bae3a249fea3f96b4e48bc1530fd7ece3e97dfe` |
| Mac 内置 helper 与 Debian Xvfb GTK 窗口，双向正常收发和同名保护 | 1,638,425 | `2bcdd35c130e668c80993aed34e98609548ec700b896d00d0cd7bfbf305fd7e6` |

`tools/transfer_check.py --limit` 验证上限加 1 字节在连接前拒绝、等于上限时两端保存回执一致且检查点已清理。`--previous` 使用基线 `6048cd1` 的真实二进制验证两个方向均可回退到原文件协议。最新 Mac ↔ Docker CLI 两方向均从 1,048,576 字节恢复。协议测试覆盖源变动、错误块摘要、前缀损坏、撤权、非法名称、断线与重启。没有做跨实体机器的 4 GiB 测试。

Mac 和 Debian 各自的独立进程可以发现本系统的测试服务。跨 Docker 虚拟网络同时监听 12 秒未发现对方，文件互测走手动 UDP 映射。设备发现、真实局域网互传和防火墙行为需分别验收。复测见[互测矩阵](interop.md)。

### 构建物与回归处理

- 两种 Mac 架构各有 DMG、ZIP 和 CLI。DMG 已挂载，验证应用临时签名并比较 helper。Debian arm64 便携归档完成用户目录覆盖安装，`.deb` 通过安装、同版本覆盖、卸载和保留测试数据检查。Windows x64 生成工作台与 CLI 两份 ZIP。
- 每个 Mac 架构分别搭配同一组 Debian 与 Windows 归档，校验 7 个包和 3 份清单。错误版本、额外文件、改动 DMG 和缺失清单条目均被拒绝。合计 10 个独立归档，统一 SHA-256 清单复核通过。未做 Windows 安装与升级或跨版本 Debian 升级。
- 一次自动化便笺断言发现额外键入，已将 AppKit 测试改为不激活且不显示窗口。新增焦点与可见性断言后两项测试连续三轮通过。检查离屏截图后调整了深色设备菜单、空队列按钮和 GTK 布局换行。

### 待验收与限制

- [GitHub Actions 49294358934](https://github.com/zytor007/CrossDevice/actions/runs/49294358934) 对应最新测试包源码提交。三个作业未分配 runner，执行零步，注解为账户账单锁定。当前主机没有可运行 WPF 的 Windows 会话。MSVC、Windows 原生窗口、系统剪贴板、缩放、选择器、防火墙、端口清理及两组涉及 Windows 的互测均待验证。
- 未完成实体 Mac、Linux、Windows 局域网验收。没有进行系统级键鼠接管。跨屏预览暂按同尺寸估算对端，真实屏幕交换、旋转与多屏热插拔需进一步适配和实测。后台托盘、系统通知、开机启动和无人值守自动重连尚未启用。
- 临时自动同步限纯文本。真实锁屏、睡眠、会话切换和各平台敏感标记需继续用隔离环境测试。见[使用指南](guide.md)。

---

## 上一轮归档 · 0.1.0 工作区

本轮从 `abc2827` 开始。以下记录对应 `a345e1f` 的业务代码和打包脚本。两端均由各自程序初始化独立测试身份。未推送版本标签、未正式签名或发布。

### 实际执行

| 环境 | 验证方式 | 结果和范围 |
| --- | --- | --- |
| macOS 26.5.1 arm64，Rust 1.99.1 | `cargo test --locked --workspace`、全工作区 Clippy、rustfmt | 219 项通过，默认忽略的两项 AppKit 另行运行并通过 |
| macOS SwiftUI 与 AppKit | `./macos/test.sh --windows` | 真实进程配对与重试、批量传输与回执、活动与撤销、原生便笺、独立 NSPasteboard 与本机复制优先通过。使用临时身份检查了浅色与深色剪贴板页面以及切换设备的地址建议 |
| Docker Debian 13.3 arm64，Rust 1.100.1 | 默认成员 `cargo test --locked`、Clippy、release 构建 | 125 项通过，未在容器内执行旧 X11 图形壳全量测试 |
| GTK 4 | `linux/test.sh`、`linux/test-wayland.sh` | Xvfb 和无显示器 Weston 14.0.2 双窗口均通过。包含安装器、模拟文件拖放、队列冲突和逐项重试、设置恢复、隔离系统剪贴板、输入授权与抢回、停止与释放端口。Weston 报缺少拖放光标主题，实际桌面拖放仍待验收 |
| C# 业务层与 macOS 进程 | .NET 10 SDK 运行 `windows/Tests` | 两个独立资料目录、错码、文件、取消、模拟剪贴板写入、交接、撤销与进程退出通过。未运行 Windows UI 或 Windows 系统剪贴板 |
| Windows x64 交叉构建 | macOS 发布 win-x64 自包含 WPF，Debian 使用 MinGW 构建 GNU helper、Clippy 和 `quic_process --no-run` | 生成 GUI、CLI 和进程测试可执行文件。PowerShell 在 Mac 上解压比对两个 ZIP。无 MSVC 运行结果 |
| 打包 | macOS arm64、Linux aarch64、Windows x86_64 测试包 | 5 个归档、3 份 SHA-256 清单、两个内置 helper 与各自独立 CLI 一致。macOS 解压后验证临时签名，Linux 在独立用户目录验证全新安装和覆盖更新。错误版本、改动的归档、意外文件和缺项清单均被拒绝 |

### 双向互测

[互测步骤](interop.md)包含本机回环、Docker Desktop 和真实双机的命令。Mac 本机、Debian 容器内回环及 Mac ↔ Debian 三组都通过 `tools/interop.py`。配对发起方、文件发送方均交换方向。覆盖错误码、拒绝、端口占用、持久信任、Unicode 路径、空文件、重名改名、传输中断与清理、完整重送、撤销后拒收、合成剪贴板回执和应用内输入断线收回。

| 用例 | 字节数 | SHA-256 |
| --- | ---: | --- |
| 大文件重发 | 17,563,648 | `6b0c272f80b532248f0d09ae1bae3a249fea3f96b4e48bc1530fd7ece3e97dfe` |
| Mac 内置 helper ↔ GTK 窗口 | 1,638,425 | `2bcdd35c130e668c80993aed34e98609548ec700b896d00d0cd7bfbf305fd7e6` |

GTK 窗口在 Xvfb 中运行，供 `tools/gtk_interop.py` 启动。额外逐字节检查原文件、同名拒收后保持不变的文件和反向回传文件。大文件用例从头重发，不含断点续传。未做跨机 4 GiB 实传。

### 外部阻塞与发布条件

- [工作流运行 49241953954](https://github.com/zytor007/CrossDevice/actions/runs/49241953954) 的三个作业都未获得 runner，均执行零步。GitHub 注解明确标注账户账单锁定。macOS 的附加容量提示只涉及排队时间。工作流已通过本地 actionlint，代码在 GitHub runner 上的执行结果仍未知。
- 尚需 Windows x64 上的 MSVC 构建、真实进程、WPF 启动及界面检查，实体 Linux 桌面和三对实体局域网设备的双向验证。重点检查权限、系统剪贴板、锁屏、缩放、文件选择器、拖放、关闭进程和防火墙。应用内协作不启用全局输入。
- Cargo 与 macOS 应用均为 `0.1.0`。旧版 `v0.1.0` 标签已有独立 X11 版本。后续发布应使用新版本并复核[草稿说明](RELEASE_NOTES.md)。本机的 Linux 包为 arm64，Windows 包使用 GNU helper。工作流的目标分别是 Linux x86_64 和 Windows MSVC。
