# 当前协议互测矩阵

2026-12-19 的[双语矩阵](validation-2026-12-19.md)补充英文 Mac 与中文 Debian 同机互测、三种语言界面验证、4 GiB 边界、升级回退和 GTK 混合负载。下表保留上一轮的场景范围。

2026-12-18 更新。参见[构建与测试记录](validation-2026-12-18.md)。表中跨系统测试使用 Apple Silicon Mac 与同机 Docker 中的 Debian 13 arm64。两端均使用本轮的 `cd-peer`。三组实体局域网、防火墙弹窗和原生 Windows 运行仍待验收。

| 发送端 ↓ / 接收端 → | macOS | Linux | Windows |
| --- | --- | --- | --- |
| macOS | 回环、双资料工作台、便笺与屏幕交换通过 | CLI 文件与交接、内置程序 → GTK 文件与边缘申请通过 | 待 Windows 实机 |
| Linux | CLI 文件与交接、GTK → Mac 内置程序回传文件通过 | Debian 容器 CLI 与 GTK 双窗口的布局、交接和文件通过 | 待 Windows 实机 |
| Windows | 待 Windows 实机 | 待 Windows 实机 | 待 MSVC runner 执行 |

## 控制与回执专项

`dfc7369` 工作台和 `65d0fe6` 的辅助程序搭配验证。Mac 与同机 Debian 双向互测共 76 次辅助进程退出、24 次 UDP 重绑。GTK 使用实际测试窗口，包含回程丢包后终止发送进程、原名重试、单次收件历史和通知调用。Xvfb 内通过 RandR 更换分辨率后，双方结束协作，恢复原尺寸不会自动重新批准。

以下命令在仓库根目录执行。回环代理仅丢弃测试收件目录中出现目标文件后的返回报文。控制测试在同一会话传 128 MiB 附件并连续反向 64 次，另测收回和旧授权。分段统计要求两进程使用同一时钟。

```sh
cargo build --locked -p cd-sync --bin cd-peer
CROSSDEVICE_TRACE_MOVE=1 python3 tools/transfer_check.py --peer target/debug/cd-peer --busy-control > moves.log 2>&1
python3 tools/control_timing.py moves.log
python3 tools/receipt_check.py --peer target/debug/cd-peer
```

默认回执测试还会在临时资料中用普通文件阻止创建回执目录，检查落盘仍成功。丢弃回程后，即使恢复目录，原名重试也必须被同名保护拒绝，不能为已有文件补造凭证。

使用 `python3 tools/receipt_check.py --peer "$peer" --cache` 单独检查回执保留上限。单个监听进程实际接收 4,353 个不同文件名的合成文件，只阻断首尾两份落盘后的回程。第 4,353 次接入时应先把 4,352 条凭证裁到 4,096 条，保存后新增一条。强退监听进程后重新接入，检查裁剪到 4,096 条，最早的任务必须得到同名拒绝，最新的任务必须补回执。最后复核两份原件的文件编号、修改时间及全部文件的 SHA-256。该测试需要数分钟。

以下 GTK 命令仅用于隔离的 Linux 测试桌面，传入同版本的辅助程序。每轮分别在关窗收件、应用内授权和空闲阶段采样，历史保留不超过 100 条，两次授权之间必须结束上个会话。

```sh
export CD_ISOLATED_DISPLAY=1 GDK_BACKEND=x11 GTK_A11Y=none GSK_RENDERER=cairo
dbus-run-session -- xvfb-run -a python3 tools/gtk_stall.py --peer "$peer"
dbus-run-session -- xvfb-run -a python3 tools/gtk_receipt.py --peer "$peer"
dbus-run-session -- xvfb-run -a python3 tools/gtk_soak.py --peer "$peer" --cycles 360 --interval 60
```

在 `gtk_stall.py` 中，先模拟持续就绪的重绘任务，验证批准、移动和收回仍可处理。再阻塞测试窗口的事件处理，再暂停测试端自己创建的控制进程。确认旧输入和批准均未生效，每次断开后都需要新的交接申请，另行开启的收件进程仍在运行。三套测试均只在隔离显示环境中运行。

## 2026-12-17 测试包复测

产品提交为 `785ec91`。Debian arm64 容器回环 3 轮，Mac 与同机容器 3 轮。GTK 和 Mac 另测双向文件与批准后的布局交接。隔离网络内 3 项发现测试通过。Windows 仅完成交叉构建和业务层验证。

以下专项使用临时身份和合成数据。将 `peer` 设为测试程序路径。脚本不访问真实剪贴板。带抖动的回环中继只接受本地 UDP，单向延迟设为 20 到 35 毫秒并短暂停止转发约 200 毫秒。延迟包括两端进程调度，测试命令按最近秩报告分位数。并发专项需要约 1.5 GiB 临时空间。

```sh
python3 tools/pointer_check.py --peer "$peer"
python3 tools/pointer_check.py --peer "$peer" --jitter
# 同一单调时钟下分别计时申请、同意、移动、快速反向、本端和双方收回。每轮另撤回一次待批准请求。
python3 tools/pointer_check.py --peer "$peer" --handoffs 64
python3 tools/pointer_check.py --peer "$peer" --handoffs 64 --jitter
python3 tools/transfer_check.py --peer "$peer" --duplex-control
python3 tools/transfer_check.py --peer "$peer" --cancel-hash
```

## 2026-12-16 下午测试包复测

产品提交为 `21d2c16`。Debian 13 arm64 容器回环 10 轮，760 次辅助进程退出和 240 次 UDP 重绑。Mac arm64 应用归档与同机容器双向 3 轮，228 次进程退出和 72 次重绑。GTK 与 Mac 另测双向收发、重名保护、交换显示器、交接和收回。三个实体组合继续沿用下方待验收状态。

## 2026-12-16 上一轮测试包复测

产品提交为 `3097dec`。同一 Linux 辅助程序与归档逐字节一致。容器回环 30/30 轮，同机 Mac 与容器 3/3 轮。GTK 和 Mac 另验双向 1,638,425 字节。三个实体组合的两个方向均待验收，具体阻塞见[验证摘要](validation-2026-12-16.md)。

| 实体组合 | 正向 | 反向 | 仍缺的验收环境 |
| --- | --- | --- | --- |
| Mac 与 Linux | 未测 | 未测 | 独立 Linux 桌面和真实局域网 |
| Mac 与 Windows | 未测 | 未测 | Windows 原生桌面、MSVC、真实局域网 |
| Linux 与 Windows | 未测 | 未测 | 独立 Linux 和 Windows 设备、真实局域网 |

## 2026-12-15 测试包复测

- 产品源码为 `e3d63cd`。Mac arm64 应用 ZIP 内的程序与同机 Docker Debian arm64 完成 3 轮双向互测，用时 78.7 秒，228 次进程退出，72 次 UDP 重绑。6 次中断恢复中 5 次从 1 MiB 继续，1 次从 2 MiB 继续。容器程序与 Linux 归档内程序的 SHA-256 一致。
- Debian 容器从归档解出程序后完成 30 轮回环，2,280 次进程退出，720 次 UDP 重绑，60 次中断恢复。开发途中另以 `2f302ac` 跑过 120 轮回环。两次测试独立统计。Mac 回环另测 4 GiB 和上轮 `0f28da7` 双向文件兼容。
- 真实 GTK 窗口在 Xvfb 与 Weston 运行。Mac 与 GTK 交换本机显示器和虚拟屏幕数据，验证批准、落点、收回与 1,638,425 字节文件双向传输。早期桥接握手超时因缺少 UDP 端口映射。使用下方的回环映射可完成测试。
- 四方向、竖屏、负坐标、极限偏移、同 IP 换接口均含合成测试。布局回执按编辑序号筛选。Windows 仅在 Mac 验证 C# 核心逻辑和交叉发布，在 Debian 交叉链接 GNU 程序，仍需原生运行。
- 本机归档、校验清单和测试记录在 `target/interoperability/e3d63cd/`。其中 `screenshots/` 保留 SwiftUI 离屏渲染与 GTK 中文窗口截图。地址菜单使用合成候选项。目录不随仓库分发。

## 上轮基线

- `0f28da7` 的工作台和辅助程序配合 `6842132` 的测试驱动。Mac 回环 60 轮，Debian 容器回环 3 轮，Mac 与同机容器双向 3 轮。两端各自另测一个常驻收件进程连续保存 300 个小文件并拒收 29 次重名。
- Mac 与 GTK 实际交换了一组显示参数。四边连续落点、不同 DPI、负坐标、旋转、网卡与子网变化另用合成数据。双进程实测待批准撤回、模拟会话中断、杀进程后重连和重新批准。没有执行实体热插拔或操作系统锁屏。
- Mac 和 Debian 各自实测进程异常退出后附近服务过期。Debian 容器的 64 MiB 临时卷实测空间不足时在首块前拒收，随后小文件可正常保存。
- 两套 Mac 架构均测试，Intel 使用 Rosetta。Windows 新增走真实关窗、托盘菜单与收件服务的原生测试入口和可选交互选择器，仍待 Windows 执行。

## 证据与范围

- **双向进程矩阵**。macOS arm64 回环、Debian arm64 回环、Mac 和 Docker Desktop 内的 Debian 之间都跑过下方的 `interop.py`。每组交换发起方，使用全新临时身份，先拒绝、输错码，再成功配对。检查端口占用、重启后的双方信任、空文件、含空格及 Unicode 的小文件、重名改名、主动中断、进程重启、从已验证的非零偏移续传、撤销后拒绝。每次成功传输比较两端回执的指纹与字节数，重新计算收件目录全部文件的 SHA-256。大文件为 17,563,648 字节，摘要为 `6b0c272f80b532248f0d09ae1bae3a249fea3f96b4e48bc1530fd7ece3e97dfe`。
- **剪贴板与应用内交接**。两端使用合成文本和模拟写入确认，不读取系统剪贴板。交接测试覆盖拒绝、重新申请、批准、Unicode 文本、本机收回和再次授权后的突然掉线。固定端口模式在配对进程退出后复用 UDP 49180，不要求为测试另开端口。日常桌面协作和剪贴板分别使用 UDP 49182、49183。
- **显示器交换**。CLI 矩阵使用合成布局。双进程专项覆盖单端勾选、负坐标、不同尺寸、混合缩放、90° 旋转、偏移、死区、全屏、拖动、错误边缘、布局变化和旧版本拒绝。检查批准前不能发送输入、批准后的首个落点、杀掉对端进程与撤销信任。较早版本分别作为加入方和共享方时仍可手动申请。Mac 原生窗口与 GTK 双窗口另测实际枚举的参数。
- **Mac ↔ Linux GTK**。通过 Docker 的 UDP 49180 端口配对，重开 Linux 窗口后用 UDP 49181 接收 `项目计划 12月.txt`。把发送端源文件改成其他内容后重发，同名文件被拒收，收件箱原文件保持不变。再由 GTK 向 Mac 临时收件端口回传。两端逐字节核对了 1,638,425 字节的内容、指纹和保存回执。
- **本地进程**。[QUIC 集成测试](../crates/cd-sync/tests/quic_process.rs) 启动真实程序，覆盖拒绝配对、错误指纹、撤销信任、中文与表情文件名、空文件、重名、控制会话断线和重启。中断用例用库客户端在收到 `Ready` 后截断上传，检查接收进程失败且目录为空，再启动新进程重发并反向传输。另有续传用例检查源文件变动、损坏块、前缀不符、信任撤销和恢复。
- **安全校验**。[接收端测试](../crates/cd-sync/src/transfer.rs) 覆盖短数据、错误摘要、传输中撤销信任、越界路径、Windows 保留名和文件大小限制。按当前协议，单文件上限 4 GiB。macOS arm64 已在真实进程回环传输 4 GiB，尚未做 4 GiB 实体跨机互传。
- **Linux 桌面**。GTK 4 在 Xvfb 和无显示器的 Weston Wayland 下通过两个窗口的配对拒绝、显示名与备注、历史地址、重启、批量、模拟文件拖放、重名改名、逐项回执、取消、撤销、隔离剪贴板写入、应用内文本与指针、收回控制与关闭监听测试。已验证用户级安装及菜单文件格式。实体桌面选择器和实际发行版的应用菜单仍需验收。
- **Windows**。在 macOS 用 .NET SDK 10.0.405 交叉发布 win-x64 自包含 WPF 程序。用 macOS arm64 的真实 `cd-peer` 运行了 [C# 核心集成测试](../windows/Tests/Program.cs)，覆盖两个独立身份、拒绝与确认配对、队列、取消、重名、保存回执、单次与临时自动文本管道、暂停和恢复待发送项、输入授权与收回、撤销、旋转边缘落点与端口释放。使用 PowerShell 7.6.11 演练双归档、解压逐文件比对和校验。Debian 侧的 MinGW 交叉链接产物也通过构建，但未执行 Windows 二进制。[CI](../.github/workflows/ci.yml) 面向 `windows-2022` 上的 `x86_64-pc-windows-msvc`。本机 Mac 进程测试不等于 WPF 桌面或 Windows 实机验证，交互桌面仍需另跑 `./windows/test.ps1 -InteractivePickers`。

## 自动互测

测试工具只用标准库和同一提交的 `cd-peer`。每端都有独立临时目录。测试驱动在私有管道中比较双方指纹、配对码，只有确认两个身份都是这轮启动的测试进程才会回答。配对码只在管道内传递，身份和私钥只写入各自的临时测试目录。不要使用真实工作台的资料目录。网络数据仍走 QUIC。控制管道只协调测试过程。退出后自动删除测试目录。续传用例在收到第一块持久化确认后关闭发送管道，检查收件箱无成功文件。新进程必须报告同一任务、非零且按 MiB 对齐的偏移。两端分别核对保存回执与文件摘要。

### 本机回环

在各系统的仓库根目录使用 Python 3.10 或更高版本。把路径换成该系统的程序。回环使用动态 UDP 端口。

```sh
cargo build --locked -p cd-sync --bin cd-peer
python3 tools/interop.py --peer target/debug/cd-peer
```

### 重复运行与常驻收件

`--rounds` 每轮新建身份与进程，依次运行两种方向。每次关闭监听进程后，测试工具尝试在同一地址和端口重新绑定 UDP。最后汇总实际耗时、辅助进程退出和端口复用次数。可与下文的 `--docker`、`--worker-command` 配合，所有选项放在 `--worker-command` 之前。物理两端请使用同一版测试脚本。

`--batch` 让一个收件进程保持监听，每份文件重新启动发送进程。每十份后尝试一次重名，最后检查全部文件的 SHA-256、回执和监听退出。适合观察长时间运行的收件进程。

```sh
python3 tools/interop.py --peer target/release/cd-peer --rounds 120
python3 tools/transfer_check.py --peer target/release/cd-peer --batch 300
```

在有 procfs 的 Linux 上追加 `--resources` 可采样收件进程。独立线程用单调时钟每秒尝试采样，收件前和结束时各取一次。样本按进程号、轮次和阶段区分。每条 JSON 包括秒数、成功份数、常驻内存 KiB、累计 CPU 秒数、打开的描述符、UDP 套接字、直接子进程、打开的临时文件和检查点条目数。首尾完整扫描两端临时目录。测试期间默认每 30 秒由独立线程遍历目录，使用 `--disk-interval 1` 可改为每秒尝试一次。已有扫描执行时不会排队重复扫描。进程和检查点采样照常进行。

每份目录结果只在完成后报告一次。`disk_start_s` 表示相对于本轮开始的扫描时间，`disk_ms` 和 `disk_cpu_ms` 分别是遍历耗时和该线程的 CPU 时间。没有新结果时 `disk_bytes` 和 `temp_files` 为 null。`sample_ms` 和 `sample_cpu_ms` 对应进程及检查点采样。停止时等待当前扫描并独立复核最终目录。用 `python3 tools/test_transfer_check.py` 验证一次缓慢遍历不会阻塞后续进程采样。

退出时验证两个临时目录已清理。没有回执时仍可采样。离散采样可能错过瞬间峰值，目录遍历和系统负载会引入延迟。用 `--idle-seconds` 在每批前后空闲，`--cycles` 在批次间交替强制和正常结束监听、撤销信任、确认拒收、重新配对。每批另起进程，累计时间不能视作单进程运行时间。

```sh
python3 tools/transfer_check.py --peer target/release/cd-peer --batch 1200 --idle-seconds 30 --resources
python3 tools/transfer_check.py --peer target/release/cd-peer --batch 400 --cycles 4 --idle-seconds 35 --resources
```

追加 `--interval 5` 将相邻文件的目标启动间隔设为 5 秒，`--large-every 20` 每 20 份改用一份 17,563,648 字节的合成文件。两个参数仅用于 `--batch`。下方完整一轮约 80 分钟，包括两段各 10 分钟空闲。连续采样还记录单次采样经过的毫秒数和线程实际消耗的 CPU 毫秒数，不含写日志的时间。目录内容越多，遍历成本越高。

```sh
python3 tools/transfer_check.py --peer target/release/cd-peer --batch 721 --interval 5 --large-every 20 --idle-seconds 600 --resources
```

### 兼容、容量与发现专项

用 `--previous` 指向同一协议的旧程序，12 月 16 日下午使用上次归档的 `3097dec`。这里只检查双向文件兼容。`--limit` 使用合成文件，测试前要求临时目录至少有 14 GiB 可用空间。`--crash-receiver` 在首块确认后强制终止独立的测试收件进程，在同一端口重新接收 64 MiB 文件，检查任务、速度和剩余时间、摘要、两端回执和检查点清理。这些命令均使用独立测试身份和回环端口。

```sh
python3 tools/transfer_check.py --peer target/release/cd-peer --previous /path/to/previous/cd-peer
python3 tools/transfer_check.py --peer target/release/cd-peer --limit
# 非 root Unix 进程，撤销临时收件目录权限、等长改写和替换路径
python3 tools/transfer_check.py --peer target/release/cd-peer --storage-changes
# 逐项运行，每次需要临时卷至少 14 GiB 可用
python3 tools/receipt_budget.py --peer target/release/cd-peer
python3 tools/receipt_budget.py --peer target/release/cd-peer --expire
python3 tools/transfer_check.py --peer target/release/cd-peer --crash-receiver
python3 tools/transfer_check.py --peer target/release/cd-peer --cancel-stalled
# Unix 专用，暂停独立接收进程，出现提示后恢复同一连接
python3 tools/transfer_check.py --peer target/release/cd-peer --stall-receiver
# Unix 专用，在握手前暂停测试收件进程，核对首次发送前的提示和计速
python3 tools/transfer_check.py --peer target/release/cd-peer --slow-start
# 在同一会话传送 128 MiB 附件，检查指针、收回、旧批准、重新申请和正常退出
python3 tools/transfer_check.py --peer target/release/cd-peer --busy-control
cargo test --locked -p cd-sync --test quic_process discover -- --ignored --test-threads=1
```

在 Unix 上，`receipt_budget.py` 只对自己启动的收件进程分段暂停，保留 QUIC 心跳的机会。默认在 4 GiB 提交阶段引入约 33 秒延迟，检查最后进度之后超过 30 秒仍能取得回执。`--expire` 延迟约 68 秒，检查超时、收件端已保存的文件、原任务补回执、检查点清理和文件未改写。计时从观察到最后进度到收到结果事件，包含进程调度和退出前的等待。协议从发完最终摘要开始计时，4 GiB 上限为 64 秒。该测试不代表真实慢盘或断电。

空间不足场景可在隔离的 Debian 测试容器运行 `python3 tools/transfer_check.py --peer /build/release/cd-peer --small-volume /dev/shm`。请使用空余 1 至 128 MiB 的专用小卷。用大于卷剩余空间的合成源文件验证首块之前拒收、没有空检查点，随后传小文件确认恢复。若收件卷与资料目录分属不同文件系统，且起初至少有 16 MiB 可用，还会在首块确认后中断发送并重新连接。测试文件占起初空余空间的 5/8，最大 64 MiB。此轮在 64 MiB 的独立收件卷上验证了 40 MiB 续传。在支持 posix_fallocate 和 SIGSTOP 的 Linux 上，还会临时预留专用小卷的部分空间，验证预检之后、落盘之前空间不足时拒绝保存，释放预留后从完整检查点继续。仅在专用临时卷执行。

发现测试在允许组播的可信测试网络上短时发布测试服务。其中一项直接结束测试发布进程，检查没有主动撤回通知时，该设备是否在 36 秒内消失。另一项在发布进程被终止后刷新，检查五秒内没有旧地址回流，再换端口上线。Mac 与 Debian 容器各自可在本系统内发现，跨 Docker 虚拟网卡双端监听 12 秒未发现彼此。下方的互测走显式映射的 UDP 端口。实机需另测两个方向的发现、手动覆盖、换网和离线过期。

### Mac 与 Docker Desktop

下面的容器只在宿主回环发布两个 UDP 端口。仓库只读挂载到 `/repo`。通过 RUSTUP_TOOLCHAIN 选择镜像内的 Rust 1.92.0。收件箱与私钥只存在于各自系统的临时目录。

```sh
./macos/build.sh
peer=target/macos/CrossDevice.app/Contents/Helpers/cd-peer
docker run -d --name cd-interop -v "$PWD:/repo:ro" -w /repo \
  -p 127.0.0.1:49180-49181:49180-49181/udp rust:1.92.0-slim-trixie sleep infinity
docker exec cd-interop sh -ec 'apt-get update && apt-get install -y --no-install-recommends python3-gi gir1.2-gtk-4.0 librsvg2-common xvfb xauth desktop-file-utils weston dbus-daemon python3-pil fonts-noto-cjk locales && localedef -i zh_CN -f UTF-8 zh_CN.UTF-8'
docker exec -e RUSTUP_TOOLCHAIN=1.92.0 -e CARGO_TARGET_DIR=/build cd-interop cargo build --release --locked -p cd-sync --bin cd-peer
python3 tools/interop.py --peer "$peer" --docker cd-interop
python3 tools/gtk_interop.py --peer "$peer" --docker cd-interop
docker stop cd-interop
docker rm cd-interop
```

[GTK 测试](../tools/gtk_interop.py)使用 Xvfb 中的真实窗口，检查 GTK 重启、收件、同名拒收和回传，逐字节核对双方内容。要截图，确认容器有 `zh_CN.UTF-8` 和中文字体，命令追加 `--screenshots /tmp/gtk`，删除容器前用 `docker cp cd-interop:/tmp/gtk .screenshots/gtk-run` 导出。Docker 虚拟网卡的地址不能直接当作另一台实体机器的连接地址。

在停止上述容器前，可显式传入本机同意交换的显示器 JSON 数组，额外验证 GTK 枚举、双方参数、边缘请求、批准落点和本机收回。省略参数只跑文件互传。下方为合成样例，实际采集数据请保存在本机。

```json
[{"x":0,"y":0,"width":1440,"height":900,"pixels_w":2880,"pixels_h":1800,"scale":2,"rotation":0,"mm_w":320,"mm_h":200}]
```

```sh
python3 tools/gtk_interop.py --peer "$peer" --docker cd-interop --screens /path/to/screens.json
```

### 实机组合

[互测驱动](../tools/interop.py)支持通过已有的可信标准输入输出通道启动另一端。两端用同一提交、Python 3 和独立构建的程序。示例使用已经配置好的非交互 SSH。先替换两端的局域网 IP、主机别名和路径。请确保工作进程的标准输出只包含测试协议。Windows 作接收工作进程时可用 `python C:/CrossDevice/tools/interop.py --worker --peer C:/CrossDevice/target/windows/cd-peer.exe`。两端只对对方 IP 开放 UDP 49180 和 49181。关闭占用这些端口的工作台。

```sh
python3 tools/interop.py --peer target/debug/cd-peer \
  --local-ip 192.168.1.20 --remote-ip 192.168.1.21 \
  --worker-command ssh -T lab-b python3 /opt/CrossDevice/tools/interop.py --worker --peer /opt/CrossDevice/target/release/cd-peer
```

Mac ↔ Linux、Mac ↔ Windows、Linux ↔ Windows 使用同一条流程，驱动内部自动交换收发方向。没有管理通道时按下方手工验收。真实的桌面选择器、拖放来源、防火墙和锁屏仍需人工测试。

## 复测命令

```sh
cargo test --locked -p cd-sync --test quic_process
cargo test --locked -p cd-sync --test quic_process screen_consent_revision_edge_landing_and_revocation
cargo test --locked -p cd-sync --lib transfer::tests
```

在已安装 GTK 依赖的 Debian 或 Ubuntu 上运行。测试在临时数据目录安装，使用回环地址和动态端口。

```sh
sudo apt-get install xvfb xauth desktop-file-utils weston
cargo build --locked -p cd-sync --bin cd-peer
./linux/test.sh target/debug/cd-peer
./linux/test-wayland.sh target/debug/cd-peer
# 已登录的 Wayland 桌面可另跑一遍
GDK_BACKEND=wayland /usr/bin/python3 linux/test_workspace.py target/debug/cd-peer
```

macOS 的 `--windows` 在图形登录会话中启动离屏 AppKit 便笺及输入面板。

```sh
./macos/test.sh --windows
cargo test --locked -p cd-sync --test quic_process -- --ignored --test-threads=1
```

Windows x64 开发机安装 .NET 10 SDK、PowerShell 7.3 以上、MSVC 和 Windows SDK 后运行。

```powershell
./windows/test.ps1
python tools/interop.py --peer target/windows/cd-peer.exe
./windows/package.ps1
```

## 每组实体设备的验收

按[平台指南](platforms.md)配置两个独立的测试资料目录。每组按下列步骤执行，交换方向后再做一次。记录日期、提交、系统与架构、入口、网络与放行范围、实际字节数、SHA-256、回执和失败原因。记录中不含密钥、验证码和完整资料目录。

1. 在可信网络限制 UDP 入站到测试对端。A 等待配对，B 连接。先拒绝一次、故意输错一次并确认未新增信任，再核对相同六位码完成配对。核对双方 `peers` 与另一端 `IDENTITY`。
2. 重启两端。A 开启收件，B 发送空文件、`报告 🦀 01.txt` 和大于 1 MiB 的二进制文件。核对回执和字节数，并用 `shasum -a 256`、`sha256sum` 或 `Get-FileHash -Algorithm SHA256` 比较源文件和收件文件。
3. 改动源文件后同名重发，应拒收且旧文件摘要不变。用 `--as` 指定新名称后应成功。改为 `../outside.txt` 或 `CON.txt` 应失败且没有额外文件。
4. 在较大文件传输途中停止发送。检查收件目录没有半成品。重开进程，选原设备并恢复未完成项，核对非零续传偏移、摘要与保存回执。改变源文件后应拒绝复用已保存的进度。
5. 在隔离桌面或独立测试剪贴板用合成文本验证单次分享、临时同步、取消授权和接收时本机复制优先。确保正文不进日志。
6. 先只在一端勾选交换，确认仅显示估算。重新连接并在两端勾选，核对各屏位置、缩放和旋转。调整四边、偏移与死区，验证未批准时无输入、批准落点、Esc、失焦、本机编辑与掉线。热插拔后旧布局应失效。锁屏或切换账号后需重新授权。
7. 验证换网、多网卡、手填地址、检查点清理和回执丢失。检查默认关窗退出与显式保留文件收发两条路径。核对收件通知隐去文件名，恢复窗口后输入和剪贴板不会自动恢复，彻底退出后可重新绑定端口。
8. A 执行 `forget`，B 再次发送应被拒绝。重新配对、交换方向复测。停止监听并清理临时放行规则。

## 桌面能力的下一步

- **文件工作台**。在真实 Windows 与 Linux 桌面核对选择器、不同缩放和主题、拖放、单项改名重试、实际保存位置与关闭进程后的端口。对照[平台说明](platforms.md)记录地址冲突和防火墙提示。
- **剪贴板**。验证[单次授权](guide.md#单次纯文本剪贴板)和[临时同步](guide.md#临时自动同步)的模式不一致、取消、过期、重复文本、敏感标记和写入失败。仅用独立测试剪贴板或隔离桌面与合成文本。确认没有正文进入历史或日志。Windows 目前只验证到跨平台业务层。
- **键鼠**。参见[应用内控制范围](input.md)。系统级跨屏、实际锁屏和多屏权限仍需平台适配和验收。Wayland 优先使用桌面门户，缺少权限时保持禁用。

旧版 `cd-x11-*`、`cd-daemon` 和 `cd-ui` 保持独立。当前客户端不继承旧协议的剪贴板、输入、设备记录或目录续传能力。

### GTK 长时混合负载和统计

在无主机显示、剪贴板和用户资料挂载的 Linux 测试容器中，使用独立 Xvfb、两份临时身份和回环地址。默认不采集增强指标。以下命令约需 3 小时 50 分钟。

```sh
CD_ISOLATED_DISPLAY=1 GSK_RENDERER=cairo GTK_A11Y=none GDK_BACKEND=x11 \
  dbus-run-session -- xvfb-run -a python3 -Bu tools/gtk_soak.py \
  --peer target/release/cd-peer --cycles 460 --interval 30 --metrics > gtk-long.log
python3 tools/gtk_metrics.py gtk-long.log --group 100
```

保留每次中断的原始日志。统计按完整轮次和最近秩 P95 计算，缺少结束与清理标记的记录不会标成通过。空闲 RSS、匿名页、文件页和共享内存来自主进程，读取时间略有差异。对象数只统计 Python 垃圾回收器跟踪的对象。排队时间从读线程标记事件到 GTK 主线程处理，单位为毫秒。采样 CPU 只包含主线程读取主进程指标和对象清点，不含子进程、日志序列化或磁盘写入。没有强制回收。
