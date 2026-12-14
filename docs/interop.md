# 当前协议互测矩阵

2026-12-14 更新。以下均使用当前源码的 `cd-peer`。每格表示本次实际运行的组合。跨系统测试使用 Apple Silicon Mac 与同机 Docker 中的 Debian 13 arm64。实体局域网、防火墙弹窗和发行包的验收需要另行记录。

| 发送端 ↓ / 接收端 → | macOS | Linux | Windows |
| --- | --- | --- | --- |
| macOS | 本机进程、工作台与原生便笺通过 | 应用内置程序 → GTK 收件箱通过 | 待 Windows 实机 |
| Linux | GTK → Mac 内置程序通过 | Debian 容器内 CLI 和 GTK 双窗口通过 | 待 Windows 实机 |
| Windows | 待 Windows 实机 | 待 Windows 实机 | 待 MSVC runner 执行 |

## 证据与范围

- **Mac ↔ Linux**。通过 Docker 的 UDP 49180 端口配对，重开 Linux 窗口后用 UDP 49181 接收 `项目计划 12月.txt`。把发送端源文件改成其他内容后重发，同名文件被拒收，收件箱原文件保持不变。再由 GTK 向 Mac 临时收件端口回传。两端逐字节核对了 1,638,425 字节的内容、指纹和保存回执。
- **本地进程**。[QUIC 集成测试](../crates/cd-sync/tests/quic_process.rs) 启动真实程序，覆盖拒绝配对、错误指纹、撤销信任、中文与表情文件名、空文件、重名、控制会话断线和重启。中断用例用库客户端在收到 `Ready` 后截断上传，检查接收进程失败且目录为空，再启动新进程重发并反向传输。恢复指复用信任、重新发送整个文件。没有断点续传。
- **安全校验**。[接收端测试](../crates/cd-sync/src/transfer.rs) 覆盖短数据、错误摘要、传输中撤销信任、越界路径、Windows 保留名和文件大小限制。按当前协议，单文件上限 4 GiB。上限由测试验证参数边界，尚未跨机实传 4 GiB。
- **Linux 桌面**。GTK 4 在 Xvfb 和无显示器的 Weston Wayland 下通过两个窗口的配对拒绝、重试、重启、收件回执、重名保护和关闭监听测试。已验证用户级安装及菜单文件格式。实体桌面选择器和实际发行版的应用菜单仍需验收。
- **Windows**。在 Linux 用 MinGW 交叉链接了 `x86_64-pc-windows-gnu` 的 `cd-peer.exe` 与 `quic_process` 测试程序，未运行这些程序。PowerShell 归档与校验步骤在 Linux 容器用 GNU 产物演练。[CI](../.github/workflows/ci.yml) 面向 `windows-2022` 上的 `x86_64-pc-windows-msvc`。本机回环和跨机互传分开记录。作业未分配 runner、执行步骤为零时，查看 GitHub 注解区分账单限制、排队和实际编译或测试错误。

## 复测命令

```sh
cargo test --locked -p cd-sync --test quic_process
cargo test --locked -p cd-sync --lib transfer::tests
```

在已安装 GTK 依赖的 Debian 或 Ubuntu 上运行。测试在临时数据目录安装，使用回环地址和动态端口。

```sh
sudo apt-get install xvfb xauth desktop-file-utils
cargo build --locked -p cd-sync --bin cd-peer
./linux/test.sh target/debug/cd-peer
# 已登录的 Wayland 桌面可另跑一遍
GDK_BACKEND=wayland /usr/bin/python3 linux/test_workspace.py target/debug/cd-peer
```

macOS 的 `--windows` 用于打开原生便笺窗口。

```sh
./macos/test.sh --windows
cargo test --locked -p cd-sync --test quic_process -- --ignored --test-threads=1
```

Windows x64 开发机安装 MSVC 和 Windows SDK 后运行。

```powershell
cargo build --locked --release -p cd-sync --bin cd-peer --target x86_64-pc-windows-msvc
cargo test --locked --release -p cd-sync --test quic_process --target x86_64-pc-windows-msvc
```

## 每组实体设备的验收

按[平台指南](platforms.md)配置两个独立的测试资料目录。每组按下列步骤执行，交换方向后再做一次。记录日期、提交、系统与架构、入口、网络与放行范围、实际字节数、SHA-256、回执和失败原因。记录中不含密钥、验证码和完整资料目录。

1. 在可信网络限制 UDP 入站到测试对端。A 等待配对，B 连接。先拒绝一次并确认未新增信任，再核对相同六位码完成配对。核对双方 `peers` 与另一端 `IDENTITY`。
2. 重启两端。A 开启收件，B 发送空文件、`报告 🦀 01.txt` 和大于 1 MiB 的二进制文件。核对回执和字节数，并用 `shasum -a 256`、`sha256sum` 或 `Get-FileHash -Algorithm SHA256` 比较源文件和收件文件。
3. 改动源文件后同名重发，应拒收且旧文件摘要不变。用 `--as` 指定新名称后应成功。改为 `../outside.txt` 或 `CON.txt` 应失败且没有额外文件。
4. 在较大文件传输途中停止发送。等待收件端清理，检查没有半成品被当作成功文件。重开进程，用原指纹从头发送。核对摘要。
5. A 执行 `forget`，B 再次发送应被拒绝。重新配对、交换方向复测。停止监听并清理临时放行规则。

## 桌面能力的下一步

| 阶段 | 共享逻辑与平台工作 | 验收条件 |
| --- | --- | --- |
| 文件工作台 | 在 Rust 中维护信任、文件名校验和保存回执。GTK 逐步补齐设备备注、撤销、批量队列和重试。Windows 先用 WinUI 3 或 WPF 调用同一 `--events` 接口，使用原生文件选择器和受控子进程生命周期 | 三端均能区分字节进度、保存成功和拒收。取消或退出后释放监听 |
| 剪贴板 | 先协商能力和单次授权，再支持显式发送文本。平台适配分别使用 NSPasteboard、GDK Clipboard 与 Windows Clipboard。共享层负责大小、去重和回环抑制 | 未授权设备无内容，过期或撤销后停止同步。敏感内容不进日志 |
| 键鼠 | 复用 `cd-sync` 的控制会话和所有权状态，先验证应用内输入，再单独评估系统权限。Wayland 走桌面门户，X11 和 Windows 使用各自后端 | 本地抢回、拒绝、失联、锁屏和撤销均恢复本地控制。缺少权限时明确禁用 |

旧版 `cd-x11-*`、`cd-daemon` 和 `cd-ui` 保持独立。上述规划不会自动继承旧协议的剪贴板、输入、设备记录或目录续传能力。
