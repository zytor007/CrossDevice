# 2026-12-19 三端验收矩阵

[English](#english) · [语言与安装](localization.md) · [上一轮](validation-2026-12-18.md)

0.2.0 未发布。测试包产品源码 [c56dd77](https://github.com/zytor007/CrossDevice/commit/c56dd77836d8868133ec5f62cf98668cb4a3cf49)，格式回归另见 `ffb7521`。系统输入保持关闭。合成资料使用不同身份，配对与控制逐次核对和授权。仅使用私有剪贴板。十个归档均通过 SHA-256，三端资源均与源码一致。尚不能据此认定三端已适合稳定日用。

## 平台和语言

| 场景 | macOS 26.5.1 arm64 | Debian 13 arm64 容器 | Windows x64 |
| --- | --- | --- | --- |
| zh-CN、en-US、qps-ploc 和资料偏好 | SwiftUI 离屏浅深色、私有资料通过 | Xvfb 三种语言、实时切换与独立保存通过 | C# 三种语言和回退通过，WPF 待原生运行 |
| 首次启动、六位数字、历史、队列、布局 | 离屏首屏、设备、历史、布局和三种队列状态，配对流程回归 | 首屏、设备、历史、设置、队列、收件、协作及配对回归 | 资源与核心流程，原生页面及 DPI 待测 |
| 长文、数字、时间、大小、复数、错误链 | 状态换行、英文单复数、字节、活动时间和缺回执提示通过 | 双尺寸七页 Pango 检查、4 GiB 进度、速度和剩余时间通过，历史用固定年月日和 24 小时制 | 文化相关的时间、字节、剩余时间、嵌套错误通过，混合 DPI 仅合成计算 |
| 回执、重名、源变化、空间与断线 | 工作区、文件或错误映射检查 | 双向收件、丢回执和受限空间逻辑，4 GiB 断点实测 | 业务层和资源检查，真实卷待测 |
| 授权撤回、过期事件、托盘和关闭 | 迟到授权与进入后台结束协作通过，菜单栏和休眠待实机交互 | 中英文停顿、撤回和超时通过，后台收件通过，真实桌面托盘待测 | C# 边界通过。WPF 测试已加入语言切换、托盘和收件存活检查，未执行 |
| 升级、回退、卸载保留资料 | ZIP 整包替换通过，模拟偏好回写，合并解压回退失败 | 用户包与 Debian 夹具通过，包括真实旧 GTK 写入和 purge | 旧新 C# 各回写两次，系统安装和移除待测 |

资源检查覆盖 824 个键和 821 个静态引用，验证参数、回退、换行、UTF-8 与 CLI 事件。三种语言各保留改动前后 21 张图，共 126 张。六张最终首屏检查 OCR 锚点，另确认旧 Mac 截断图会失败。历史、少量动态状态及已打开的 AppKit 面板可能保留原语言。GTK 用户安装器已本地化，包管理器与系统选择器服从系统。通知只检查请求和去重，未核实实际弹窗。事件、错误码、底层日志和测试输出可保留英文。Windows 没有原生截图。

## 稳定性与边界

- Mac Rust 工作区 248 项、Linux 默认成员 154 项、Clippy、Mac 工作台、GTK、Wayland 和 C# 业务层通过。英文 Mac 与同机中文 Debian 使用归档 helper 双向互测 2 轮，152 次进程退出和 48 次 UDP 端口复用。
- Mac arm64 优化构建回环指针 P95 三次为 0.234、0.151、0.124 毫秒。有并行负载时为 19.235 毫秒。空闲抖动中继 P95 为 35.937 毫秒。128 MiB 附件并发时 64 次移动最大 3.02 毫秒，收回用时 1.75 毫秒，旧批准被拒绝。均为应用内事件。
- Debian 本地存储拒绝 4 GiB 加 1 字节，从 1 MiB 断点恢复 4 GiB，两端回执、SHA-256 和检查点清理通过。旧程序先出现回执缺失，再次运行成功。调整后最后一次发送进度至回执为 29.989 秒。尚未直接验证超过 30 秒的回执或定位首次失败原因。
- 本轮 GTK 两组分别在第 256、12 轮等待批准时中断，前者待批准排队峰值 924.364 毫秒触发保护，后者原因未定。另一次完整 660 轮约 11 分钟，前段有编译和其他回归并行。首尾 30 轮空闲 RSS 中位数由 150.570 升至 158.842 MiB，匿名常驻内存由 58.473 升至 66.699 MiB。文件映射中位数均为 90.047 MiB。待批准、批准生效和输入的排队 P95 分别为 115.597、92.063、61.555 毫秒。主进程采样探针线程 CPU 时间 P95 为 7.852 毫秒，未计入其他线程与子进程。
- 单独的伪本地化 10 轮和内存诊断 240 轮通过。诊断每 30 轮执行 Python 回收并调用 glibc 的 malloc_trim。第 120 至 240 轮，跟踪对象数保持 28,220，按钮 178 个、Caption 286 个。回收后匿名内存从 62,928 增到 63,300 KiB。仅用于诊断，产品未加入强制回收。
- 上轮第 418、404、402 轮中断仍保留。上轮独立 450 轮耗时 3 小时 45 分钟，末段 RSS 约 171.84 至 189.46 MiB。此次轮次更密，不能排除长时泄漏。
- 缺少 Windows 主机、虚拟机和可用执行器。GitHub Actions 因账单锁定，三个作业未获得 runner。三对实体设备、真实多屏切换与热插拔、网络切换、外接慢盘、多卷权限变化、断电恢复和实际系统通知仍待验证。

## English

[Language and upgrade guide](localization-en.md) · [Release notes](RELEASE_NOTES.md#english)

This unpublished 0.2.0 build uses product revision `c56dd77`. All ten archives passed SHA-256 checks. The tests used disposable profiles and private clipboards, with system input disabled and explicit approval for every handoff.

| Scope | macOS | Debian container | Windows |
| --- | --- | --- | --- |
| Simplified Chinese, English and pseudo-localization | SwiftUI offscreen, light and dark | GTK Xvfb, live switching, two sizes and seven pages | C# resources and fallback verified, WPF cross-built |
| First run, pairing, activity, queue, screen exchange | Offscreen pages and helper tests | Isolated windows and helper tests | Core and resources only |
| Unicode, units, times, errors | Wrapping, plural forms, byte labels, dates and receipt errors | Rate, ETA and 4 GiB progress, fixed 24-hour history format | Culture-specific history, bytes, ETA, error chains and synthetic mixed DPI |
| File conflicts, changes, space and receipts | Workspace, error mapping and transfer tests | Lost receipts and 4 GiB resume on local storage | Core tests only |
| Revocation, expiry and background mode | Late approval and background shutdown | Busy UI, stalls, expiry and hidden inbox | Core thresholds verified, WPF tray smoke checks pending |
| Upgrade, rollback and removal | Whole ZIP bundle replacement passed, preference rewrite simulated, overlay downgrade failed | Portable and Debian fixtures passed with a real older GTK writer | Old and new C# writers only |

The catalog check covers 824 keys and 821 static references. There are 126 primary before and after screenshots. OCR checks six final first screens and catches the old Mac status truncation. Historical text, active messages and open input panels may retain their original language. Shell dialogs and notification presentation depend on the OS. Notification requests and deduplication were tested. Native pop-ups and Windows screenshots remain pending. Technical logs, event names and codes retain their original English.

Two English Mac to Chinese Linux container rounds covered 152 helper exits and 48 UDP rebinds. Mac release loopback pointer P95 ranged from 0.124 to 0.234 ms when quiet, reached 19.235 ms under load and measured 35.937 ms with simulated jitter when quiet. With a 128 MiB attachment, the slowest of 64 movements took 3.02 ms. Take-back took 1.75 ms and the older approval was ignored.

The 4 GiB fixture resumed from 1 MiB and both receipts and SHA-256 matched. One extra byte was rejected. The last progress event preceded the receipt by 29.989 seconds. The initial missing receipt remains unexplained. A wait beyond 30 seconds still needs direct verification.

A separate ten-cycle pseudo-localized run passed. A 240-cycle diagnostic run also passed. Between cycles 120 and 240 the Python object count stayed at 28,220 while anonymous memory after trimming rose from 62,928 to 63,300 KiB. Trimming is confined to the diagnostic process.

Two GTK runs stopped at cycles 256 and 12. A separate 660-cycle run took about 11 minutes, with other work running concurrently early on. Median idle RSS in the first and last 30 cycles rose from 150.570 to 158.842 MiB. Anonymous memory rose from 58.473 to 66.699 MiB. Pending, granted and input queue P95 values were 115.597, 92.063 and 61.555 ms. These compressed cycles cannot rule out a long-running leak. Earlier failures at cycles 418, 404 and 402 remain recorded alongside the separate 450-cycle pass.

No native Windows host or runner was available. Billing blocked all three Actions jobs. Physical device pairs, real display and network changes, slow external or multi-volume storage, power loss, native notifications and extended workloads remain open.
