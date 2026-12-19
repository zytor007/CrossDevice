# 参与开发

[English](#english) · [使用指南](docs/guide.md) · [验收矩阵](docs/validation-2026-12-19.md)

## 参与边界

请先阅读[行为准则](CODE_OF_CONDUCT.md)和[安全反馈说明](SECURITY.md)。公开反馈使用合成资料，安全细节通过私下渠道传递。

## 反馈问题

- 安装、配对和使用疑问可到[讨论区](https://github.com/zytor007/CrossDevice/discussions)。故障、翻译和功能建议可用[对应表单](https://github.com/zytor007/CrossDevice/issues/new/choose)。
- 请写明两端的系统、架构、界面、版本或提交号、操作方向和复现步骤。文件问题请区分发送进度、对方实际保存和收到回执这三种状态。
- 只附脱敏的测试数据。涉及越权、泄露或意外覆盖时，请先看[安全反馈说明](SECURITY.md)。

## 验证改动

从仓库根目录运行与改动相关的检查。文档、语言和版本检查使用 Python 3.11 或更高版本。Rust 使用 stable 工具链。

```sh
python3 tools/check_docs.py
python3 tools/check_locales.py
python3 tools/check_release.py
cargo fmt --all -- --check
cargo test --locked -p cd-sync
```

| 改动 | 相关检查 |
| --- | --- |
| macOS SwiftUI | 在 Mac 上运行 `./macos/test.sh` |
| Linux GTK | 构建 `cargo build --locked -p cd-sync --bin cd-peer`，再运行 `./linux/test.sh target/debug/cd-peer` 和 `./linux/test-wayland.sh target/debug/cd-peer` |
| Windows WPF | 在 Windows 上运行 `./windows/test.ps1`。使用 `-InteractivePickers` 验证原生选择器时只选择临时测试文件 |
| 传输与协作 | 在两份独立资料中核对配对、拒绝、撤回和退出。参见[互测命令](docs/interop.md) |
| 翻译与界面 | 在[共享资源](locales/messages.json)中维护稳定键与参数。检查简体中文、英语、伪本地化的长文本、换行和错误提示。参见[语言验收](docs/localization.md) |

测试请使用独立设备身份、合成文件和隔离剪贴板。保持系统级输入关闭。显示器交换与应用内控制应分别取得双方同意，每次交接重新批准。请勿提交个人资料、密钥、配对码、真实文件、原始日志或未经处理的截图。

## 提交拉取请求

描述使用场景、改动及受影响的平台。列出执行的命令、结果和仍待验证的部分。注明原生、容器、模拟或交叉构建环境。若改动会影响使用方法、语言或升级流程，请同步更新[中文首页](README.md)、[英文首页](README_EN.md)和相关指南。

## English

Read the [Code of Conduct](CODE_OF_CONDUCT.md#english) and [security policy](SECURITY.md#english) first. Use disposable data in public reports and keep security details private.

Use [Discussions](https://github.com/zytor007/CrossDevice/discussions) for setup questions and the [issue forms](https://github.com/zytor007/CrossDevice/issues/new/choose) for bugs, translations and feature ideas. Include both builds, systems, architectures, direction and reproduction steps. For file transfers, distinguish progress, the saved file and the receipt. Read the [security policy](SECURITY.md#english) before sharing sensitive information.

Run the relevant checks listed above from the repository root with Python 3.11+ and stable Rust. See the [platform commands](README_EN.md#platform-status) and [localization guide](docs/localization-en.md). Keep message keys and placeholder meanings stable. Check Simplified Chinese, English and pseudo-localization.

Use independent profiles, synthetic files and private clipboards. Keep system input disabled. Require consent for screen exchange and fresh approval for each in-app handoff. Remove personal data, keys, pairing codes and sensitive paths from reports and screenshots.

In the pull request, explain the user-visible change, commands, results and remaining gaps. Identify which tests ran on native hardware, in a container or in simulation, and which targets were only cross-built. Update both README files and the relevant guides if behavior changes.
