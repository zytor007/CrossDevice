# CrossDevice

CrossDevice 让同一网络中的两台设备传文件、交接输入，并在 macOS 上共同编辑一份自动保存的 UTF-8 便笺。Mac 用户可以在原生工作台完成配对和日常协作。工作台与终端工具 `cd-peer` 共用 QUIC 协议、设备身份和信任记录。

## 打开 macOS 工作台

在装有 Rust 和 Xcode Command Line Tools 的 Mac 上运行以下命令。脚本为当前架构生成可双击的应用，内含通信程序。工作台支持 macOS 13 及以上版本。

```sh
./macos/build.sh
open target/macos/CrossDevice.app
```

![工作台首次打开时的连接引导、文件收发与便笺入口](docs/images/workspace.png)

**第一次配对**。在主界面，一端点击「在本机等待」，另一端点击「连接对方」。等待端点击「等待配对」。连接端可选择附近的等待设备，或输入对方显示的配对地址。双方在 60 秒内分别核对并输入对方显示的六位数字。

![实际设备列表，可设置本机备注、切换当前设备或移除配对](docs/images/devices.png)

![配对设置面板](docs/images/pairing.png)

| 想做什么 | 接收端 | 发起端 |
| --- | --- | --- |
| 发送文件 | 打开「本机收件箱」，选接收目录并开启 | 在「发送文件」中选设备，输入收件地址，可添加多份文件并改接收文件名。逐项显示进度，完成后核对保存回执 |
| 一起写便笺 | 在「协作便笺」中选设备与「共享本机便笺」，选择或新建文本，然后点「等待加入」 | 选「加入对方便笺」，连接后在输入面板申请交接。对方在便笺窗口允许后即可编辑 |
| 中断或再次协作 | 工作台侧栏显示进行中操作和进度，可返回处理其他页面，之后重开面板或停止操作 | 「配对设备」可切换当前设备、设置本机备注或移除配对。活动记录可搜索、筛选、定位文件并重试发送 |

配对、文件收件和便笺默认分别使用 UDP 端口 `49180`、`49181` 和 `49182`。监听端可展开端口设置，另一端使用它实际显示的地址。两端连接不同网络或地址发生变化时，可重新填写。只有等待配对期间，工作台才通过 Bonjour 广播设备。在无法发现附近设备的网络中可以手动填写 IP 和端口。

「活动记录」保留最近 100 条本地记录，可搜索设备、文件名和路径，按记录类型与结果筛选，在访达中显示文件，也可重新发送记录中的文件。默认资料目录为 `~/Library/Application Support/CrossDevice/Device`。点击左下角「本机资料」可切换到已有的终端资料目录。工作台把设备名称、地址和活动写入该目录中的 `workspace.json`。设备信任由 `cd-peer` 读取和校验。

![真实批量发送后的活动记录，显示文件名、保存结果、设备和访达入口](docs/images/activity.png)

同一台 Mac 上试用两个独立身份时，可分别启动两个实例。收件端显示地址后，发起端也可使用 `127.0.0.1` 加对应端口连接。

```sh
open -n target/macos/CrossDevice.app --args --profile "$HOME/.crossdevice/a" --name "书房 Mac"
open -n target/macos/CrossDevice.app --args --profile "$HOME/.crossdevice/b" --name "工作室 Mac"
```

## 终端构建与首次配对

在两端的项目根目录构建。macOS 使用 Xcode Command Line Tools 编译原生窗口。

```sh
cargo build --release --locked -p cd-sync --bin cd-peer
```

以下示例在同一台机器的两个终端中运行。每个终端先设置自己的设备资料目录和名称。实际连接两台设备时，把两端的 `addr` 都改为 B 的局域网 IP 和 UDP 端口。

**终端 B · 接收端**

```sh
peer=./target/release/cd-peer
profile=~/.crossdevice/b
name=DeviceB
addr=127.0.0.1:49180
"$peer" "$profile" "$name" pair-listen "$addr"
```

**终端 A · 发起端**

```sh
peer=./target/release/cd-peer
profile=~/.crossdevice/a
name=DeviceA
addr=127.0.0.1:49180
"$peer" "$profile" "$name" pair "$addr"
```

在 60 秒内，分别输入对端屏幕上的六位 `COMPARE` 码。留空回车可拒绝。成功后，两端的 `PAIRED` 都显示对端指纹。**在每个终端中分别设置** `remote='本终端 PAIRED 后的指纹'`。以后可运行 `"$peer" "$profile" "$name" peers` 找回已保存的指纹，或用 `id` 查看本机指纹。

## 在 macOS 上协作

B 选择一份 UTF-8 便笺和接收附件的目录。可以续写已有文件，也可以在已有目录中新建便笺。B 可以省略 `--inbox` 来开启只编辑便笺的会话。

```sh
"$peer" "$profile" "$name" control-listen "$addr" "$remote" \
  --editor "$HOME/协作便笺.txt" --inbox "$HOME/Downloads/CrossDevice"
```

A 在自己的终端打开输入面板。

```sh
"$peer" "$profile" "$name" control "$addr" "$remote" --pad
```

1. A 点击「申请交接」，或把指针移到面板的彩色右边缘。B 在 7.5 秒内点击「允许本次交接」。
2. A 在面板中移动、点击和滚动指针，或用方向键、回车和退格编辑 B 的便笺。底部输入框支持中文输入法，按回车发送整行。文字和光标的作用范围是这份便笺，B 的文本改动会自动保存。
3. A 在面板中按 Esc 或点击「归还控制」。B 可随时在便笺中输入、点击或滚动来收回控制。之后再次编辑需要新的交接。关闭窗口会结束会话。
4. B 启用了会话附件时，A 可从访达拖入单个文件，或点击「发送文件…」。两端会显示结果。文件与输入走独立的 QUIC 流，传输期间可以继续编辑。

面板在全屏和拖文件期间会暂停边缘交接。切出正在控制的面板时会收回控制。连接每 200 毫秒发送心跳，连续 750 毫秒未收到对端消息会在下一次检查时结束会话。连接恢复后重新运行两条会话命令即可。

## 仅使用终端

B 运行 `control-listen "$addr" "$remote"`，A 运行 `control "$addr" "$remote"`，两个命令都带上前文的程序、资料目录和设备名称。B 可附加 `--inbox 目录`。终端接收端把收到的输入显示为 `INPUT` 记录，也可以与另一端的 macOS 窗口混用。

| 操作端 | 会话中输入 | 结果 |
| --- | --- | --- |
| A | `handoff` | 申请交接，两端显示 `STATE pending N` |
| B | `accept N` 或 `reject N` | 使用当前请求号，允许或拒绝本次交接 |
| A | `text 你好`、`key enter` | 发送一行文字或一个编辑键 |
| A | `move 32768 32768`、`click left`、`scroll -2` | 指向可视区域的中心、单击或滚动。两个坐标各为 0 至 65535 |
| A | `file /完整路径/文件名` | 向 B 已启用的收件箱发送一个文件，路径可含空格 |
| A / B | `return` / `take` | 请求归还 / 立即收回 |
| 任一端 | `suspend`、`resume`、`quit` | 暂停输入、恢复到本机控制、结束会话 |

文字每次最多 4096 个 UTF-8 字节。支持的编辑键为 `enter`、`tab`、`backspace` 以及四个方向键。

## 单独发送文件

B 开启收件箱。使用 `receive` 接收一次即退出，使用 `serve` 则逐个接收，直到按 Ctrl+C。

```sh
"$peer" "$profile" "$name" serve "$addr" "$HOME/Downloads/CrossDevice"
```

A 发送本地文件，将最后一个参数换成实际的文件路径。可选 `--as` 指定它在 B 的收件箱中保存时使用的文件名。

```sh
"$peer" "$profile" "$name" send "$addr" "$remote" "./报告.pdf" --as "汇总-2026.pdf"
```

接收端只在所选收件箱内创建文件。单文件上限为 4 GiB，接收端按块核对长度和 BLAKE3 校验和，检查信任后原子保存。遇到同名文件会拒收，可用不同的 `--as` 文件名重试。A 的 `SENT` 表示 B 已确认保存；如果回执途中断线，可在 B 的收件箱核对文件。

## 身份、撤销与连接检查

`identity.json` 保存本机证书和未加密私钥，Unix 上要求仅所有者可访问。`whitelist.json` 保存受信任的对端指纹。配对码由双方分别从当前双向 TLS 1.3 连接计算。

```sh
"$peer" "$profile" "$name" forget "$remote"
```

撤销后新的连接会被拒绝，运行中的输入会话会在心跳检查时关闭，收件箱也会在提交文件前重查信任。重新配对可恢复信任。要单独检查重连，在 B 运行 `listen "$addr"`，在 A 运行 `connect "$addr" "$remote"`；两端成功输出 `CONNECTED` 后退出。

## 验证

```sh
cargo test --locked --workspace --all-features
cargo clippy --locked --workspace --all-features --all-targets -- -D warnings
```

工作台集成检查使用两个临时资料目录，走真实的配对、取消重试、文件保存回执、重名拒收和撤销流程。在已登录图形桌面的 Mac 上，增加 `--windows` 会同时验收原生便笺的创建、加入与关闭。

```sh
./macos/test.sh --windows
```

在已登录图形桌面的 Mac 上，可额外运行原生输入面板和便笺验收。便笺测试使用两个独立进程和临时资料目录。

```sh
cargo test --locked -p cd-sync --test quic_process macos_ -- --ignored --test-threads=1
```
