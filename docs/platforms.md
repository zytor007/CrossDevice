# 跨平台安装与互传

macOS 工作台、Linux GTK 4 工作台和终端工具 `cd-peer` 使用相同的 QUIC 双向 TLS、配对和文件协议。Mac 与 Linux 已双向传输。Windows GNU 的 x86_64 程序和测试程序已交叉链接，Windows MSVC 执行结果与两组 Windows 实机互传均待验证。详见[互测矩阵](interop.md)。

[GitHub Releases](https://github.com/zytor007/CrossDevice/releases) 中的 `v0.1.0` Debian 包属于[旧版 Linux X11 工作台](linux.md)。它使用 `crossdev` 协议，不能和当前 `cd-peer` 直接配对。当前协议的三平台包尚未发布。现在请从同一提交构建两端。

## 从源码启动

在仓库根目录使用 Rust stable。Windows 需安装 Visual Studio C++ Build Tools 和 Windows SDK。macOS 原生应用需安装 Xcode Command Line Tools。

### macOS

```sh
./macos/build.sh
open target/macos/CrossDevice.app
```

终端也可使用 `target/macos/CrossDevice.app/Contents/Helpers/cd-peer`。原生工作台操作见[使用指南](guide.md)。

### Linux GTK 4

Debian 或 Ubuntu 上用系统 Python 运行。以下最后两行分别用于直接启动和安装应用菜单入口，可任选一种。

```sh
sudo apt-get install python3-gi gir1.2-gtk-4.0 librsvg2-common
cargo build --locked --release -p cd-sync --bin cd-peer
/usr/bin/python3 linux/crossdevice.py --peer "$PWD/target/release/cd-peer"
/usr/bin/python3 linux/install.py "$PWD/target/release/cd-peer"
```

安装后从应用菜单打开 **CrossDevice (cd-peer)**。安装器只为当前用户写入应用文件和 `.desktop` 入口。默认数据根目录是 `$XDG_DATA_HOME`，未设置时为 `~/.local/share`。程序位于其下的 `crossdevice/bin`，身份与信任记录位于 `crossdevice/peer`，默认收件目录是系统下载目录下的 `CrossDevice`。

- **配对设备**。一台选择「在本机等待」，另一台填入前者的局域网 IP 和配对端口，例如 `192.168.1.20:49180`，然后选择「连接对方」。两边核对六位数字并手动输入对方屏幕上的数字。不一致时立即取消。等待窗口为 60 秒。
- **收件箱**。选定目录并开启收件。所有已配对设备都可以向该目录发送文件。停止收件或关闭窗口会停止监听。
- **发送文件**。选中接收设备的完整指纹，填入其收件地址，例如 `192.168.1.20:49181`，选择一个文件并发送。进度到 100% 后仍需等待「对方已保存」。
- 已经用当前 CLI 配对过的 Linux 设备可在启动时加 `--profile "$HOME/.crossdevice/studio"` 复用该设备的资料。`--name` 只在创建身份时生效。`--inbox`、`--pair-bind` 和 `--inbox-bind` 可调整目录和本机监听地址。关闭已有窗口再用新参数启动。

### Linux 与 macOS 终端

```sh
cargo build --locked --release -p cd-sync --bin cd-peer
peer="$PWD/target/release/cd-peer"
profile="$HOME/.crossdevice/studio"
name="Studio"
inbox="$HOME/Downloads/CrossDevice"
```

### Windows PowerShell

以下命令用于 Windows 验收。使用 MSVC 工具链，在仓库根目录运行。

```powershell
cargo build --locked --release -p cd-sync --bin cd-peer --target x86_64-pc-windows-msvc
$peer = (Resolve-Path .\target\x86_64-pc-windows-msvc\release\cd-peer.exe).Path
$deviceDir = Join-Path $env:LOCALAPPDATA 'CrossDevice\Studio'
$name = 'Studio Windows'
$inbox = Join-Path $HOME 'Downloads\CrossDevice'
```

## 首次配对

下表中 A 是等待配对的设备，示例地址为 `192.168.1.20`。每台设备使用独立的资料目录，保留其中的私钥和信任记录。不要把目录复制到另一台设备或选作收件箱。

| 操作 | macOS 或 Linux | Windows PowerShell |
| --- | --- | --- |
| A 开启监听 | `"$peer" "$profile" "$name" pair-listen 0.0.0.0:49180` | `& $peer $deviceDir $name pair-listen 0.0.0.0:49180` |
| B 连接 A | `"$peer" "$profile" "$name" pair 192.168.1.20:49180` | `& $peer $deviceDir $name pair 192.168.1.20:49180` |
| 查看对方指纹 | `"$peer" "$profile" "$name" peers` | `& $peer $deviceDir $name peers` |
| 在本机撤销对方 | `"$peer" "$profile" "$name" forget PEER_FINGERPRINT` | `& $peer $deviceDir $name forget PEER_FINGERPRINT` |

核对两端 `COMPARE` 后的六位码。相同时，分别输入另一台设备显示的数字，保留前导零。不同或来源不明时直接按回车拒绝。两端都应出现 `PAIRED`。发送时使用 `PEER` 行的对方指纹，`IDENTITY` 是本机指纹。

## 文件收发

A 开启持续收件，B 发送一次。把示例 IP 和 `PEER_FINGERPRINT` 替换成 A 的局域网 IP 和指纹。两端角色可以交换，交换后请同时更换地址和指纹。

| 操作 | macOS 或 Linux | Windows PowerShell |
| --- | --- | --- |
| A 收件 | `"$peer" "$profile" "$name" serve 0.0.0.0:49181 "$inbox"` | `& $peer $deviceDir $name serve 0.0.0.0:49181 $inbox` |
| B 发送 | `"$peer" "$profile" "$name" send 192.168.1.20:49181 PEER_FINGERPRINT "./报告 01.pdf"` | `& $peer $deviceDir $name send 192.168.1.20:49181 PEER_FINGERPRINT ".\报告 01.pdf"` |

- 收件端创建目录。单文件最大 4 GiB。接收端确认长度、BLAKE3 摘要和当前设备信任后才提交文件。核对发送端 `SENT` 与接收端 `RECEIVED` 的字节数和指纹。
- 同名文件会被拒收。终端可在发送命令末尾加 `--as "报告 02.pdf"` 改用另一个文件名，源文件保持原名。断线后检查收件目录再从头重发。若文件已保存、回执丢失，重发同名文件也会被拒绝。
- `serve` 持续收件，按 Ctrl+C 退出。`receive` 只处理一次。撤销信任后需重新配对。

## 端口与防火墙

| 用途 | 示例入站端口 | 放行时间 |
| --- | --- | --- |
| 等待配对 | UDP 49180 | 开启配对的 60 秒内 |
| 文件收件 | UDP 49181 | 收件服务运行期间 |
| 控制或便笺会话 | UDP 49182 | 仅使用该功能时。普通传文件无需开启 |

`0.0.0.0` 会监听本机所有 IPv4 接口。连接时填写对方真实局域网 IP，可用 `hostname -I`、macOS 网络设置或 `ipconfig` 确认。可将监听地址限定到可信网卡。变更端口时须同步调整连接地址与放行规则。

- macOS 在「隐私与安全性 → 本地网络」允许相关应用，并在防火墙选项中检查入站权限。
- Linux 使用 UFW 或 firewalld 时，仅对可信对端 IP 和上表所用 UDP 端口放行。可用 `ss -lun` 确认本机监听。
- Windows 在 Defender 防火墙中为实际的 `cd-peer.exe` 路径建立入站规则，限专用网络、对端 IP 和所需 UDP 端口。可用 `Get-NetUDPEndpoint -LocalPort 49181` 检查收件监听。TCP 端口测试无法验证 QUIC。
- 只在可信局域网使用，保留防火墙。访客 Wi-Fi、客户端隔离、VPN 和企业网络策略可能影响直连。先检查地址和监听状态，再核对入站规则。

## 后续版本的下载与校验

发布前更新 Cargo 工作区版本和锁文件，并同步检查 macOS 应用版本。推送与工作区一致的新 `v<版本号>` 标签后，[发布工作流](../.github/workflows/release.yml) 才会生成草稿。公开前核对[发布说明](RELEASE_NOTES.md)、实测记录、签名状态和每个归档的 SHA-256。

| 系统 | 预期归档 | 校验后启动 |
| --- | --- | --- |
| macOS | `CrossDevice-macos-<架构>.zip`、`cd-peer-macos-<架构>.tar.gz` | 解压应用或终端工具。当前仅本地临时签名，未用 Developer ID 签名和公证 |
| Linux x86_64 | `cd-peer-linux-x86_64.tar.gz` | 解压后运行 `./cd-peer`，或安装 GTK 依赖后执行 `/usr/bin/python3 install.py` |
| Windows x86_64 | `cd-peer-windows-x86_64.zip` | 解压后用 `$peer = (Resolve-Path .\cd-peer-windows-x86_64.exe).Path`。MSVC 运行和实机互传待验收 |

将校验文件和对应归档放到同一目录。macOS 的清单同时包含应用与终端包。

```sh
# Linux
sha256sum -c SHA256SUMS-linux.txt
# macOS
shasum -a 256 -c SHA256SUMS-macos.txt
```

```powershell
$expected = ((Get-Content .\SHA256SUMS-windows.txt) -split '\s+')[0]
if ((Get-FileHash -Algorithm SHA256 .\cd-peer-windows-x86_64.zip).Hash -ne $expected) {
    throw 'SHA-256 mismatch'
}
```
