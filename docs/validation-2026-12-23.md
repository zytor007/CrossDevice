# 2026-12-23 跨平台验收矩阵

[English](#english) · [上轮原始结论](validation-2026-12-19.md) · [平台指南](platforms.md) · [复测步骤](interop.md)

0.2.0 未发布测试版。产品源码为 [31a275e](https://github.com/zytor007/CrossDevice/commit/31a275e76c046230981aebd8639c343496996a58)，长测统计工具见 `bb8f679`。未开启系统输入。仅使用独立身份、合成文件与私有剪贴板。配对、显示器交换和每次控制交接分别核对或同意。十个本地归档通过 SHA-256 和资源检查。Windows 原生验收仍是首要缺口。

| 项目 | 已验证 | 待实测 |
| --- | --- | --- |
| Windows x64 | Mac 上的 .NET 10 交叉构建、C# 业务测试、两份 ZIP 结构与摘要、两版 Mac helper 和当前设置库的安装替换与回退 | MSVC、WPF、旧新窗口回写、原生安装和移除、混合 DPI、托盘、通知、选择器及实际回绑。已补窗口取证脚本，未运行 |
| macOS 26.5.1 | arm64、x86_64 测试包，SwiftUI 离屏浅深色，工作台与 AppKit 专项。Rust 工作区通过 248 项，另跑两项 AppKit | 真实休眠和唤醒、系统通知、菜单栏、多屏变化。三项组播测试未执行 |
| Debian 13 arm64 | 容器中 Rust 默认成员 154 项、GTK 4、Xvfb、无头 Wayland。虚拟网卡数按 0、1、2、1、0、1 切换，收件进程、手填目标和端口保持 | 实际桌面托盘、多网卡和 Wi-Fi、屏幕插拔、旋转和主屏变化 |
| 互传 | 英文 Mac 与同机中文 Debian 双向 3 轮，228 次进程退出，72 次 UDP 回绑 | Mac、Windows、Linux 三组实体设备的双向互测 |
| 多语言 | 824 个键、821 个静态引用、参数、回退、CLI JSON、双尺寸 GTK 伪本地化、69 张 Mac 与 GTK 界面截图、6 张首屏 OCR。旧截断图触发失败 | Windows 窗口、系统弹窗和逐平台错误场景全覆盖。旧历史、错误及部分动态文本会保留原语言 |

## 控制会话

Mac 和 Windows 在唤醒时也会结束协作。GTK 模拟休眠回调，以及中英文界面停顿、过期批准、过期输入、超时和重新授权通过。保护仍为 750 毫秒。两组 Mac 优化构建各 64 次交接，每轮追加一次撤回与迟到批准。下表为同一单调时钟测得的 P95，包含 helper 管道时间，单位为毫秒。

| 回环条件 | 申请 | 批准 | 移动 | 快速反向 | 本地收回 | 双方收回 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 直接 | 0.146 | 0.126 | 0.124 | 0.115 | 0.067 | 0.091 |
| 单向延迟 20 至 35 毫秒并短暂停顿 | 36.930 | 37.846 | 42.331 | 37.822 | 0.428 | 38.629 |

另测 128 MiB 附件并发时的 64 次移动，最大 4.55 毫秒，双方收回用时 0.55 毫秒。两端同时收发 256 MiB 级文件时，128 次应用内移动与文件回执通过。

## 保存和补回执

- Debian 容器拒绝 4 GiB 加一字节的文件。4 GiB 文件从 1 MiB 恢复，最后进度到发送端收到回执为 41.383 秒，双方字节数、摘要和检查点清理通过。
- 用间歇暂停收件进程模拟提交延迟。约 33 秒延迟下，旧版 `aa26693` 在 32.004 秒报告缺失回执，新版在 45.310 秒成功。约 68 秒延迟时新版在 66.005 秒报告缺失，两次缺失均通过原任务补回，文件身份和修改时间保持不变。这里统计从末次进度到结果事件，协议内 4 GiB 校验等待上限仍是 64 秒。旧上限可以复现相同症状，12 月 19 日首次失败的具体原因仍未确定。
- 非 root 权限撤回、等长改写、路径替换、受限 tmpfs 跨卷续传、提交前空间下降与杀掉测试收件进程后恢复通过。内容变化时原任务拒绝重试，恢复原内容后通过。外接慢盘、真实多盘和断电仍待实测。
- 4,353 次实际文件发送和 SHA-256 检查通过。重启后保留 4,096 条回执，旧任务被拒，最新任务补回，未重复保存。不可用回执缓存、重名和无证明重试单独验证。

## GTK 长测

两份独立容器各完成 460 轮，每轮间隔 30 秒，基线和新版分别持续 13800.014 和 13800.020 秒。各轮包含后台收件、摘要核对、单次批准、48 次反向移动命令、收回和历史更新。两组运行时段重叠，前段有编译或其他测试。环境和负载不同，组间差异不能作为优化收益。

| 组别 | RSS MiB | 匿名 MiB | 文件映射 MiB | Python 跟踪对象 | 排队 P95 毫秒 | 探针 P95 毫秒 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 基线 | 150.258 → 172.742 | 58.006 → 81.648 | 90.348 → 88.238 | 26,506 → 28,116 | 7.651 / 36.337 / 8.827 | 17.866 |
| 新版 | 146.520 → 153.611 | 54.791 → 61.297 | 89.902 → 89.902 | 26,575 → 28,111 | 7.346 / 31.407 / 8.038 | 19.946 |

内存和对象为首尾各 30 轮的空闲中位数。排队依次为待批准、批准生效、输入。探针只计主线程采集主进程指标的 CPU 时间，不含子进程和写日志。新版第 101 至 200 轮与最后 60 轮的匿名内存中位数分别是 60.902 和 61.297 MiB。后段仍有变化，未排除慢速增长。产品没有添加强制回收。此前第 256、12、418、404、402 轮中断的原始记录仍保留。

## English

[Setup and updates](localization-en.md) · [Previous run](validation-2026-12-19.md#english)

This unpublished 0.2.0 test build uses product revision `31a275e`. The checks used isolated profiles, synthetic files and private clipboards. System input stayed disabled. Each handoff required separate approval. All ten local packages passed checksum and resource checks.

| Platform | Evidence | Open |
| --- | --- | --- |
| Mac | Two architectures, SwiftUI offscreen views, 248 Rust tests and two additional AppKit checks | Physical sleep, wake, display changes and system notifications |
| Debian | 154 Rust tests, GTK on Xvfb and headless Wayland, virtual network changes and three two-way rounds with the same Mac | Physical desktops, Wi-Fi and all three hardware pairs |
| Windows | WPF cross-build, C# logic and two ZIP checks. Migration used Mac helpers and the current settings writer | MSVC, WPF, mixed DPI, tray, native pickers, notifications, exit and port reuse, install and rollback |
| Languages | 824 keys, 821 references, GTK receipt search, 69 images and OCR on six first screens | Complete native coverage, including Windows and system dialogs |

The 750 ms control guard is unchanged. Under simulated jitter the P95 for local take-back was 0.428 ms and both peers confirmed within 38.629 ms at P95. Late approvals and stale moves were rejected. GTK sleep callbacks were simulated.

A 4 GiB transfer resumed at 1 MiB. The sender saw its receipt 41.383 seconds after final progress. With about 33 seconds of injected commit delay, the old build reported a missing receipt and the new build succeeded. A longer delay exceeded the new budget. Both missing receipts were recovered without rewriting the file. The original December 19 failure remains unexplained. Recovery checks included 4,353 files, 4,096 retained receipts after restart, permission loss, source changes and two virtual volumes. External disks and power loss remain open.

Each GTK run lasted 3 hours and 50 minutes across 460 cycles. The table above shows first and last 30-cycle idle medians, queue P95 and sampling thread CPU P95. The runs overlapped and other builds ran concurrently. Current anonymous memory rose from 54.791 to 61.297 MiB. The measurements cannot rule out slow growth. Earlier interruptions at cycles 256, 12, 418, 404 and 402 remain recorded.
