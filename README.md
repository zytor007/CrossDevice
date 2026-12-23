<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/crossdevice-dark.svg">
    <img src="docs/images/crossdevice.svg" width="370" alt="CrossDevice">
  </picture>
</p>

<p align="center"><strong>在局域网内传送文件、分享文本，与可信设备协作。</strong></p>

<p align="center">
  <a href="README_EN.md">English</a> ·
  <a href="#平台一览">快速开始</a> ·
  <a href="docs/localization.md">语言与升级</a> ·
  <a href="docs/validation-2026-12-23.md">验收矩阵</a> ·
  <a href="https://github.com/zytor007/CrossDevice/issues/new/choose">反馈问题</a>
</p>

> **0.2.0 尚未发布。** 请从同一提交构建两端。[v0.1.0 Debian 包](https://github.com/zytor007/CrossDevice/releases/tag/v0.1.0) 使用旧版 Linux X11 协议，无法与当前客户端配对。

更新需要手动获取提交或测试包并替换应用。客户端不会自动检查、下载或安装更新，资料目录和收件目录可以在退出应用后保留。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.webp">
    <img src="docs/images/hero.webp" width="920" alt="CrossDevice 在 macOS 上的配对、收件和协作入口">
  </picture>
</p>

## 平台一览

三端共用 Rust 编写的 `cd-peer`，通过 QUIC 和双向 TLS 连接。每台设备独立生成身份，双方核对六位数字后建立信任。在「本机资料」中选择简体中文、English 或跟随系统。

| 从源码开始 | 桌面端 | 已验证的范围 |
| --- | --- | --- |
| [macOS 13+](#macos-工作台) | SwiftUI | Apple Silicon 和 Rosetta 构建与集成测试，双资料配对、文件、便笺和应用内交接 |
| [Linux](#linux-gtk-工作台) | GTK 4 | Debian 13 arm64 容器中的 Xvfb、Weston、升级回退及与同机 Mac 的双向互传 |
| [Windows x64](#windows-wpf-工作台) | WPF | 自包含工作台交叉构建、C# 业务层测试。Windows 原生运行和混合 DPI 待验证 |
| [终端](#跨平台终端工具) | cd-peer | 配对、收件、发送和 JSON 事件。macOS 应用已内置同版本程序 |

[安装与防火墙端口](docs/platforms.md) · [使用指南](docs/guide.md) · [测试版说明](docs/RELEASE_NOTES.md) · [旧版 X11](#linux-x11-工作台)

在两台设备上分别安装 [Rust stable](https://rustup.rs/) 和下文对应平台的依赖。获取源码后核对两端的提交号，再从仓库根目录运行构建命令。

```sh
git clone https://github.com/zytor007/CrossDevice.git
cd CrossDevice
git rev-parse --short HEAD
```

## 第一次传文件

1. **配对。** 一端选择在本机等待，另一端通过[附近发现](docs/guide.md#附近设备)或手填地址连接。双方分别核对并输入对方屏幕上的六位数字。
2. **开启收件。** 接收端选择收件目录并开启收件箱。发送端选择配对设备，确认收件地址，拖入文件并检查目标名称。单文件上限 4 GiB，已有同名文件会保留。
3. **核对回执。** 等待「对方已保存」。进度到达 100% 后仍缺回执，请先核实对方收件箱，再用原任务和原名重试。断线或重启后可[恢复未完成项](docs/guide.md#暂停与恢复)。

## 授权与隐私

- [单次分享](docs/guide.md#单次纯文本剪贴板)和[临时自动同步](docs/guide.md#临时自动同步)默认关闭。一次只授权一台设备，自动同步最长 60 秒，每条最多 4096 个 UTF-8 字节。避免分享敏感内容。
- [屏幕布局与交接](docs/input.md#布局与边缘)限于应用内。双方同意后才交换布局，每次交接都需重新批准。按 Esc 或切走窗口可撤回申请或收回控制。系统级输入保持关闭。
- 默认关窗退出。开启[后台收发](docs/guide.md#收件通知与后台收发)后，隐藏窗口会结束配对、剪贴板与协作，保留文件收发。可从菜单或托盘彻底退出。

## macOS 工作台

需要 Rust stable 与 Xcode Command Line Tools。脚本按本机 CPU 架构生成一个自带 `cd-peer` 的应用，最低支持 macOS 13。

```sh
./macos/build.sh
open target/macos/CrossDevice.app
```

工作台提供多文件发送、保存回执、文件收件箱、协作便笺、设备备注、活动记录和失败后重试。收件地址由接收端界面显示。单次文本剪贴板使用独立端口。详细步骤、双 Mac 试用方法以及终端命令见[使用指南](docs/guide.md)。

## Linux GTK 工作台

如果界面卡顿，GTK 会丢弃在界面队列中等待达到 750 毫秒的输入、交接申请或批准，并停止本次协作。恢复后请重新连接，由对方再次批准。已开启的文件收件可以继续运行。

在 Debian 或 Ubuntu 的仓库根目录运行以下命令，安装当前用户的应用菜单入口。

```sh
sudo apt-get install python3-gi gir1.2-gtk-4.0 librsvg2-common
cargo build --locked --release -p cd-sync --bin cd-peer
/usr/bin/python3 linux/install.py target/release/cd-peer
```

打开 **CrossDevice (cd-peer)**。在「配对设备」核对双方六位数字。接收端开启「本机收件箱」，发送端核对指纹和收件地址后多选或拖入文件。逐项等待「对方已保存」，同名文件可改名后单独重试。工作台记住设备备注、地址、主题、收件目录与最近 100 条活动。

![Linux GTK 工作台的设备发现与配对入口](docs/images/gtk-first.webp)

## Windows WPF 工作台

在 Windows x64 上安装 Rust stable MSVC、Visual Studio C++ Build Tools、Windows SDK、.NET 10 SDK 和 PowerShell 7.3 或更新版本。用 PowerShell 从仓库根目录运行。

```sh
./windows/build.ps1
./target/windows/CrossDevice.exe
```

工作台跟随系统亮暗主题，支持原生文件及目录选择器、拖放、批量收发、撤销信任和应用内协作。自包含程序与 `cd-peer.exe` 要放在同一目录。用 `./windows/test.ps1` 构建并测试，在交互桌面加 `-InteractivePickers` 验证选择器，再用 `./windows/package.ps1` 生成可解压的工作台和独立 CLI 包。详见[平台指南](docs/platforms.md#windows-wpf-工作台)的构建与验证说明。

## 跨平台终端工具

`cd-peer` 使用当前的 QUIC 配对协议。它适合在 Linux 与 Mac 之间配对和传送文件，也可用于不需要图形界面的机器。Mac 应用已经内置同版本的工具。

```sh
cargo build --locked --release -p cd-sync --bin cd-peer
./target/release/cd-peer --lang zh-CN --help
```

在接收端等待配对。双方确认后，再在同一终端启动收件服务。

```sh
peer=./target/release/cd-peer
profile="$HOME/.crossdevice/linux"
name="Linux 工作站"
"$peer" "$profile" "$name" pair-listen 0.0.0.0:49180
"$peer" "$profile" "$name" serve 0.0.0.0:49181 "$HOME/Downloads/CrossDevice"
```

在另一台设备的终端连接上面的监听地址。替换示例 IP 和对方指纹，等收件端显示 LISTENING 后执行最后一行。

```sh
peer=./target/release/cd-peer
profile="$HOME/.crossdevice/studio"
name="Studio Mac"
"$peer" "$profile" "$name" pair 192.168.1.20:49180
"$peer" "$profile" "$name" peers
"$peer" "$profile" "$name" send 192.168.1.20:49181 PEER_FINGERPRINT ./报告.pdf
```

接收端在完整接收、校验文件长度与 BLAKE3 摘要，并复核设备信任之后才保存文件。同名文件会被拒收，单文件上限为 4 GiB。Windows PowerShell 命令见[平台指南](docs/platforms.md)。

## Linux X11 工作台

同一工作区还包括早期 Linux X11 实现，涵盖共享屏幕布局、鼠标键盘交接、系统剪贴板、目录传输、设备白名单以及浏览器控制台。图形壳使用 Tauri。

这套工作台仍然可以从源码构建。历史安装包可在 [Releases](https://github.com/zytor007/CrossDevice/releases/tag/v0.1.0) 查看。它只包含 Linux amd64 的 Debian 包，面向早期 Linux 工作台，不包含当前 macOS 应用。

旧版 Linux 架构、HTTP 控制台、自检命令和已知平台限制收录在 [Linux X11 开发说明](docs/linux.md)。

## 架构与信任

当前客户端和旧版 Linux X11 分别维护协议与设备记录。

| 目录 | 用途 |
| --- | --- |
| `crates/cd-core`、`cd-proto`、`cd-transport`、`cd-sync`、`cd-store` | SwiftUI、GTK、WPF 和终端共用的协议与传输逻辑 |
| `crates/cd-x11-*`、`cd-daemon`、`cd-ui` | 保留原有 Rust crates 包名后的 Linux X11 工作台 |
| `windows/` | WPF 原生窗口、C# 事件处理与集成测试、MSVC 构建与打包脚本 |
| `linux/` | 当前协议的 GTK 窗口、用户级安装器和双窗口集成测试 |
| `macos/` | SwiftUI 工作台、原生便笺、构建脚本与桌面集成测试 |
| [`locales/messages.json`](locales/messages.json) | 三端和命令行共用的简体中文、英文消息 |
| `docs/` | 用户指南、平台说明、验证结果与界面截图 |

当前设备配对使用双方核验的六位代码与固定设备证书。QUIC 连接使用双向 TLS。设备信息和活动记录保存在本机。文件在完成完整性校验和信任检查后才写入收件目录。

## 开发与验证

[参与开发](CONTRIBUTING.md) · [行为准则](CODE_OF_CONDUCT.md) · [使用讨论](https://github.com/zytor007/CrossDevice/discussions) · [安全反馈](SECURITY.md)

在仓库根目录执行检查。最后一条命令仅适用于 macOS。

```sh
python3 tools/check_docs.py
python3 tools/check_locales.py
cargo fmt --all -- --check
cargo test --locked --workspace --exclude cd-ui
cargo clippy --locked --workspace --exclude cd-ui --all-targets -- -D warnings
./macos/test.sh --windows
```

Linux X11 图形壳的构建还需要 WebKitGTK、X11 与指示器开发包。CI 已配置 Linux 工作区与 GTK 集成测试、macOS 应用测试和 Windows MSVC 进程与 WPF 启动测试。实际执行范围见[互测矩阵](docs/interop.md)。Linux 输入泵需要带 X11 的桌面会话。Mac 原生面板测试也需要 macOS。

## 路线图

[12 月 23 日验收矩阵](docs/validation-2026-12-23.md)记录了 4 GiB 延迟回执、三种语言界面和两组 3 小时 50 分钟的 GTK 长测。Windows 原生验收和三组实体设备互测仍待完成。

下一步优先验证 Windows 原生安装和桌面交互，再补齐三组实体设备互传、多屏和 Wi-Fi 切换、外接慢盘及更长的 GTK 负载测试。测试场景和命令见[互测矩阵](docs/interop.md)。

## 许可证

本仓库使用 [MIT License](LICENSE)。
