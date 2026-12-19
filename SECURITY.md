# 安全反馈

[English](#english)

如果发现未授权访问、授权撤回后输入仍生效、设备资料泄露或文件被意外覆盖，请停止使用受影响的功能。保留复现所需的最少信息。

**请勿在公开 Issue、讨论、提交或拉取请求中披露漏洞细节。** 在仓库的 [Security 页面](https://github.com/zytor007/CrossDevice/security)查看是否提供私密报告入口。若没有，请在[讨论区](https://github.com/zytor007/CrossDevice/discussions)只询问维护者如何私下联系，待渠道确认后再发送详情。

私下报告时请说明版本或提交号、平台、受影响的操作和预期授权边界。使用隔离资料及合成文件。请勿发送私钥、身份文件、配对码、真实剪贴板内容或未脱敏日志。当前 `cd-peer` 与早期 Linux X11 的 `crossdev` 使用不同的协议，请注明受影响的实现。

## English

Stop using the affected feature if you encounter unauthorized access, input after revocation, exposed device data or unexpected overwrites. Retain only the minimum evidence needed to reproduce the problem.

**Keep vulnerability details out of public issues, discussions, commits and pull requests.** Check the [Security page](https://github.com/zytor007/CrossDevice/security) for a private reporting option. If unavailable, ask for a private contact method in [Discussions](https://github.com/zytor007/CrossDevice/discussions) without disclosing the issue. Wait for a confirmed channel before sharing details.

In a private report, include the version or commit, platform, affected action and expected authorization boundary. Specify whether the issue affects the current `cd-peer` protocol or the legacy X11 `crossdev` implementation. Use disposable profiles and synthetic files. Omit private keys, identity files, pairing codes, real clipboard contents and unredacted logs.
