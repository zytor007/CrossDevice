import AppKit
import Combine
import Darwin
import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}
private func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw CheckFailure(message) }
}
private func until(_ message: String, _ ready: () -> Bool) throws {
    let end = Date().addingTimeInterval(20)
    while !ready() {
        if Date() >= end { throw CheckFailure("等待超时 · " + message) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
}
private func start(_ desk: Workspace, _ action: Action, _ address: String, peer: String = "", path: URL? = nil) throws {
    if let error = desk.start(action, address: address, peer: peer, path: path, exchangeScreens: action.flow == .note) { throw CheckFailure(error) }
}
/// Keep tests off well-known user ports. The peer owns the test socket after startup.
private func loopback() throws -> String {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    guard fd >= 0 else { throw CheckFailure("无法分配测试 UDP 端口") }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(MemoryLayout.size(ofValue: addr))
    let result = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { local in
            guard bind(fd, local, size) == 0 else { return -1 as Int32 }
            return getsockname(fd, local, &size)
        }
    }
    try check(result == 0, "分配端口失败")
    return "127.0.0.1:\(UInt16(bigEndian: addr.sin_port))"
}

@main
struct WorkspaceCheck {
    static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        let delayed = PeerEvent(event: "state", phase: "remote")
        try check(delayed.expired(since: .now, at: .now.advanced(by: .milliseconds(751))), "过期批准")
        try check(!PeerEvent(event: "state", phase: "local").expired(since: .now, at: .now.advanced(by: .seconds(2))), "收回必须执行")
        setenv("CROSSDEVICE_TEST_BACKGROUND", "1", 1)
        let executable = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("crossdevice-check-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = Workspace(profile: root.appendingPathComponent("a"), name: "书房 Mac", executable: executable)
        try until("读取资料") { !a.refreshing }
        let initialIdentity = a.identity
        for code in ["en-US", "qps-ploc", "zh-CN"] {
            a.changeLanguage(code)
            let stored = try String(contentsOf: a.profile.appendingPathComponent("language.txt"), encoding: .ascii)
            try check(stored == code + "\n" && L10n.language == code && a.identity == initialIdentity, "语言资料")
            try check(L("ui.items", "2", "Résumé-{0} 🦀").contains("Résumé-{0} 🦀"), "格式化文件名")
            try check(L("ui.devices").hasPrefix("⟦") == (code == "qps-ploc"), "伪本地化")
            try check(byteLabel(0) == "0 B" && byteLabel(1 << 10) == "1 KiB"
                && byteLabel(1_572_864) == "1.5 MiB" && byteLabel(1 << 32) == "4 GiB", "字节单位")
            let date = Date(timeIntervalSince1970: 1_797_657_600)
            let stamp = date.formatted(.dateTime.locale(L10n.locale).year().month().day().hour().minute())
            try check(stamp.contains("2026") && stamp.contains(":"), "活动时间")
            let chain = errorAdvice("context: missing saved receipt: /fixture", action: .send)
            try check(chain == L("ui.no_receipt_check_the_inbox_then"), "回执错误链")
            if code == "en-US" {
                try check(L("ui.results","1") == "1 result" && L("ui.results","2") == "2 results", "单复数")
            }
        }
        print("PASS: languages, profile, Unicode, units, timestamps, receipt error, plural, stale grant")
        let b = Workspace(profile: root.appendingPathComponent("b"), name: "工作室 Mac", executable: executable)
        defer { a.shutdown(); b.shutdown() }
        try until("读取身份") { !a.refreshing && !b.refreshing }
        try check(!a.identity.isEmpty && !b.identity.isEmpty && a.identity != b.identity, "两份独立身份")
        try check(a.peers.isEmpty && b.peers.isEmpty, "首次打开没有预置设备")
        let wide = ScreenSample(x: -1440, y: 0, width: 1440, height: 900, pixels_w: 2880, pixels_h: 1800,
                                scale: 2, mm_w: 480, mm_h: 300, rotation: 0)
        let tall = ScreenSample(x: 0, y: -120, width: 1080, height: 1920, pixels_w: 1350, pixels_h: 2400,
                                scale: 1.25, mm_w: 270, mm_h: 480, rotation: 90)
        let layout = LayoutPreview(wide, tall, canvas: CGSize(width: 410, height: 206))
        try check(abs(layout.local.width - layout.other.height) < 0.01, "按实际毫米缩放横屏和竖屏")
        for side in ["left", "right", "top", "bottom"] {
            for offset in [-100.0, -20.0, 0.0, 25.0, 100.0] {
                let delta = layout.delta(side, offset)
                let o = layout.origin(delta)
                try check(abs(o.width + delta.width) + layout.other.width / 2 <= 205 &&
                          abs(o.height + delta.height) + layout.other.height / 2 <= 103, "极限偏移不裁切")
                let snap = layout.snap(delta, from: side)
                try check(snap.0 == side && snap.1 == offset, "拖动和预览使用相同坐标")
            }
        }
        try check(layout.snap(layout.delta("left", 15), from: "right") == ("left", 15), "拖到另一侧")
        let equal = LayoutPreview(wide, nil, canvas: CGSize(width: 420, height: 192))
        for side in ["left", "top", "right", "bottom"] {
            try check(equal.snap(equal.delta(side, -3), from: side) == (side, 0), "拖到中心附近吸附")
            func marks(_ offset: Int, _ point: Int) -> EdgePreview {
                EdgePreview(equal, ScreenRoute(revision: "", side: side, source: 0, target: 0,
                                              offset: offset, dead: 8, position: point))
            }
            let span = marks(25, 31)
            try check(span.lands && abs(span.usableLo - 0.31) < 1e-9 &&
                      abs(span.usableHi - 0.94) < 1e-9 && !marks(25, 30).lands, "两端死区和预计落点")
            try check(marks(-75, 15).valid && !marks(-76, 15).valid && !marks(100, 100).lands, "重叠阈值")
        }
        print("通过 · 横竖屏预览比例、四向拖动及极限偏移")
        var listening = DeskRun(action: .inbox, endpoint: "0.0.0.0:51129", peer: "")
        listening.address = listening.endpoint
        a.refreshAddresses(["192.0.2.8", "192.0.2.9"])
        try check(a.shareAddresses(listening) == ["192.0.2.8:51129", "192.0.2.9:51129"], "展示不同网卡和实际端口")
        a.refreshAddresses([])
        try check(a.shareAddresses(listening).isEmpty, "断网不推荐回环地址")
        a.refreshAddresses(["192.0.2.17"])
        try check(a.shareAddresses(listening) == ["192.0.2.17:51129"], "换网后撤下旧地址")
        listening.address = "127.0.0.1:51200"
        try check(a.shareAddresses(listening) == ["127.0.0.1:51200"], "保留指定绑定")
        a.refreshAddresses()
        let routes = ["192.0.2.5:49181", "[fe80::1%3]:49181"]
        let nearby = Nearby.Candidate(id: "1", name: "Studio", platform: "Linux", service: "files",
                                      fingerprint: b.identity, address: routes[0], addresses: routes)
        try check(Nearby.inboxAddresses(for: b.identity, in: [nearby, nearby]) == routes, "多个地址去重和保序")
        try check(Nearby.suggestedInbox(for: b.identity, previous: routes[1], in: [nearby]) == routes[1], "仍在广播的上次成功地址优先")
        try check(Nearby.suggestedInbox(for: b.identity, previous: "[fe80::1%9]:49181", in: [nearby]) == routes[0], "切换网卡后不沿用旧作用域")
        try check(Nearby.inboxAddresses(for: a.identity, in: [nearby]).isEmpty, "仅显示当前设备的地址")
        try check(errorAdvice("insufficient disk space", action: .inbox).contains("本机"), "收件空间提示")
        print("通过 · 合成多网卡地址、指纹筛选和本机空间提示")
        try check(a.start(.pairJoin, address: "example:123") != nil, "拒绝无效地址")

        func request() throws {
            let addr = try loopback()
            try start(b, .pairHost, addr)
            try until("监听配对") { b.runs[.pair]?.address == addr }
            try start(a, .pairJoin, addr)
            try until("两端配对提示") { a.runs[.pair]?.code != nil && b.runs[.pair]?.code != nil }
        }
        try request()
        b.stop(.pair)
        try until("一端取消，另一端自动退出核对") { a.runs[.pair]?.active == false && b.runs[.pair]?.active == false }
        try check(a.peers.isEmpty && b.peers.isEmpty, "取消不会建立信任")
        try request()
        let correct = a.runs[.pair]!.code!
        a.confirm(correct == "999999" ? "000000" : "999999")
        b.confirm(correct)
        try until("拒绝配对") { a.runs[.pair]?.active == false && b.runs[.pair]?.active == false }
        try check(a.runs[.pair]?.status == .failed && b.runs[.pair]?.status == .failed && a.peers.isEmpty && b.peers.isEmpty, "错误码不能写入信任")
        try request()
        a.confirm(b.runs[.pair]!.code!)
        b.confirm(a.runs[.pair]!.code!)
        try until("双方配对与刷新") { !a.refreshing && !b.refreshing && a.runs[.pair]?.status == .success && b.runs[.pair]?.status == .success && a.selected == b.identity && b.selected == a.identity }
        try check(a.label(b.identity) == b.name && b.suggested(.send, peer: a.identity) == "127.0.0.1:49181", "保存设备名称及实际连接地址")
        try check(a.clipboardAddress(b.identity) == "127.0.0.1:49183" && a.clipboardAddress("unknown").isEmpty, "剪贴板使用选定设备的地址")
        a.rename(b.identity, to: "  设计组 Mac  ")
        try check(a.label(b.identity) == "设计组 Mac" && a.store.devices[b.identity]?.name == b.name, "本地备注不改变对方真实名称")
        if CommandLine.arguments.contains("--windows") {
            let source = NSPasteboard.withUniqueName()
            let dest = NSPasteboard.withUniqueName()
            defer { source.releaseGlobally(); dest.releaseGlobally() }
            source.clearContents()
            try check(source.setString("跨设备剪贴板 🦀\n第二行", forType: .string), "准备独立测试剪贴板")
            let addr = try loopback()
            b.shareOnce(peer: a.identity, address: addr, receive: true, board: dest)
            try until("剪贴板等待") { b.clipboardStatus.contains(addr) }
            a.shareOnce(peer: b.identity, address: addr, receive: false, board: source)
            try until("写入一次") { a.clipboard == nil && b.clipboard == nil }
            try check(a.clipboardStatus.contains("对方已写入") && b.clipboardStatus.contains("已写入本机") &&
                      source.string(forType: .string) == dest.string(forType: .string), "剪贴板写入回执")
            try check(!a.clipboardDigest.isEmpty && a.clipboardDigest == b.clipboardDigest, "剪贴板摘要一致")
            let changedAddress = try loopback()
            b.shareOnce(peer: a.identity, address: changedAddress, receive: true, board: dest)
            try until("授权接收") { b.clipboardStatus.contains(changedAddress) }
            dest.clearContents()
            dest.setString("保留本机新复制的内容", forType: .string)
            source.clearContents()
            source.setString("另一份文本", forType: .string)
            a.shareOnce(peer: b.identity, address: changedAddress, receive: false, board: source)
            try until("拒绝覆盖新内容") { a.clipboard == nil && b.clipboard == nil }
            try check(!a.clipboardStatus.contains("已写入") && dest.string(forType: .string) == "保留本机新复制的内容", "本机剪贴板优先")
            let sync = try loopback()
            b.syncText(peer: a.identity, address: sync, host: true, both: true, board: dest)
            try until("自动同步等待") { b.clipboardStatus.contains(sync) }
            a.syncText(peer: b.identity, address: sync, host: false, both: true, board: source)
            try until("同步就绪") { a.clipboardStatus.contains("已连接") && b.clipboardStatus.contains("已连接") }
            source.clearContents()
            source.setString("双向测试", forType: .string)
            try until("自动同步发送") { dest.string(forType: .string) == "双向测试" && a.clipboardStatus.contains("已写入") }
            dest.clearContents()
            dest.setString("反向测试", forType: .string)
            try until("反向同步") { source.string(forType: .string) == "反向测试" }
            source.clearContents()
            source.setString("synthetic", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            source.setString("protected-test", forType: .string)
            try until("敏感标记") { a.clipboardStatus.contains("已跳过") }
            try check(dest.string(forType: .string) == "反向测试", "敏感标记过滤")
            a.stopClipboard()
            try until("结束自动同步") { a.clipboard == nil && b.clipboard == nil }
            print("通过 · 自动双向纯文本、敏感标记、关闭同步")
            print("通过 · 独立 NSPasteboard 单次授权、文本交换、回执与本机复制优先")
        }
        let bad = root.appendingPathComponent("无效资料")
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: bad.appendingPathComponent("identity.json"))
        let before = a.identity
        var switched = false
        a.switchProfile(bad) { switched = true }
        try until("检查新资料") { !a.refreshing }
        try check(a.identity == before && a.selected == b.identity && a.problem != nil && !switched,
                  "损坏资料不能替换可用身份")
        a.problem = nil
        print("通过 · 双向核对、拒绝、重试与真实设备身份")

        let inbox = root.appendingPathComponent("接收 目录")
        let source = root.appendingPathComponent("会议素材 🗂.txt")
        try Data("一起校对这份文件。\n".utf8).write(to: source)
        let receive = try loopback()
        try start(b, .inbox, receive, path: inbox)
        try until("收件箱监听") { b.runs[.inbox]?.address == receive }
        var reports: [Int64] = []
        let observation = b.$runs.sink { runs in
            if let count = runs[.inbox]?.bytes { reports.append(count) }
        }
        defer { observation.cancel() }
        func send(_ expected: RunStatus) throws {
            try start(a, .send, receive, peer: b.identity, path: source)
            try until("发送回执") { a.runs[.send]?.active == false }
            try check(a.runs[.send]?.status == expected, a.runs[.send]?.detail ?? "没有发送结果")
        }
        try send(.success)
        try until("接收活动") { b.store.activities.contains { $0.path == inbox.appendingPathComponent(source.lastPathComponent).path } }
        let saved = try Data(contentsOf: inbox.appendingPathComponent(source.lastPathComponent))
        let original = try Data(contentsOf: source)
        try check(saved == original && a.runs[.send]?.bytes == Int64(saved.count), "接收文件与进度正确")
        try check(reports.contains(0) && reports.contains(Int64(saved.count)), "接收端有开始与校验进度")
        try send(.failed)
        try check(a.runs[.send]?.detail.contains("同名") == true && b.runs[.inbox]?.active == true, "冲突后仍可继续接收")
        let empty = root.appendingPathComponent("空文件")
        try Data().write(to: empty)
        try start(a, .send, receive, peer: b.identity, path: empty)
        try until("零字节文件回执") { a.runs[.send]?.status == .success }
        try check(a.runs[.send]?.bytes == 0 && a.suggested(.send, peer: b.identity) == receive, "记录上次成功端口")
        var batch: [SendItem] = []
        let last = root.appendingPathComponent("日程.md")
        try Data("周三 15:00".utf8).write(to: last)
        batch.appendFiles([source, last, source])
        try check(batch.count == 2, "重复拖入的文件只保留一次")
        try check(SendItem(source, as: "../移出").validation != nil && SendItem(source, as: "CON.txt").validation != nil, "文件名校验")
        try check(a.start(.send, address: receive, peer: b.identity, files: batch) == nil, "开始批量发送")
        try until("队列重名后继续") { a.runs[.send]?.active == false }
        guard let mixed = a.runs[.send] else { throw CheckFailure("缺少批量结果") }
        try check(mixed.status == .failed && mixed.items.savedCount == 1 && mixed.items.last?.status == .success, "正确区分部分成功")
        try check(mixed.items.first?.message.contains("同名") == true && mixed.items.last?.message.isEmpty == true, "结果保留失败原因，成功项不继承错误")
        try check(mixed.fraction == 0.5, "重名失败后，最后一项完成不能把整批显示为 100%")
        var waiting = mixed
        waiting.items[1].status = .working
        waiting.bytes = waiting.total
        try check(waiting.fraction == 0, "等待保存回执不算已保存")
        var retry = mixed.items.unsaved
        try check(retry.count == 1 && retry.first?.url == source, "仅重试未保存的文件")
        retry[0].name = "会议素材 修订.txt"
        try check(a.start(.send, address: receive, peer: b.identity, files: retry) == nil, "改名重试")
        try until("改名保存") { a.runs[.send]?.status == .success && b.runs[.inbox]?.receivedCount == 4 }
        let second = try Data(contentsOf: inbox.appendingPathComponent(retry[0].name))
        try check(second == original && a.store.activities.first?.sentName == retry[0].name, "保留源路径和目标名称")
        let failed = a.store.activities.filter { $0.matches("素材", kind: .file, result: .failed) }
        try check(failed.count == 2, "关键词、类别、结果组合筛选")
        a.resend(failed[0])
        try check(a.sheet == .send && a.draft.first?.url == source && !a.sending, "从记录恢复草稿需确认后发送")
        a.draft = []
        a.sheet = nil
        a.removeActivities(Set(failed.map(\.id)))
        try check(!a.store.activities.contains { $0.outcome == .failed && $0.kind == .file } &&
                  FileManager.default.fileExists(atPath: source.path), "只删除记录，保留原文件")
        print("通过 · 资料切换保护、批量发送、接收进度、改名重试、活动筛选与移除")
        let paused = [SendItem(last, as: "暂停 A.md"), SendItem(last, as: "暂停 B.md")]
        try check(a.start(.send, address: "127.0.0.1:1", peer: b.identity, files: paused) == nil, "开始暂停测试")
        a.stop(.send, pause: true)
        try until("暂停队列") { a.runs[.send]?.active == false }
        try check(a.runs[.send]?.paused == true && a.draft.count == 2, "保留未完成文件")
        let reopened = Workspace(profile: a.profile, name: a.name, executable: executable)
        try until("重启后读取队列") { !reopened.refreshing }
        try check(reopened.draft.isEmpty && !reopened.sending, "重启时不自行发送")
        reopened.restoreQueue(b.identity)
        try check(reopened.draft.map(\.name) == paused.map(\.name) && !reopened.sending, "恢复队列和收件名称")
        reopened.shutdown()
        try check(a.start(.send, address: receive, peer: b.identity, files: reopened.draft) == nil, "继续队列")
        try until("继续队列") { a.runs[.send]?.status == .success }
        try check(a.store.devices[b.identity]?.pending == nil, "收到保存回执后清理队列")
        let cancelled = [SendItem(last, as: "取消 A.md"), SendItem(last, as: "取消 B.md")]
        try check(a.start(.send, address: receive, peer: b.identity, files: cancelled) == nil, "启动待取消的队列")
        a.stop(.send)
        try until("取消队列") { a.runs[.send]?.active == false }
        try check(a.store.devices[b.identity]?.pending == nil, "取消后不再提示恢复")
        print("通过 · 暂停、重启后手动恢复队列、逐项清理与取消")
        try check(!FileManager.default.fileExists(atPath: inbox.appendingPathComponent("取消 B.md").path), "取消后不启动排队文件")
        b.stop(.inbox)
        try until("收件箱关闭") { b.runs[.inbox]?.status == .success }
        print("通过 · 文件回执、中文路径、空文件、重名拒收与停止监听")

        if CommandLine.arguments.contains("--windows") {
            let note = root.appendingPathComponent("讨论便笺.txt")
            let addr = try loopback()
            let binary = root.appendingPathComponent("二进制.txt")
            try Data([0, 0xff, 0x20]).write(to: binary)
            try check(b.start(.noteHost, address: addr, peer: a.identity, path: binary) != nil, "提前识别非文本便笺")
            try start(b, .noteHost, addr, peer: a.identity, path: note)
            try until("便笺监听") { b.runs[.note]?.address == addr }
            try start(a, .noteJoin, addr, peer: b.identity)
            try until("两个原生窗口进入会话") { a.runs[.note]?.phase == "local" && b.runs[.note]?.phase == "local" }
            try until("两个原生窗口交换布局") { !a.runs[.note]!.revision.isEmpty && !b.runs[.note]!.revision.isEmpty }
            try check(a.runs[.note]!.remoteScreens == ScreenSample.current(), "本机真实屏幕快照")
            let route = ScreenRoute(revision: a.runs[.note]!.revision, side: "left", source: 0, target: 0, offset: 10, dead: 8, position: 50)
            let old = ScreenRoute(revision: route.revision, side: "right", source: 0, target: 0, offset: -10, dead: 8, position: 50)
            a.applyRoute(b.identity, old)
            a.disableRoute(b.identity)
            try until("尚未收到回执时停用") { a.runs[.note]?.mapping?.valid == false }
            try check(a.runs[.note]?.mapping?.request == 2, "停用回执序号")
            a.applyRoute(b.identity, old)
            a.disableRoute(b.identity)
            a.applyRoute(b.identity, route)
            try check(a.runs[.note]?.mapping == nil && a.runs[.note]?.mappingPending == true, "已失效的落点不显示")
            try until("输入面板左侧边缘和落点") { a.runs[.note]?.mapping?.side == "left" && a.runs[.note]?.mapping?.entry != nil }
            try check(a.runs[.note]?.mapping?.usable?.count == 2, "已扣除两端死区的可用范围")
            try check(a.runs[.note]?.mapping?.request == 5 && a.store.devices[b.identity]?.route?.request == nil, "仅接受最新回执且不保存序号")
            a.disableRoute(b.identity)
            try until("停用边缘") { a.runs[.note]?.mapping?.valid == false }
            print("通过 · 双方授权的显示器信息、左边缘落点、偏移和停用")
            a.stop(.note)
            try until("两端结束会话") { a.runs[.note]?.status == .success && b.runs[.note]?.status == .success }
            try check(FileManager.default.fileExists(atPath: note.path), "已创建便笺")
            print("通过 · 从工作台创建、加入、关闭原生便笺会话")
        }

        let restored = Workspace(profile: a.profile, name: "另一个名称", executable: executable)
        defer { restored.shutdown() }
        try until("重开工作台") { !restored.refreshing }
        try check(restored.name == a.name && restored.selected == b.identity && restored.label(b.identity) == "设计组 Mac" &&
                  restored.store.activities.count == a.store.activities.count && restored.suggested(.send, peer: b.identity) == receive, "重启后身份、配对、地址和活动保留")
        restored.forget(b.identity)
        try until("移除配对") { restored.forgetting == nil && !restored.refreshing && restored.peers.isEmpty }
        a.refresh()
        try until("外部撤销信任") { !a.refreshing && a.peers.isEmpty }
        try check(a.start(.send, address: receive, peer: b.identity, path: source) != nil, "不再授权发送")
        print("通过 · 重启复用、活动持久化与外部撤销")
    }
}
