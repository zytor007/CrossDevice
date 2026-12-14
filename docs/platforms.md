# 跨平台安装与互传

macOS、Linux 与 Windows 的 `cd-peer` 共用配对和文件传输协议。配对使用六位数字核对，连接使用 QUIC 双向 TLS。Mac 与 Linux 之间的文件传输已实测通过。Windows 目标已完成交叉编译检查，但尚未在 Windows 实机完成配对与互传验收。

## 后续版本的安装包

目前 [GitHub Releases](https://github.com/zytor007/CrossDevice/releases) 只有旧版 `v0.1.0` Linux X11 Debian 包。后续新版本会按下表提供当前协议的安装包。版本发布前需先更新工作区版本号，再推送与其一致的 `v<版本号>` 标签。工作流会检查版本号、构建三平台包并创建草稿 Release，核对说明与校验值后再公开下载。

| 系统 | 当前发布入口 | 说明 |
| --- | --- | --- |
| macOS | `CrossDevice-macos-<架构>.zip` 或 `cd-peer-macos-<架构>.tar.gz` | zip 是原生工作台，tar.gz 是终端工具。未进行 Developer ID 签名与公证 |
| Linux x86_64 | `cd-peer-linux-x86_64.tar.gz` | 当前协议的终端工具。旧版 Debian 桌面包使用另一套协议 |
| Windows x86_64 | `cd-peer-windows-x86_64.zip` | 当前协议的终端工具，使用 PowerShell 或 Windows Terminal。实机验收仍待完成 |

每个平台的二进制包会附带 SHA-256 校验文件。下载后先核对校验值。首次运行需允许系统防火墙放行来自可信局域网设备的 UDP 流量。

仓库中的 `v0.1.0` Release 不能和当前 `cd-peer` 版本直接配对。在新平台包发布前，请按下文从源码构建，或使用后续版本提供的对应安装包。

## Linux 与 macOS

解压终端工具，然后为每台设备设置独立的资料目录与名称。

```sh
tar -xzf cd-peer-linux-x86_64.tar.gz
peer="$PWD/cd-peer"
profile="$HOME/.crossdevice/studio"
name="Studio"
```

macOS 终端工具包使用其架构对应的文件名解压。

```sh
tar -xzf "cd-peer-macos-$(uname -m).tar.gz"
peer="$PWD/cd-peer"
profile="$HOME/.crossdevice/studio"
name="Studio Mac"
```

若安装了原生应用，也可以直接打开 `CrossDevice.app`。

## Windows

解压 `cd-peer-windows-x86_64.zip`，在 PowerShell 中设置程序、设备资料和收件目录。

```powershell
$peer = (Resolve-Path .\cd-peer-windows-x86_64.exe).Path
$profile = Join-Path $env:LOCALAPPDATA 'CrossDevice\Studio'
$name = 'Studio Windows'
$inbox = Join-Path $HOME 'Downloads\CrossDevice'
```

参数位置与 Linux/macOS 终端一致。下文的 `peer`、`profile`、`name` 分别对应 `$peer`、`$profile`、`$name`。

## 首次配对

假设接收设备的局域网地址是 `192.168.1.20`。先在接收设备开启配对监听。

```sh
"$peer" "$profile" "$name" pair-listen 0.0.0.0:49180
```

在发送设备连接并配对。

```sh
"$peer" "$profile" "$name" pair 192.168.1.20:49180
```

两边会各自显示六位核对码。只有两端都输入对方显示的同一组数字后才会保存信任关系。查看已配对设备指纹：

```sh
"$peer" "$profile" "$name" peers
```

PowerShell 示例：

```powershell
& $peer $profile $name pair-listen 0.0.0.0:49180
& $peer $profile $name pair 192.168.1.20:49180
& $peer $profile $name peers
```

`pair-listen` 和 `pair` 要分别在两台设备上运行。替换示例地址为接收设备的实际局域网地址。设备资料目录保存本机身份和已配对指纹，每台设备应使用独立目录。

## 发送和接收文件

接收端在目标设备上开启持续收件服务。目录会在启动时创建。

```sh
"$peer" "$profile" "$name" serve 0.0.0.0:49181 "$HOME/Downloads/CrossDevice"
```

发送端使用接收设备的 UDP 地址和已配对指纹。

```sh
"$peer" "$profile" "$name" send 192.168.1.20:49181 PEER_FINGERPRINT ./报告.pdf
```

Windows PowerShell 示例：

```powershell
New-Item -ItemType Directory -Force $inbox | Out-Null
& $peer $profile $name serve 0.0.0.0:49181 $inbox
& $peer $profile $name send 192.168.1.20:49181 PEER_FINGERPRINT "$HOME\Documents\报告.pdf"
```

文件会在完整接收、校验长度与 BLAKE3 摘要、复核设备信任后写入收件目录。已有同名文件会被拒收，不会覆盖。单文件上限为 4 GiB。

## 连接要求与当前能力

- 配对监听默认使用 UDP `49180`，文件收件使用 UDP `49181`，控制会话使用 UDP `49182`。需要时可替换为其他空闲端口。
- 接收端防火墙应允许相应 UDP 端口。网络隔离、访客 Wi-Fi 和企业防火墙可能阻止设备间直连。
- 当前协议的 macOS、Linux、Windows 命令行入口共用同一配对与文件传输实现。Mac 与 Linux 互传已实测。Windows 目标可编译，真实 Windows 设备互传还未验证。Linux 与 Windows 提供终端入口。macOS 另有 SwiftUI 原生工作台。
- macOS 图形面板只在 macOS 上提供。Windows 原生工作台、跨平台剪贴板，以及新协议下的 Linux 桌面工作台仍在开发。
- 仓库保留的 Linux X11 桌面版属于旧协议，和当前 `cd-peer` 不能直接互连。请查看[旧版 Linux X11 说明](linux.md)。

## 从源码构建

需要 Rust stable。Windows 构建需安装 Visual Studio 的 C++ Build Tools。macOS 原生工作台另需 Xcode Command Line Tools。

```sh
cargo build --locked --release -p cd-sync --bin cd-peer
```

macOS 原生工作台：

```sh
./macos/build.sh
open target/macos/CrossDevice.app
```
