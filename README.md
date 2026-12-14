<p align="center">
  <a href="https://github.com/zytor007/CrossDevice">
    <img src="docs/images/crossdevice.svg" width="410" alt="CrossDevice">
  </a>
</p>

<p align="center"><strong>把可信设备连在一起，让文件与协作自然流动。</strong></p>

<p align="center">
  <a href="README_EN.md">English</a> ·
  <a href="https://github.com/zytor007/CrossDevice/releases">Releases</a> ·
  <a href="docs/platforms.md">跨平台安装与互传</a> ·
  <a href="#macos-workspace">macOS 工作台</a> ·
  <a href="#cross-platform-peer">跨平台终端</a> ·
  <a href="#linux-x11-workspace">Linux X11 工作台</a> ·
  <a href="#development">开发与验证</a>
</p>

<p align="center">
  <img src="docs/images/hero.webp#gh-light-mode-only" alt="CrossDevice macOS 工作台浅色界面">
  <img src="docs/images/hero-dark.webp#gh-dark-mode-only" alt="CrossDevice macOS 工作台深色界面">
</p>

<p align="center">
  <img alt="Rust stable" src="https://img.shields.io/badge/Rust-stable-DEA584?logo=rust&logoColor=white">
  <img alt="macOS 13 or later" src="https://img.shields.io/badge/macOS-13%2B-1D2928?logo=apple&logoColor=white">
  <img alt="QUIC transport" src="https://img.shields.io/badge/Transport-QUIC-277E73">
  <img alt="MIT license" src="https://img.shields.io/badge/License-MIT-BBE46A?labelColor=1D2928">
</p>

CrossDevice 面向同一网络中的两台设备。Mac 用户可在原生工作台里配对、批量发送文件，并与另一台设备协作编辑 UTF-8 便笺。共享终端工具 <code>cd-peer</code> 可在 macOS 和 Linux 之间建立可信连接并传送文件。Rust 工作区也保留早期的 Linux X11 工作台，方便在同一个仓库继续推进跨系统支持。

> **先了解版本关系。** 仓库保留了两套独立协议。macOS 工作台和 <code>cd-peer</code> 使用当前配对协议。Linux X11 工作台和 Releases 中的 <code>v0.1.0</code> Debian 包属于早期 <code>crossdev</code> 版本，使用另一套协议，不能与 <code>cd-peer</code> 直接互连。当前 Windows 目标先覆盖 Rust 终端程序。Windows 原生桌面工作台和输入后端仍在适配。

## 平台一览

| 平台 | 当前入口 | 状态 |
| --- | --- | --- |
| macOS 13 及以上 | 原生工作台与 <code>cd-peer</code> | 工作台、配对、文件传输和便笺已验证 |
| Linux | <code>cd-peer</code> 与 Linux X11 <code>crossdev</code> | Mac 与 Linux 的 <code>cd-peer</code> 已完成双向文件传输验证 |
| Windows | Rust 终端工具目标 | 目标编译已验证，Windows 实机互传仍待验收 |

首次配对、各系统安装方式、PowerShell 示例和防火墙端口见[跨平台安装与互传](docs/platforms.md)。后续版本标签会触发三平台构建，并创建包含二进制包与校验值的草稿 Release。

## macOS 工作台

需要 Rust stable 与 Xcode Command Line Tools。脚本按本机 CPU 架构生成一个自带 <code>cd-peer</code> 的应用，最低支持 macOS 13。

<pre><code>./macos/build.sh
open target/macos/CrossDevice.app</code></pre>

首次配对时，一台设备选择「在本机等待」，另一台选择「连接对方」。在两边分别核对并输入同一个六位数字，信任只在双方确认后建立。没有附近设备发现的网络可以直接输入 IP 地址和端口。

工作台提供多文件发送、保存回执、文件收件箱、协作便笺、设备备注、活动记录和失败后重试。收件地址由接收端界面显示。默认监听端口分别用于配对、文件传输和便笺协作。详细步骤、双 Mac 试用方法以及终端命令见[使用指南](docs/guide.md)。

### 工作台截图

| 配对设备 | 配对流程 |
| --- | --- |
| ![CrossDevice 的配对设备页面](docs/images/devices.png) | ![CrossDevice 的设备配对界面](docs/images/pairing.png) |

| 文件活动与保存回执 | 深色工作台 |
| --- | --- |
| ![CrossDevice 的文件活动记录](docs/images/activity.png) | ![CrossDevice 工作台深色主题](docs/images/workspace-dark.png) |

## 跨平台终端工具

<code>cd-peer</code> 使用当前的 QUIC 配对协议。它适合在 Linux 与 Mac 之间配对和传送文件，也可用于不需要图形界面的机器。Mac 应用已经内置同版本的工具。

<pre><code>cargo build --locked --release -p cd-sync --bin cd-peer</code></pre>

在接收端开启服务。把地址替换成接收设备的局域网 IP。

<pre><code>peer=./target/release/cd-peer
profile="$HOME/.crossdevice/linux"
name="Linux 工作站"
"$peer" "$profile" "$name" serve 0.0.0.0:49181 "$HOME/Downloads/CrossDevice"</code></pre>

在 Mac 工作台选择「本机收件箱」并开启接收后，发送端可在对方同意配对后发送单个文件。

<pre><code>peer=./target/release/cd-peer
profile="$HOME/.crossdevice/studio"
name="Studio Mac"
"$peer" "$profile" "$name" pair 192.168.1.20:49180
"$peer" "$profile" "$name" peers
"$peer" "$profile" "$name" send 192.168.1.20:49181 PEER_FINGERPRINT ./报告.pdf</code></pre>

接收端在完整接收、校验文件长度与 BLAKE3 摘要，并复核设备信任之后才保存文件。同名文件会被拒收，单文件上限为 4 GiB。Windows 工具的构建状态会由工作流检查，终端和原生界面的能力请以[平台一览](#平台一览)为准。

## Linux X11 工作台

同一工作区还包括早期 Linux X11 实现，涵盖共享屏幕布局、鼠标键盘交接、系统剪贴板、目录传输、设备白名单以及浏览器控制台。图形壳使用 Tauri。

这套工作台仍然可以从源码构建。历史安装包可在 [Releases](https://github.com/zytor007/CrossDevice/releases/tag/v0.1.0) 查看。它只包含 Linux amd64 的 Debian 包，面向早期 Linux 工作台，不包含当前 macOS 应用。

旧版 Linux 架构、HTTP 控制台、自检命令和已知平台限制收录在 [Linux X11 开发说明](docs/linux.md)。产品规格与详细实施方案可继续查看[产品规格](docs/PRODUCT_SPEC.md)和[实施方案](docs/IMPLEMENTATION_PLAN.md)。

## 架构与信任

当前工作区有两条有意分开的产品路径。

| 目录 | 用途 |
| --- | --- |
| <code>crates/cd-core</code>、<code>cd-proto</code>、<code>cd-transport</code>、<code>cd-sync</code>、<code>cd-store</code> | macOS 工作台和跨平台 <code>cd-peer</code> 使用的主路径 |
| <code>crates/cd-x11-*</code>、<code>cd-daemon</code>、<code>cd-ui</code> | 保留原有 Rust crates 包名后的 Linux X11 工作台 |
| <code>macos/</code> | SwiftUI 工作台、原生便笺、构建脚本与桌面集成测试 |
| <code>docs/</code> | 用户指南、平台说明、规格文档与界面截图 |

当前设备配对使用双方核验的六位代码与固定设备证书。QUIC 连接使用双向 TLS。设备信息和活动记录保存在本机。文件在完成完整性校验和信任检查后才写入收件目录。两个工作区仍有不同的协议、设备记录和实现入口，后续跨版本互操作需要单独设计与验证。

## 开发与验证

常用检查命令如下。

<pre><code>cargo fmt --all -- --check
cargo test --locked --workspace --exclude cd-ui
cargo clippy --locked --workspace --exclude cd-ui --all-targets -- -D warnings
./macos/test.sh --windows</code></pre>

Linux X11 图形壳的构建还需要 WebKitGTK、X11 与指示器开发包。CI 会检查 Linux 工作区、macOS 应用，并在 Windows runner 上编译和测试 MSVC 终端目标。Linux 输入泵需要带 X11 的桌面会话。Mac 原生面板测试也需要 macOS。

## 路线图

- 在保留 Linux X11 桌面能力的同时，继续完成主路径的 Linux 适配。
- 通过独立的 Windows Rust 构建检查，逐步验证 Windows 上的配对与文件传输。
- 规划两条现有 QUIC 实现之间的设备互操作与数据迁移。
- 为 Windows 输入和桌面界面设计并验证原生后端。

## 许可证

本仓库使用 [MIT License](LICENSE)。
