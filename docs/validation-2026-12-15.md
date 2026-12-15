# CrossDevice 0.2.0 测试版验证摘要 · 2026-12-15

上一轮开发交接标识为 `0f28da7`，压力测试驱动对应 `6842132`。

本轮源代码从上一轮 `3abcf0c4caef22d53cce9743b483719b76ad4202` 开始，跨屏位置预览修复提交为 `006c653872ab87daf9bf495daad2ba54cb513c3f`。后续文档与测试包基线 `1e620045e624013e09b15fe5834e5e397b0a9f96` 未更改产品源码。本轮追加验证在 Apple Silicon Mac 上通过 .NET 10.0.405 和 PowerShell 7.6.11 交叉发布、封装 Windows WPF 测试包，并运行 C# 业务层真实进程测试。Windows 原生验证仍受外部环境限制。

## 本轮当前源码验证

| 环境 | 当前结果 | 证据与边界 |
| --- | --- | --- |
| macOS Apple Silicon | `./macos/test.sh`、arm64 打包通过。工作台和 `cd-peer` 使用当前源码 | 测试包在 `target/interoperability/1215-stability/macos-arm64/`。没有实体 Windows 或 Linux 机器 |
| Debian 13 arm64 Docker | release `cd-peer`、GTK X11、Weston Wayland、打包和三轮双向互测通过 | `linux/test.sh` 与 `linux/test-wayland.sh` 各通过 6 组桌面用例。`interop.py --rounds 3` 通过 228 次 helper 启动和 72 次 UDP 重绑定。容器和虚拟显示器不等同于实体桌面 |
| Windows x86_64 GNU 与 WPF | GNU release helper 已交叉编译。WPF 以 .NET 10.0.405 自包含单文件发布，PowerShell 7.6.11 将 WPF 与 helper 归档并解压逐文件校验 | 仅为交叉发布和归档验证。C# 业务层使用 macOS arm64 helper 通过双进程测试。没有在 Windows 执行任何二进制，没有验证 MSVC、WPF 窗口、托盘、原生选择器、DPI 或拖放 |

### 本轮追加复核 · 2026-12-15

- `target/desk-check/sdk/dotnet` 为 .NET SDK 10.0.405，`target/desk-check/powershell/pwsh` 为 PowerShell 7.6.11。`dotnet publish windows/App -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true` 成功生成 Windows PE32+ x86_64 WPF 单文件。该应用未在 macOS 启动，也未在 Windows 实机验证。
- 使用当前 macOS arm64 `cd-peer` 执行 `dotnet run --project windows/Tests -c Release -- target/aarch64-apple-darwin/release/cd-peer`，退出码为 0。覆盖独立身份、配对拒绝与确认、文件队列及冲突、暂停恢复、隔离剪贴板合成文本、屏幕参数与旋转边缘落点、逐次输入授权、收回、撤权、文本同步与 UDP 端口释放。这是 C# 业务层在 Mac 上的进程测试，不是 WPF 或 Windows 测试。
- `windows/package.ps1` 通过 PowerShell 7.6.11 生成 `CrossDevice-windows-x86_64.zip` 和独立 helper ZIP。WPF ZIP 解压后含 `CrossDevice.exe` 与 `cd-peer.exe`，逐文件比较原件和归档 SHA-256 通过。最终合并包与总清单位于本轮最终提交短 SHA 命名的互测目录，精确路径记在开发交接文件。
- 最新 GitHub Actions 运行 [49467491002](https://github.com/zytor007/CrossDevice/actions/runs/49467491002) 完成失败。macOS、Linux、Windows 三个 job 均无 runner，执行步骤为零。上一轮 GitHub 记录的账单锁定仍为外部阻塞，本轮没有修改付费设置。公共 Actions 运行数据也确认没有分配 runner。

### 本轮交接位置预览

- `preview SERIAL X Y` 只在当前交接序号、等待批准或已获批阶段接受。批准后的首个落点使用等待期间最后一个有效位置。进入死区后会保留最后一个有效落点，重新进入有效边缘可以继续更新。
- macOS、Linux、Windows 的输入面板均以约 60 Hz 合并位置预览。失焦、撤回、拒绝、超时和收回会清空预览状态。
- `cargo test --locked -p cd-sync --test quic_process screen_consent_revision_edge_landing_and_revocation -- --exact --nocapture` 连续 3 次通过。Rust 单元测试额外覆盖了死区离开后重新进入和旧序号更新，进程测试覆盖了迟到批准位置。

### 当前包和截图

- 本轮最终测试包目录以最终主分支提交短 SHA 命名，包含 macOS arm64、Debian arm64、Windows WPF 测试 ZIP 和独立 GNU helper ZIP。精确路径、SHA-256 总清单和边界说明见开发交接文件。
- GTK 收件与发送窗口截图位于 `target/interoperability/1e62004/screenshots/gtk-inbox.png`、`gtk-send.png`。布局与交接实测窗口截图位于 `target/interoperability/0f28da7/screenshots/gtk-layout.png`、`gtk-handoff.png`。它们来自隔离桌面与合成测试数据。
- `tools/gtk_interop.py --docker` 在 bridge 网络中会把容器地址和宿主回环地址混用，本轮保留了该工具的失败日志。改用容器内同网段的隔离流程后，配对、文件收发、重名保护和窗口截图通过。

### 外部阻塞

GitHub Actions 最新运行 [49467491002](https://github.com/zytor007/CrossDevice/actions/runs/49467491002) 的 macOS、Linux 和 Windows 作业均无 runner，三个 job 均为零步骤失败。此前 GitHub 记录的账户账单锁定仍然阻塞 Actions。本机有隔离目录内的 .NET 10.0.405 和 PowerShell 7.6.11，可交叉发布并校验 Windows WPF 包，但没有 Windows 虚拟机或实体 Windows runner。因此 MSVC、原生 WPF 窗口、文件与目录选择器、托盘、混合 DPI、负坐标、多显示器和不同磁盘卷的 Windows 验证未完成。

0.2.0 尚未发布，系统级输入保持关闭。三组实体局域网和原生 Windows 尚未验收。

## 第二轮验证

| 测试环境 | 本轮实际结果 | 验收边界 |
| --- | --- | --- |
| Apple Silicon Mac | Rust 工作区 229 项，另行执行 4 项通过。arm64 与 Rosetta x86_64 工作台、离屏 AppKit 便笺、独立测试剪贴板和显示器交换通过 | 仅有一台 Mac。未进行 Intel 实机、多屏热插拔、真实锁屏和用户切换 |
| Debian 13 arm64 容器 | 默认成员 135 项和两项组播测试通过。Xvfb 和 Weston 双窗口测试通过，另测会话 D-Bus 托盘对象、隐藏时保留监听与恢复 | 虚拟显示器。未验证实体桌面托盘宿主、通知投递和混合缩放 |
| Windows x64 目标 | macOS 交叉发布 WPF，用 Mac 进程运行 C# 双身份、撤回、交接、队列与端口检查。Debian 交叉链接 GNU helper、库测试和进程测试程序，PowerShell 生成并校验两个 ZIP | 未执行 Windows 二进制文件。MSVC、WPF 双资料关窗、DPI、托盘与选择器待原生测试 |

### 复现与修复

1. **边缘落点**。负坐标、1.25 倍缩放、旋转 90° 的合成对端，左边缘交接后再次发送原位置会从右边跳回左边。现在使用越界时的两个 16 位坐标，首个重复点与落点一致。四边另测不同缩放、270°、偏移、死区和不足 1% 的位移。
2. **失焦与重连**。离屏 AppKit 窗口复现申请发出但尚未收到等待事件就失焦时，未发出撤回命令。修复后，AppKit、GTK 与 C# 测试覆盖立即撤回。双进程验证撤权、休眠与锁屏信号叠加、拒绝迟到批准、断线重连后重新申请。模拟信号只验证程序收到事件后的行为。
3. **发现与容量**。合成测试检查同网段优先、换网重排、IPv6 作用域和手动选择。Mac 与 Debian 各自实测发布进程被终止后，未主动撤回的记录在 36 秒内消失。Debian 的 64 MiB 临时卷实测在首块前拒收，不残留空检查点，随后小文件可正常保存。

### 传输、稳定性与安装

- Mac 上 60 轮双向回环耗时 324.9 秒。4,560 次辅助进程退出，1,440 次 UDP 重新绑定，120 次中断恢复中 113 次从 1 MiB、7 次从 2 MiB 继续，摘要与回执均匹配。没有进行整夜运行或内存泄漏分析。
- Mac 与 Debian 容器各用单个常驻收件进程接收 300 个文件，拒收 29 次重名，检查每个文件的摘要和监听退出。首次测试把配对端口计入收件次数，修正为比较收件前后的增量后，两端均通过。
- Mac arm64 回环实测 4 GiB 从 1 MiB 恢复，SHA-256 为 `feeef8d544c60010f8eb77a4172b1810c9d5f2755f62eadd348223b4bd390316`。超出 1 字节在连接前拒绝。旧版 helper 双向兼容测试通过。
- Debian 自身回环、Mac 与同机 Docker CLI 双向各 3 轮。Mac 内置程序与 GTK 实际交换显示器参数、交接首个落点、收回并双向传输 1,638,425 字节，核对同名保护。跨 Docker 走显式 UDP 映射。
- 校验两组各 7 份归档及 3 份清单，合计 10 个独立归档。Mac 挂载 DMG 验证临时签名和内置程序。Debian 容器完成安装、同版本覆盖、卸载和保留测试数据。Windows ZIP 仅做归档检查。
- [本轮 CI](https://github.com/zytor007/CrossDevice/actions/runs/49443333996) 的三个作业均因账单锁定未分配运行器，执行步骤为零。复测命令见[互测矩阵](interop.md)。

## 当日较早的验证

较早测试包对应 `3d2121d`。已在一台 Apple Silicon Mac 和同机 Debian 13 arm64 容器验证文件互传、显示器信息交换和应用内交接。三组实体局域网互测仍待执行。系统级键鼠控制保持关闭。

| 环境 | 实测结果 | 仍需验收 |
| --- | --- | --- |
| macOS | Rust 工作区 225 项和另行执行的 3 项通过。arm64 原生和 x86_64 Rosetta 均通过工作台、隔离剪贴板、原生便笺、布局交换和停用边缘测试 | Intel 实机、多屏热插拔、锁屏与菜单栏通知 |
| Linux | Debian 默认成员 131 项和另行执行的组播测试通过。GTK 4 在 Xvfb 和 Weston 下通过双窗口测试。会话 D-Bus 上验证托盘对象、关窗保留监听与恢复 | 实体桌面的选择器、托盘宿主、通知、混合缩放和会话切换 |
| Windows | macOS 上用 .NET 10 交叉发布 WPF，C# 业务层用两个独立身份与真实 Mac 进程验证交接、收发与端口释放。MinGW 交叉链接 x64 程序及测试程序，PowerShell 校验两个 ZIP | Windows MSVC 构建、原生 WPF 双资料窗口重开、选择器、DPI、剪贴板、托盘和关窗释放端口 |

## 互测与限制

- **屏幕与交接**。Mac 采集到 1470 × 956 逻辑尺寸和 2940 × 1912 像素。Mac 内置程序与 Xvfb 中的 GTK 窗口互相核对显示器参数，验证边缘申请、批准后的首个落点和本机收回。负坐标、混合缩放、旋转与布局变化使用合成数据，双进程专项连续三轮通过。旧对端担任两种角色均可退回手动申请。
- **传输与发现**。两端各自回环及 Mac 与容器之间双向传输 17,563,648 字节，从 1 MiB 处恢复，核对回执和 SHA-256。GTK 与 Mac 内置程序双向核对 1,638,425 字节和同名保护。Mac 回环另测 4 GiB 续传、超出 1 字节拒收及检查点清理。组播发现仅在各自环境内通过，跨 Docker 网络使用显式 UDP 端口映射。
- **安装包**。两套 Mac 架构分别与 Debian arm64 和 Windows x64 GNU 归档合并验证，共 10 个独立归档。检查可拒绝 Mac 架构不符的组合。修复 Debian 启动器写入字节码的问题后，重新安装、覆盖和卸载均通过，保留用户测试数据。
- **稳定性**。旧版 `cd-daemon` 的自检曾失败一次，单独复跑和后续完整工作区测试通过。Weston 缺少部分拖放光标主题，双窗口测试通过。
- **持续集成**。[本轮 Windows 作业](https://github.com/zytor007/CrossDevice/actions/runs/49432847899)在分配运行器前因账户账单问题停止，执行步骤为零。本地交叉构建无法验证 MSVC 或 WPF 窗口行为。

参见[互测矩阵与复测命令](interop.md)、[协作权限](input.md)、[测试版说明](RELEASE_NOTES.md)和[上轮验证](validation-2026-12-14.md)。
