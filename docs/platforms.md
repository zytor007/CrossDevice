# 跨平台安装与互传

2026-12-23 更新。请先看[语言设置与资料保留](localization.md)和[验收矩阵](validation-2026-12-23.md)。Mac 回退要整包替换，Windows 桌面包需一起保留两个 EXE。

macOS SwiftUI、Linux GTK 4、Windows WPF 和终端工具共用 `cd-peer` 的 QUIC 双向 TLS、配对和文件传输逻辑。Mac 与同机 Debian 容器已双向传输。Windows 窗口和 GNU 命令行已交叉构建，MSVC 执行和两组 Windows 实机互传待验证。详见[互测矩阵](interop.md)。

此前提交 `e357458` 继续保持测试版 `0.2.0`。监听通配地址时，三端会在本机接口变化后刷新显示的局域网地址并保留实际 UDP 端口。离线时不会把 `127.0.0.1` 推荐给其他设备，指定网卡地址和手填目标保持不变。发送端在等待回执前会复核源文件的长度、修改时间和文件身份，等长改写或替换路径会中止发送。收件端的保存回执按设备、任务、目标和内容绑定，回执丢失时只会核对原任务，不会新增同名文件。

[GitHub Releases](https://github.com/zytor007/CrossDevice/releases) 中的 `v0.1.0` Debian 包属于[旧版 Linux X11 工作台](linux.md)。它使用 `crossdev` 协议，不能和当前 `cd-peer` 直接配对。当前协议的三平台包尚未发布。现在请从同一提交构建两端。

## 更新方式

当前客户端不会自动检查、下载或替换新版本。GitHub 仓库的提交不会推送到已经安装的应用，当前也没有配置软件包仓库或后台更新服务。0.2.0 仍是未发布测试版，更新需要人工取得对应提交或归档、核对 SHA-256，然后在退出应用后替换程序。

- 源码安装需要在仓库中执行 `git pull --ff-only origin main`，再按平台重新构建。
- macOS 需要退出应用并完整替换 `CrossDevice.app`。合并解压可能留下旧资源，回退时会导致签名校验失败。
- Linux 需要重新运行用户安装器或安装新的 Debian 包。单独安装的 Debian 包不会从 `apt` 自动获得本项目更新。
- Windows 需要退出托盘并同时替换 `CrossDevice.exe` 和 `cd-peer.exe`。

升级前保留设备资料目录和收件目录，更新后核对身份、语言、配对、备注、历史和收件路径。不要让新旧版本同时运行，也不要把设备资料复制到另一台设备。

## 从源码启动

在仓库根目录使用 Rust stable。Windows 需安装 Visual Studio C++ Build Tools 和 Windows SDK。macOS 原生应用需安装 Xcode Command Line Tools。

### macOS

```sh
./macos/build.sh
open target/macos/CrossDevice.app
```

终端也可使用 `target/macos/CrossDevice.app/Contents/Helpers/cd-peer`。原生工作台操作见[使用指南](guide.md)。

### Linux GTK 4

在 Debian 12 或更新版本、Ubuntu 24.04 等提供 GTK 4.8 以上版本的系统上使用系统 Python。以下最后两行分别用于直接启动和安装应用菜单入口，可任选一种。

```sh
sudo apt-get install python3-gi gir1.2-gtk-4.0 librsvg2-common
cargo build --locked --release -p cd-sync --bin cd-peer
/usr/bin/python3 linux/crossdevice.py --peer "$PWD/target/release/cd-peer"
/usr/bin/python3 linux/install.py "$PWD/target/release/cd-peer"
```

安装后从应用菜单打开 **CrossDevice (cd-peer)**。安装器只为当前用户写入应用文件和 `.desktop` 入口。默认数据根目录是 `$XDG_DATA_HOME`，未设置时为 `~/.local/share`。程序位于其下的 `crossdevice/bin`，身份与信任记录位于 `crossdevice/peer`，默认收件目录是系统下载目录下的 `CrossDevice`。

- **配对设备**。一台选择「在本机等待」，另一台填入前者的局域网 IP 和配对端口，例如 `192.168.1.20:49180`，然后选择「连接对方」。两边核对六位数字并手动输入对方屏幕上的数字。不一致时立即取消。等待窗口为 60 秒。
- **收件箱**。选定目录并开启收件。所有已配对设备都可以向该目录发送文件。默认关闭窗口会停止监听。可在收件箱单独开启通知和[关窗后保留文件收发](guide.md#收件通知与后台收发)。后台运行需要会话 D-Bus，托盘图标需要桌面支持 StatusNotifier。
- **发送文件**。选中接收设备的完整指纹，填入其收件地址，例如 `192.168.1.20:49181`，多选或拖入文件，确认目标名称后发送队列。单项重名可改名后重试。进度到 100% 后仍需等待「对方已保存」。
- 已经用当前 CLI 配对过的 Linux 设备可在启动时加 `--profile "$HOME/.crossdevice/studio"` 复用该设备的资料。`--name` 只在创建身份时生效。`--inbox`、`--pair-bind` 和 `--inbox-bind` 可调整目录和本机监听地址。关闭已有窗口再用新参数启动。

备注、收件目录、地址、显示名、亮暗主题、最近 100 条活动和各设备的未完成队列保存在资料目录的 `gtk.json`。本机显示名只影响本机界面。运行 `./linux/package.sh target/release/cd-peer` 可生成当前架构的便携归档与 `.deb`，在临时目录验证用户安装与覆盖更新。打包需要 GNU tar、`binutils`、`dpkg` 和 `desktop-file-utils`。

### Windows WPF 工作台

Windows x64 使用 .NET 10 WPF。系统提供原生文件和文件夹选择器、剪贴板与拖放接口。Fluent 主题跟随系统，窗口声明了 PerMonitorV2。把事件适配和队列留在独立的 .NET 库里，可以在其他系统用真实进程验证，WPF 运行仍需要 Windows。

安装 PowerShell 7.3 或更高版本、.NET 10 SDK、Visual Studio C++ Build Tools、Windows SDK，以及 Rust stable 的 `x86_64-pc-windows-msvc` 工具链。用 `pwsh` 在项目根目录运行。

```powershell
./windows/build.ps1
./target/windows/CrossDevice.exe
# 关闭工作台后测试并打包
./windows/test.ps1
./windows/package.ps1
```

构建输出在 `target/windows`。工作台自带 .NET 运行时，`CrossDevice.exe` 与匹配的 `cd-peer.exe` 要放在同一目录。首次启动在 `%LOCALAPPDATA%\CrossDevice\Desktop` 下初始化独立身份。设备列表从 helper 读取，`desktop.json` 只保存界面信息、设备备注、历史地址、收件目录和最近 100 条活动。默认接收位置是用户主目录下的 `Downloads\CrossDevice`。

「配对设备」可发起、等待、确认、取消、保存备注与撤销信任。「发送文件」可选择或拖入多份文件，修改收件文件名、单项重试或取消队列。「本机收件箱」中停止收件后可更改目录。退出会关闭后台任务。切换协作页会取消当前单次授权或输入会话。

`test.ps1` 构建 MSVC release 程序，执行 Rust 进程测试与 C# 双资料目录测试，再用两份独立临时资料打开和重开 WPF 窗口，检查身份、页面、DPI 与逻辑尺寸、托盘隐藏与恢复、从窗口和托盘退出后 UDP 端口复用。默认只检查选择器配置。在有交互桌面的 Windows 上运行 `./windows/test.ps1 -InteractivePickers`，按窗口提示多选两个测试文件并选中临时收件箱，验证原生选择器。打包脚本输出到 `target/dist`，逐项解压比对后生成 SHA-256。本轮在 macOS 使用 .NET 10.0.405 交叉发布 WPF 单文件并用 PowerShell 7.6.11 校验 ZIP 内容，但没有在 Windows 上运行该程序。MSVC 和 WPF 窗口测试仍待 Windows 执行。合成测试覆盖 100%、125%、150%、175%、200% 主屏和四屏等长共边。系统主题、真实混合 DPI、中文输入、选择器、托盘、剪贴板与防火墙提示仍需实机核验。

#### Windows 原生验收

在独立的 Windows 桌面使用 PowerShell 7.4 以上版本运行 `./windows/test.ps1 -InteractivePickers -CaptureWindows`。只选择脚本生成的两份测试文件与临时收件箱。测试在 `target/windows/snapshots-<本次编号>` 下保存三种语言、两种宽度的设备和历史页共 12 张 PNG。截图只渲染已显示的 WPF 客户区，使用合成设备名和示例地址。另行人工核对跨屏拖动后的 DPI、系统托盘、实际通知和原生弹窗。截图不包括这些系统界面。

用同一协议的两份可信桌面 ZIP，分别从已核对的清单取得摘要。退出所有工作台后运行下列命令。

```powershell
dotnet run -c Release --project windows/Tests -- --portable $oldZip $oldSha256 $newZip $newSha256
```

该测试先对两个归档检查 SHA-256 和双 EXE 结构，在临时目录依次安装旧版、升级、回退、重装和移除。用各自的 helper 验证身份和双向信任，使用当前 C# 设置库核对语言、备注、历史和收件文件。旧版 WPF 写入、实际系统安装和窗口交互仍需单独核实。其他平台可将 `--portable` 换成 `--check-archives`，仅校验并解压，不会启动 Windows 程序。

### 三端协作与收件管理

两端配对后可在协作会话中分别授权[交换显示器布局](input.md#布局与边缘)，按屏幕选择边缘。授权仅限当次会话，批准交接后也只在应用内传递输入。系统级控制保持关闭。

三端都会在发送前显示文件检查、连接和续传校验状态。校验读数只反映本地读取进展，保存成功以回执为准。GTK 正在发送的文件以只读行显示，可暂停或取消。三端均可在「本机资料」管理[续传检查点](guide.md#暂停与恢复)。通知和后台开关位于 Mac、Windows 的「本机资料」和 Linux 的「本机收件箱」。启用后台后，关窗停止配对、剪贴板和协作，继续已开启的文件收发。退出应用会停止监听。

### Linux 与 macOS 终端

```sh
cargo build --locked --release -p cd-sync --bin cd-peer
peer="$PWD/target/release/cd-peer"
profile="$HOME/.crossdevice/studio"
name="Studio"
inbox="$HOME/Downloads/CrossDevice"
```

### Windows PowerShell

以下命令独立构建 CLI，使用另一份本机测试资料。使用 MSVC 工具链，在仓库根目录运行。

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
- 同名文件会被拒收。终端可在发送命令末尾加 `--as "报告 02.pdf"`，源文件保持原名。断线后检查收件目录。两端支持补回执时，使用原任务重试，核对收件端的 `RECONFIRMED` 及发送端确认。旧端或无法核对时请人工检查，详见[回执恢复](guide.md#文件已经保存发送端仍显示未完成)。
- `serve` 持续收件，按 Ctrl+C 退出。`receive` 只处理一次。撤销信任后需重新配对。

## 发现与地址

在已配对设备的收件页面，可选择「恢复推荐地址」解除手动固定。系统按设备指纹和服务类型筛选，只有同一收件服务仍提供的地址才享有历史优先级。更换网卡时注意核对 IPv6 作用域编号。没有发现服务时仍可手填地址。

两端在配对设备页自愿开启发现。`cd-peer --events` 使用 DNS-SD 浏览 `_cd-pair._udp.local.` 和 `_cd-files._udp.local.`。广播随等待配对或收件服务启动与撤回。只为监听通配地址的服务发布，回环和指定网卡监听不会广播。记录 TTL 为 20 秒，短时可能有缓存。检测到本机 IP、接口或子网前缀变化时会清空旧建议并重新浏览。优先建议同网段的收件地址。可以在发送页切换设备广播的地址。也可手动刷新或直接填入地址。设备名、平台、可用服务和地址对同一组播网络可见。随机标记用于匹配本地已信任指纹，广播不含显示器参数、私钥或信任表。

发现状态表示最近观测到的服务，不能证明对端身份或连接可达。连接时仍需人工配对或验证已固定的证书指纹。桌面默认以 IPv4 监听。共享发现层可列出多个网卡及带作用域的 IPv6 地址。CLI 使用 `[IPv6地址]:端口`。跨 VLAN、VPN、Docker 和访客网络可能无法传递 mDNS，此时改用实际可达的 IP 和 UDP 端口。

## 端口与防火墙

| 用途 | 示例入站端口 | 放行时间 |
| --- | --- | --- |
| 等待配对 | UDP 49180 | 开启配对的 60 秒内 |
| 文件收件 | UDP 49181 | 收件服务运行期间 |
| 应用内输入或便笺 | UDP 49182 | 仅共享协作区期间 |
| 单次文本或临时自动同步 | UDP 49183 | 双方按设备明确授权，最多 60 秒 |
| 附近发现 | UDP 5353 组播 | 本机启用发现期间，仅对可信网络开放 |

`0.0.0.0` 会监听本机所有 IPv4 接口。连接时填写对方真实局域网 IP，可用 `hostname -I`、macOS 网络设置或 `ipconfig` 确认。可将监听地址限定到可信网卡。变更端口时须同步调整连接地址与放行规则。

- macOS 在「隐私与安全性 → 本地网络」允许相关应用，并在防火墙选项中检查入站权限。
- Linux 使用 UFW 或 firewalld 时，仅对可信对端 IP 和上表所用 UDP 端口放行。可用 `ss -lun` 确认本机监听。
- Windows 在 Defender 防火墙中为实际的 `cd-peer.exe` 路径建立入站规则，限专用网络、对端 IP 和所需 UDP 端口。可用 `Get-NetUDPEndpoint -LocalPort 49181` 检查收件监听。TCP 端口测试无法验证 QUIC。
- 只在可信局域网使用，保留防火墙。访客 Wi-Fi、客户端隔离、VPN 和企业网络策略可能影响直连。先检查地址和监听状态，再核对入站规则。

## 后续版本的下载与校验

测试版 Cargo、macOS 与 Windows 版本均为 `0.2.0`。暂无公开安装包。[发布工作流](../.github/workflows/release.yml)仅在版本标签匹配时创建草稿。`./macos/package.sh` 解压 ZIP、挂载 DMG、校验临时签名并核对内置程序。Apple Silicon 上先用 `uname -m` 确认构建进程的架构，Rosetta 下生成的是 x86_64 产物。

合并检查时，把一个 Mac 架构、一个 Linux 架构和 Windows x64 的七个归档与三份清单平铺到新的空目录。用 Python 3.11 以上明确指定预期架构。下例验证 Mac arm64 和 Debian arm64。验证 Intel Mac 时另建目录并改用 `--macos-arch x86_64`。命令只核对文件与版本，不创建标签。

```sh
python3 tools/check_release.py --dist dist --tag v0.2.0 --linux-arch aarch64 --macos-arch arm64
```

| 系统 | 预期归档 | 校验后启动 |
| --- | --- | --- |
| macOS arm64 或 x86_64 | `CrossDevice-macos-<架构>.dmg`、同名 ZIP、`cd-peer-macos-<架构>.tar.gz` | 打开 DMG 将应用拖到「应用程序」，或解压 ZIP。仅本地临时签名，未经 Developer ID 签名与公证。如系统禁止打开，请从源码构建 |
| Linux arm64 或 amd64 | `cd-peer-linux-<架构>.tar.gz`、`crossdevice-peer_0.2.0_<Debian 架构>.deb` | 便携版解压后执行 `/usr/bin/python3 install.py`。Debian 用户可按下方命令安装 |
| Windows x86_64 | `CrossDevice-windows-x86_64.zip`、`cd-peer-windows-x86_64.zip` | 将自包含工作台和 `cd-peer.exe` 解压到同一目录，运行 `CrossDevice.exe`。本地包用 GNU helper，发布工作流目标为 MSVC |

Debian 安装前检查架构与依赖，升级时关闭工作台后使用新版包执行相同安装命令。不要同时安装便携版的用户菜单入口和系统版。卸载包会保留个人资料、信任记录和收件文件。Mac 和 Windows 可在退出后替换应用或整个解压目录。本次在 Debian 13 arm64 隔离容器将 `785ec91` 覆盖到 `e357458`，均为 0.2.0，重装并卸载后身份、设置和标记文件的摘要保持一致。升级前备份原应用及本机资料，避免新旧版本同时运行。卸载时先从菜单栏或托盘彻底退出，Mac 移除应用，Windows 删除解压目录。个人资料与收件目录独立保留。若要永久移除身份，请先在双方撤销信任并核对目录，删除身份后需要重新配对。

```sh
dpkg --print-architecture
sudo apt install ./crossdevice-peer_0.2.0_arm64.deb
crossdevice-peer
# 卸载时执行
sudo apt remove crossdevice-peer
```

另用同一协议的历史源码 `484ec4a`（版本号 0.1.0）在临时目录构建 Mac arm64 ZIP 和 Linux 便携包。升级到 0.2.0、回退、再安装与移除后，两端身份、已有配对、合成设置和收件文件均保留。每次换包后以包内程序打开原测试资料和传送文件。此次没有使用公开旧 X11 包。Windows 仅在 Mac 上用两个版本的 C# 设置库往返核对设备、地址、备注和历史。系统安装、原生 UI 与真正的不同版本 Debian 包升级仍待验证。回退前请另存新版资料，旧版再次写入设置可能丢弃它不认识的字段。

将校验文件和对应归档放到同一目录。macOS 清单包含三个归档，Windows 和 Linux 各有两个。

```sh
# Linux
sha256sum -c SHA256SUMS-linux.txt
# macOS
shasum -a 256 -c SHA256SUMS-macos.txt
```

```powershell
foreach ($line in Get-Content .\SHA256SUMS-windows.txt) {
    if ($line -notmatch '^([a-f0-9]{64})  ((?:CrossDevice|cd-peer)-windows-x86_64\.zip)$') {
        throw 'Invalid checksum entry'
    }
    $expected = $Matches[1]
    $file = $Matches[2]
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash -ne $expected) {
        throw "SHA-256 mismatch for $file"
    }
}
```
