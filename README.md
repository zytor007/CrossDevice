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
  <a href="#macos-工作台">macOS 工作台</a> ·
  <a href="#linux-gtk-工作台">Linux GTK 工作台</a> ·
  <a href="#windows-wpf-工作台">Windows 工作台</a> ·
  <a href="#跨平台终端工具">跨平台终端</a> ·
  <a href="#linux-x11-工作台">旧版 Linux X11</a> ·
  <a href="#开发与验证">开发与验证</a>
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

CrossDevice 用于在同一网络的可信设备之间传文件、分享纯文本和协作编辑。macOS SwiftUI、Linux GTK 4 和 Windows WPF 共用 `cd-peer`。**0.2.0 是本地测试版本，尚未发布。**

在「本机资料」切换简体中文、英文或跟随系统。每份设备资料独立保存语言。参见[语言与升级说明](docs/localization.md)和[三端验收矩阵](docs/validation-2026-12-19.md)。

- 在「配对设备」开启[附近发现](docs/guide.md#附近设备)。配对时需在两端核对六位数字。发送页可切换同一设备的多个收件地址，也可手填 IP 和端口。刷新或修改同一设备的备注后，手选地址会保留。换网后监听页会刷新地址，断网时不会把回环地址推荐给其他设备。换收件人时请重新核对地址。
- 选择或拖入多份文件，先看源文件校验和连接状态，再看发送速度、预计时间和保存回执。准备或发送进度连续 5 秒未更新时，工作台会提示检查磁盘、网络或收件箱。即使进度已满，缺少保存回执时也要先核对对方收件箱。断线或重启后可[恢复未完成项](docs/guide.md#暂停与恢复)。接收端会尽量预查暂存和保存空间。兼容的两端会从已校验的完整块继续。
- [单次分享](docs/guide.md#单次纯文本剪贴板)和[临时自动同步](docs/guide.md#临时自动同步)默认关闭，每次只授权一台设备。
- 双方同意后可交换本次会话的[显示器布局](docs/input.md#布局与边缘)。选定两块屏幕，按实际尺寸或估算比例拖动摆放，保存后查看可交接范围。重叠不足时请减小偏移。移到应用内指定边缘即可申请交接。对方逐次批准后，指针从落点继续移动。按 Esc 或切走窗口可撤回申请、收回控制。
- 等待批准时仍可在输入面板移动指针，批准后的首个落点会采用最后一个有效位置。若在角落获批后无法到达远端，可先移回面板中心再反向移动。编辑、停用或再次保存布局后，旧回执无法重新启用边缘。
- 在「本机资料」查看和逐项清理续传检查点。可按需开启[收件通知和后台收发](docs/guide.md#收件通知与后台收发)，默认关窗退出。

> **下载前请注意版本。** 当前协议的三平台安装包尚未发布。Releases 中的 <code>v0.1.0</code> Debian 包属于旧版 Linux X11 工作台，使用独立的 <code>crossdev</code> 协议，不能与当前客户端配对。请先从同一提交构建两端。

## 平台一览

| 平台 | 当前协议入口 | 实测范围 |
| --- | --- | --- |
| macOS 13 及以上 | SwiftUI 工作台与 <code>cd-peer</code> | Apple Silicon 和 Rosetta 下通过原生便笺、显示器交换、边缘落点和文件收发测试 |
| Linux | GTK 4 工作台与 <code>cd-peer</code> | Debian 13 arm64 容器内通过 Xvfb 和 Weston 测试。测试包完成与同机 Mac 的双向互测、回执恢复、便携版升级与 Debian 同版覆盖安装和卸载 |
| Windows x86_64 | WPF 工作台与 <code>cd-peer.exe</code> | 已用本机 .NET 10.0.405 交叉发布自包含 WPF 单文件 ZIP，并在 Mac 上通过 C# 业务层真实进程测试。GNU 程序与测试程序已交叉链接。Windows 原生运行仍待验收，GitHub runner 目前受账单锁定阻塞 |

[跨平台安装与互传](docs/platforms.md) · [互测矩阵与待验收项](docs/interop.md) · [下个版本的发布说明](docs/RELEASE_NOTES.md)

## macOS 工作台

需要 Rust stable 与 Xcode Command Line Tools。脚本按本机 CPU 架构生成一个自带 <code>cd-peer</code> 的应用，最低支持 macOS 13。

<pre><code>./macos/build.sh
open target/macos/CrossDevice.app</code></pre>

首次配对时，一台设备选择「在本机等待」，另一台选择「连接对方」。在两边分别核对并输入同一个六位数字，信任只在双方确认后建立。没有附近设备发现的网络可以直接输入 IP 地址和端口。

工作台提供多文件发送、保存回执、文件收件箱、协作便笺、设备备注、活动记录和失败后重试。收件地址由接收端界面显示。单次文本剪贴板使用独立端口。详细步骤、双 Mac 试用方法以及终端命令见[使用指南](docs/guide.md)。

### 工作台截图

| 配对设备 | 配对流程 |
| --- | --- |
| ![CrossDevice 的配对设备页面](docs/images/devices.png) | ![CrossDevice 的设备配对界面](docs/images/pairing.png) |

| 文件活动与保存回执 | 深色工作台 |
| --- | --- |
| ![CrossDevice 的文件活动记录](docs/images/activity.png) | ![CrossDevice 工作台深色主题](docs/images/workspace-dark.png) |

## Linux GTK 工作台

如果界面卡顿，GTK 会丢弃在界面队列中等待达到 750 毫秒的输入、交接申请或批准，并停止本次协作。恢复后请重新连接，由对方再次批准。已开启的文件收件可以继续运行。

在 Debian 或 Ubuntu 的仓库根目录运行以下命令，安装当前用户的应用菜单入口。

<pre><code>sudo apt-get install python3-gi gir1.2-gtk-4.0 librsvg2-common
cargo build --locked --release -p cd-sync --bin cd-peer
/usr/bin/python3 linux/install.py target/release/cd-peer</code></pre>

打开 **CrossDevice (cd-peer)**。在「配对设备」核对双方六位数字。接收端开启「本机收件箱」，发送端核对指纹和收件地址后多选或拖入文件。逐项等待「对方已保存」，同名文件可改名后单独重试。工作台记住设备备注、地址、主题、收件目录与最近 100 条活动。

## Windows WPF 工作台

在 Windows x64 上安装 Rust stable MSVC、Visual Studio C++ Build Tools、Windows SDK、.NET 10 SDK 和 PowerShell 7.3 或更新版本。用 PowerShell 从仓库根目录运行。

<pre><code>./windows/build.ps1
./target/windows/CrossDevice.exe</code></pre>

工作台跟随系统亮暗主题，支持原生文件及目录选择器、拖放、批量收发、撤销信任和应用内协作。自包含程序与 `cd-peer.exe` 要放在同一目录。用 `./windows/test.ps1` 构建并测试，在交互桌面加 `-InteractivePickers` 验证选择器，再用 `./windows/package.ps1` 生成可解压的工作台和独立 CLI 包。详见[平台指南](docs/platforms.md#windows-wpf-工作台)的构建与验证说明。

## 跨平台终端工具

<code>cd-peer</code> 使用当前的 QUIC 配对协议。它适合在 Linux 与 Mac 之间配对和传送文件，也可用于不需要图形界面的机器。Mac 应用已经内置同版本的工具。

<pre><code>cargo build --locked --release -p cd-sync --bin cd-peer</code></pre>

在接收端等待配对。双方确认后，再在同一终端启动收件服务。

<pre><code>peer=./target/release/cd-peer
profile="$HOME/.crossdevice/linux"
name="Linux 工作站"
"$peer" "$profile" "$name" pair-listen 0.0.0.0:49180
"$peer" "$profile" "$name" serve 0.0.0.0:49181 "$HOME/Downloads/CrossDevice"</code></pre>

在另一台设备的终端连接上面的监听地址。替换示例 IP 和对方指纹，等收件端显示 LISTENING 后执行最后一行。

<pre><code>peer=./target/release/cd-peer
profile="$HOME/.crossdevice/studio"
name="Studio Mac"
"$peer" "$profile" "$name" pair 192.168.1.20:49180
"$peer" "$profile" "$name" peers
"$peer" "$profile" "$name" send 192.168.1.20:49181 PEER_FINGERPRINT ./报告.pdf</code></pre>

接收端在完整接收、校验文件长度与 BLAKE3 摘要，并复核设备信任之后才保存文件。同名文件会被拒收，单文件上限为 4 GiB。Windows PowerShell 命令见[平台指南](docs/platforms.md)。

## Linux X11 工作台

同一工作区还包括早期 Linux X11 实现，涵盖共享屏幕布局、鼠标键盘交接、系统剪贴板、目录传输、设备白名单以及浏览器控制台。图形壳使用 Tauri。

这套工作台仍然可以从源码构建。历史安装包可在 [Releases](https://github.com/zytor007/CrossDevice/releases/tag/v0.1.0) 查看。它只包含 Linux amd64 的 Debian 包，面向早期 Linux 工作台，不包含当前 macOS 应用。

旧版 Linux 架构、HTTP 控制台、自检命令和已知平台限制收录在 [Linux X11 开发说明](docs/linux.md)。

## 架构与信任

当前工作区有两条有意分开的产品路径。

| 目录 | 用途 |
| --- | --- |
| <code>crates/cd-core</code>、<code>cd-proto</code>、<code>cd-transport</code>、<code>cd-sync</code>、<code>cd-store</code> | SwiftUI、GTK、WPF 和终端共用的协议与传输逻辑 |
| <code>crates/cd-x11-*</code>、<code>cd-daemon</code>、<code>cd-ui</code> | 保留原有 Rust crates 包名后的 Linux X11 工作台 |
| <code>windows/</code> | WPF 原生窗口、C# 事件处理与集成测试、MSVC 构建与打包脚本 |
| <code>linux/</code> | 当前协议的 GTK 窗口、用户级安装器和双窗口集成测试 |
| <code>macos/</code> | SwiftUI 工作台、原生便笺、构建脚本与桌面集成测试 |
| <code>docs/</code> | 用户指南、平台说明、验证结果与界面截图 |

当前设备配对使用双方核验的六位代码与固定设备证书。QUIC 连接使用双向 TLS。设备信息和活动记录保存在本机。文件在完成完整性校验和信任检查后才写入收件目录。旧版 X11 工作台单独维护设备记录。

## 开发与验证

常用检查命令如下。

<pre><code>cargo fmt --all -- --check
cargo test --locked --workspace --exclude cd-ui
cargo clippy --locked --workspace --exclude cd-ui --all-targets -- -D warnings
./macos/test.sh --windows</code></pre>

Linux X11 图形壳的构建还需要 WebKitGTK、X11 与指示器开发包。CI 已配置 Linux 工作区与 GTK 集成测试、macOS 应用测试和 Windows MSVC 进程与 WPF 启动测试。实际执行范围见[互测矩阵](docs/interop.md)。Linux 输入泵需要带 X11 的桌面会话。Mac 原生面板测试也需要 macOS。

## 路线图

12 月 18 日的 0.2.0 测试版支持直接拖动屏幕图块查看两侧的交接范围和预计落点，可一键居中或恢复默认布局。文件队列按对方的保存回执统计完成项。换网后可从手填地址切回推荐地址。发送结束前会复核源文件身份，收件端补回执不会重复写入。详见[用户指南](docs/guide.md)和[应用内交接说明](docs/input.md)。

[本轮验证记录](docs/validation-2026-12-18.md)覆盖 Mac 回环、同机 Debian 容器、补回执、换网、抖动模拟与 Windows 交叉构建。仍需 Windows MSVC、WPF 原生双窗口、实体多屏及三组实体局域网互测。系统级输入保持关闭。

## 许可证

本仓库使用 [MIT License](LICENSE)。
