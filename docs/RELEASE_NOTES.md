# CrossDevice 0.2.0 · 测试版说明草稿

当前版本尚未发布。macOS SwiftUI、Linux GTK 4、Windows WPF 和终端工具共用 `cd-peer`。首次配对请在双方分别核对六位数字。旧版 `v0.1.0` 的 Debian 包属于独立的 Linux X11 协议，无法与本版本配对。每台设备应独立生成身份，不要复制资料目录。

## 本轮稳定性更新

- 在本机资料选择简体中文、英文或跟随系统。桌面端、终端帮助、Linux 用户安装器和应用负责的菜单、通知文案共用[语言资源](localization.md)。旧记录和部分运行中的状态保留原文。
- 为大文件的整体验证与回执核对预留最多 64 秒。4 GiB 文件在 Debian 容器中断点恢复通过。过期的控制请求仍按 750 毫秒处理。Mac 与 Windows 唤醒时也会结束协作。GTK 新回执支持当前语言搜索。
- [12 月 23 日验收记录](validation-2026-12-23.md)列出未完成的 Windows 原生验证及负载中断。Mac 回退请先退出，再整包替换应用。

- GTK 协作窗口停顿期间，排队达到 750 毫秒的交接申请、批准或输入会触发本机收回，窗口提示重新连接并再次申请。后台收件不受影响。

- GTK 打开历史页时只创建新增或变更的行。撤销信任后撤下重发按钮。发送进程中断时提示先核对收件箱，再按原名重试。
- Mac 批量结果列出未保存和未发送项目及原因。GTK 和 Windows 遇到授权失效时停止队列，保留未完成项。

- 拖动屏幕时实时标出两侧的交接区、死区、未重叠区与预计落点。支持居中和恢复默认布局。修复分数毫米屏幕在临界重叠和死区端点误判的问题。
- 合并同一次授权内积压的指针移动，保留点击前的最终位置和经过中心时的重定位。
- 多文件队列按保存回执显示已保存和未保存项。首次校验中断后清理空占位记录，已有任务保留源摘要。
- 附近设备优先采用仍有效的上次成功地址。手动固定后可以恢复推荐。
- GTK 批量发送时保留队列行和滚动位置，按需显示最新历史记录。彻底退出后会等待并回收未响应停止请求的辅助进程。
- 发送前可见文件检查、源文件校验、连接、收件协商和续传校验进度。连续 5 秒没有更新时，按阶段提示检查磁盘或网络。缺少保存回执时先核对收件箱。GTK 发送期间显示只读队列。
- 屏幕预览标出可交接范围，重叠不足时停用边缘。角落获批后，移回面板中部即可恢复两端可达性。修复 Windows 等长共边在枚举顺序变化后的原点跳动。
- 协作连接优先调度控制流。修复工作台发出退出命令后双方误报异常断线的问题。
- 修复等待批准时移入死区导致的角落跳变。Windows 混合缩放的原点换算增加相邻屏幕和负坐标回归。处理迟到的消息前再次检查控制会话时限。
- 自动建议跟随附近收件服务状态，保护手选地址和正在发送的队列。

- 等待批准期间继续移动时，批准后的首个落点使用最后一个有效位置。位置预览与交接序号绑定，迟到的旧位置不会恢复控制。
- 进入边缘死区或无重叠区域时保留最后一个有效落点，重新进入有效区域可以继续预览，避免角落移动让交接状态丢失。
- macOS、Linux 和 Windows 输入入口统一发送位置预览，并限制频率和队列长度。
- 三端布局预览按毫米或逻辑尺寸估算比例。拖到角落时优先保留原方向，旧保存回执不能覆盖当前布局。失焦和撤回后需要重新申请。
- 修复两端同时结束协作时偶发的连接中断报错。连续申请、拒绝、撤回和双方同时收回已有双进程回归。
- 过滤来自已消失接口的附近设备记录。GTK 和 WPF 刷新备注时保留同一设备的手选地址，GTK 小窗口侧栏名称保持单行。
- Windows WPF 已在 macOS 使用 .NET 10.0.405 交叉发布为自包含 x64 单文件，并生成和校验桌面 ZIP。C# 业务层在 macOS 上通过真实 helper 进程测试。Windows 原生 MSVC、WPF、托盘和混合 DPI 仍待可用 runner 或实体设备。

## 使用提示

- 可选的局域网发现显示附近的配对与收件服务。同一设备广播多个收件地址时，可在发送页切换，也可手填地址。连接时仍验证已配对设备的固定指纹。
- 支持拖到设备、批量暂停、速度和预计时间、历史搜索与按设备恢复未完成项。恢复后仍需确认发送。
- 在兼容设备间，至少 1 MiB 的文件可从已核验的完整块继续。单文件上限 4 GiB。拒收同名文件，完整校验并保存后返回回执。接收前尽量按卷检查暂存和保存所需的空间。
- 剪贴板默认关闭。可单次分享或按设备临时自动同步新复制的纯文本。最长 60 秒，每条最多 4096 个 UTF-8 字节。请勿复制私密内容，过滤不能识别所有秘密。
- 双方授权后可在本次会话交换显示器布局。选择两块屏幕，拖动调整方位和偏移，设置死区并预览落点。加入方可在应用内移到指定边缘申请交接。每次都需批准，指针从落点连续移动。失焦或按 Esc 可撤回等待中的申请并立即停止输入。加入方挂起后需重新保存边缘。未授权或旧版对端仍可手动申请。
- 换网后刷新附近设备。在「本机资料」查看并清理单项续传检查点。清理前复核进度，保留源文件和已经保存的文件。
- 监听通配地址时，macOS、Linux 和 Windows 会定期或在网络通知后刷新显示的局域网地址，保留绑定端口。没有局域网地址时不再向其他设备推荐本机回环地址。
- 发送端在最终摘要和补回执路径复核源文件长度、修改时间和文件身份。等长改写、路径替换或不一致的续传源文件会中止。收件端回执绑定原任务和已保存文件，同一任务核实成功后不会再次保存、通知或增加收件历史。
- 可选隐藏文件名的收件通知和本次运行的后台收发。Mac 使用菜单栏，Windows 使用系统托盘，Linux 支持托盘和应用菜单。默认关窗退出，隐藏时停止配对、剪贴板与协作。

## 安装与验收

请先按相应的 `SHA256SUMS-*.txt` 校验归档。构建与安装细节见[平台指南](platforms.md)。

| 平台 | 测试包和限制 |
| --- | --- |
| macOS 13+ | 对应 CPU 架构的 DMG、应用 ZIP 和独立 CLI。仅本地临时签名，未经 Developer ID 签名或公证 |
| Linux | 便携 tar.gz 含 GTK 启动器和 CLI，另有 `crossdevice-peer` Debian 包。已测 Debian arm64 容器 |
| Windows x86_64 | 自包含工作台 ZIP 需保留两个 EXE，另有独立 CLI ZIP。本地使用 GNU helper，等待 MSVC 和原生窗口验证 |

[验证记录](validation-2026-12-18.md)区分 Mac 回环、Debian 容器互测、交叉编译和实体设备验证。尚未完成三组实体局域网互测。系统级跨屏控制保持关闭。

## English

- Choose Simplified Chinese, English or the system default per device. Desktop apps, CLI help and the Linux per-user installer share a [catalog and upgrade guide](localization-en.md). Existing records and some active messages keep their original language.
- Full-file verification and receipt recovery can now wait up to 64 seconds. A resumed 4 GiB file passed in Debian. The 750 ms stale-control threshold remains in effect. Mac and Windows also end collaboration on wake. GTK can search new receipts in the selected language.
- Quit and replace the entire Mac app when downgrading. See the [December 23 matrix](validation-2026-12-23.md#english) for the native Windows gaps and interrupted workloads.

This is an unpublished 0.2.0 test build. All three desktops share the Rust `cd-peer` helper. Use separate identities, check the six digits on both devices and verify the SHA-256 manifest for your platform. The original `v0.1.0` X11 package uses an incompatible protocol.

- If an ordinary file was saved but its receipt was lost, check the inbox and retry the original task with the same source and destination name. Compatible peers recheck the file and confirm the save without another copy, history entry or notification. Old peers and missing records require a manual check. The app also checks for changes to the source before sending the final digest.
- Pairing and inbox addresses follow network changes. GTK keeps unchanged history rows in place and removes retry actions when trust is revoked.
- File preparation now shows separate stages for source verification, connection, negotiation and resume checks. A five-second gap prompts you to check the disk or network. The transfer stays active. Check the destination before retrying a missing receipt. Pending motion into a corner keeps the last valid landing point.
- The preview marks the usable edge range and disables edges with too little overlap. Return to the center of the pad after approval near a corner to reach both ends. Windows uses stable tie-breaking for mixed-DPI monitor grids. It keeps the current edge near corners and ignores replies to superseded edits. Pending handoffs retain the latest valid point, even after moving through a dead zone. Control frames take priority over attachments. Explicit workspace shutdown now completes the session handshake.
- Enable nearby discovery when needed. Select an advertised inbox address for the current device or enter one manually. Each connection still checks the paired certificate. Refreshing or renaming the same recipient preserves the selected address.
- Restore unfinished items for one device and review the queue before sending. Files of 1 MiB or more can resume from verified blocks on compatible peers. Each file is limited to 4 GiB. The receiver checks space for pending blocks and the final copy when possible. Existing files are preserved. Wait for a save receipt.
- Text sharing is disabled by default. Choose a one-time transfer or authorize new text for up to 60 seconds. Each item is limited to 4096 UTF-8 bytes. Avoid secrets.
- With consent from both users, exchange display geometry for one session. Select a monitor on each device, adjust placement and dead zones, then save. Moving to the chosen edge inside the app requests a handoff. Each request needs approval. Motion continues from the landing point. Esc and loss of focus withdraw pending requests and stop input. Save the edge again after suspension. Manual requests remain available with earlier peers.
- Discovery refreshes when local IP addresses change. Review and discard individual transfer checkpoints without deleting source or saved files.
- Opt in to receipt notifications without filenames or keep file transfers running after closing the window. Use the Mac menu bar, Windows tray or Linux tray and launcher to return. Hiding the workspace stops pairing, clipboard sharing and input. System-wide input remains disabled.

The macOS DMG and ZIP use ad hoc signatures. Debian arm64 packages were tested in a container. The local Windows x64 ZIP combines a self-contained WPF build with a GNU helper, and its archive contents were verified on macOS. The C# core passed process tests on macOS. The WPF window, MSVC build and physical LAN tests remain pending on Windows devices.
