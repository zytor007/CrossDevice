import Foundation

enum Page: String, CaseIterable, Identifiable {
    case home = "工作台", devices = "配对设备", activity = "活动记录", clipboard = "剪贴板", settings = "本机资料"
    var id: Self { self }
    var icon: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .devices: return "desktopcomputer"
        case .activity: return "clock.arrow.circlepath"
        case .clipboard: return "doc.on.clipboard"
        case .settings: return "desktopcomputer"
        }
    }
}

enum Flow: String, Identifiable, CaseIterable {
    case pair = "配对设备", send = "发送文件", inbox = "本机收件箱", note = "协作便笺"
    var id: Self { self }
    var icon: String {
        switch self {
        case .pair: return "link"
        case .send: return "paperplane"
        case .inbox: return "tray.and.arrow.down"
        case .note: return "square.and.pencil"
        }
    }
    var port: String {
        switch self {
        case .pair: return "49180"
        case .inbox, .send: return "49181"
        case .note: return "49182"
        }
    }
}

enum Action {
    case pairHost, pairJoin, send, inbox, noteHost, noteJoin
    var flow: Flow {
        switch self {
        case .pairHost, .pairJoin: return .pair
        case .send: return .send
        case .inbox: return .inbox
        case .noteHost, .noteJoin: return .note
        }
    }
    var listening: Bool { self == .pairHost || self == .inbox || self == .noteHost }
}
enum RunStatus { case working, success, failed, cancelled }
struct SendItem: Identifiable {
    let id = UUID()
    let url: URL
    var name: String
    var size: Int64
    var status: RunStatus?
    var message = ""

    init(_ url: URL, as name: String? = nil) {
        self.url = url.standardizedFileURL
        self.name = name ?? url.lastPathComponent
        self.size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    var validation: String? {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: url.path) else {
            return "找不到可读的文件。请移除后重新选择，文件夹需先压缩。"
        }
        guard size <= 4 * 1024 * 1024 * 1024 else { return "单个文件不能超过 4 GiB。" }
        guard !name.isEmpty, name.utf8.count <= 255, !name.hasSuffix(" "), !name.hasSuffix("."),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)) == nil,
              name.range(of: #"(?i)^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[1-9¹²³]|LPT[1-9¹²³])\s*(\.|$)"#,
                         options: .regularExpression) == nil else { return "请改用有效的文件名，最多 255 个 UTF-8 字节。" }
        return nil
    }
}

extension Array where Element == SendItem {
    var totalSize: Int64 { reduce(0) { $0 + $1.size } }
    var unsaved: [SendItem] { filter { $0.status != .success }.map { SendItem($0.url, as: $0.name) } }
    var savedCount: Int { filter { $0.status == .success }.count }
    mutating func appendFiles(_ urls: [URL]) {
        var existing = Set(map(\.url))
        for url in urls where existing.insert(url.standardizedFileURL).inserted {
            append(SendItem(url))
        }
    }
}

struct DeskRun: Identifiable {
    let id = UUID()
    let action: Action
    let endpoint: String
    var peer: String
    var path: URL?
    let started = Date()
    var status = RunStatus.working
    var title = "正在启动"
    var detail = ""
    var diagnostic = ""
    var address: String?
    var candidateName = ""
    var candidateHost = ""
    var code: String?
    var answered = false
    var paused = false
    var speed = ""
    var sendRate: Int64?
    var stopping = false
    var receipt = false
    var phase: String?
    var bytes: Int64?
    var total: Int64?
    var items: [SendItem] = []
    var index = 0
    var receivedCount = 0
    var receivedBytes: Int64 = 0
    var attachments = false
    var localScreens: [ScreenSample] = []
    var remoteScreens: [ScreenSample] = []
    var revision = ""
    var mapping: PeerEvent?
    var mapRequest: UInt64 = 0
    var mappingPending = false
    var active: Bool { status == .working }
    var current: SendItem? { items.indices.contains(index) ? items[index] : nil }
    var fraction: Double? {
        // Transmitted bytes are not a save receipt. A failed item must
        // still count as outstanding after the final item succeeds.
        if items.count > 1 { return Double(items.savedCount) / Double(items.count) }
        guard let bytes, let total else { return nil }
        return total == 0 ? 1 : min(1, Double(bytes) / Double(total))
    }
    var queueSeconds: Int64? {
        guard active, !stopping, !receipt, let bytes, let sendRate, sendRate > 0,
              !items.contains(where: { $0.status == .failed }) else { return nil }
        let left = items.filter { $0.status != .success }.totalSize - bytes
        return left > 0 ? (left - 1) / sendRate + 1 : nil
    }
}
enum ActivityKind: String, Codable, CaseIterable {
    case pairing = "设备", file = "文件", note = "便笺"
    var icon: String {
        switch self {
        case .pairing: return "link"
        case .file: return "doc"
        case .note: return "square.and.pencil"
        }
    }
}
enum Outcome: String, Codable, CaseIterable { case done = "done", failed = "failed", cancelled = "cancelled"
    var label: String {
        switch self {
        case .done: return "已完成"
        case .failed: return "未完成"
        case .cancelled: return "已取消"
        }
    }
}
struct Activity: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    let kind: ActivityKind
    let title: String
    let detail: String
    var outcome = Outcome.done
    var path: String?
    var peerID: String?
    var sentName: String?
    var received: Bool?
    func matches(_ search: String, kind filter: ActivityKind?, result: Outcome?) -> Bool {
        guard filter == nil || kind == filter, result == nil || result == outcome else { return false }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [title, detail, sentName ?? "", path ?? ""].contains {
            $0.localizedStandardContains(query)
        }
    }
}
struct PendingFile: Codable {
    let path: String
    let name: String
}
struct DeviceInfo: Codable {
    var pending: [PendingFile]?
    mutating func remember(_ items: [SendItem]) {
        let files = items.filter { $0.status != .success }.map { PendingFile(path: $0.url.path, name: $0.name) }
        pending = files.isEmpty ? nil : files
    }
    var route: ScreenRoute?
    var edge: String?
    var deadZone: Int?
    var name = ""
    var alias: String?
    var host = ""
    var fileAddress: String?
    var noteAddress: String?
}
struct DeskStorage: Codable {
    var discovery: Bool?
    var devices: [String: DeviceInfo] = [:]
    var activities: [Activity] = []
    var selectedPeer: String?
    var inboxPath: String?
    var notePath: String?
    var ports: [String: String] = [:]
}
func briefID(_ id: String) -> String {
    id.count > 16 ? "\(id.prefix(7))…\(id.suffix(6))" : id
}
func byteLabel(_ value: Int64) -> String {
    if value < 1024 { return "\(value) B" }
    return ByteCountFormatter.string(fromByteCount: value, countStyle: .binary)
}
func errorAdvice(_ raw: String, action: Action?) -> String {
    let message = raw.lowercased()
    if message.contains("missing saved receipt") { return "未收到回执。请先核对收件箱，保留原名重试。" }
    if message.contains("previously saved file moved or removed") { return "已保存的文件被移动或删除。请核对后再改名发送。" }
    if message.contains("insufficient disk space") || message.contains("no space left") {
        return action == .inbox || message.contains("no space left")
            ? "本机空间不足，请检查资料目录和收件目录所在磁盘。"
            : "对方磁盘空间不足，请为暂存和最终保存预留空间。"
    }
    if message.contains("source changed") { return "源文件已改变，已阻止续传。请确认内容后改名发送。" }
    if message.contains("checksum") { return "文件校验不一致，未保存。请清理损坏的续传任务再试。" }
    if message.contains("already exists") { return "收件箱已有同名文件。请改名后再发送。" }
    if message.contains("address already in use") { return "这个端口正在使用。请更换监听端口，再把新地址告诉对方。" }
    if action == .send && (message.contains("connection lost") || message.contains("timed out") || message.contains("elapsed")) {
        return "连接已中断。请核对对方收件箱，确认未保存后再恢复发送。"
    }
    if message.contains("timed out") || message.contains("elapsed") {
        return action?.flow == .pair ? "配对超时。请在两端重新开始配对，并在 60 秒内核对。" :
            "连接超时。请确认两台设备在同一网络，对方已开启相应功能，地址和端口一致。"
    }
    if message.contains("permission") || message.contains("not permitted") { return "无法访问所选文件或目录。请检查访问权限，或选择其他位置。" }
    if message.contains("denied") || message.contains("revoked") || message.contains("pair this peer") || message.contains("unexpected input peer") {
        return action?.flow == .pair ? "配对未获双方确认。请重新连接并核对两端显示的六位数字。" :
            "对端没有授权这次连接。请核对所选设备和地址，必要时重新配对。"
    }
    if message.contains("4 gib") { return "单个文件最大为 4 GiB，请选择较小的文件。" }
    if message.contains("invalid file name") { return "文件名含不支持的字符，请重命名后重试。" }
    if message.contains("file shrank") || message.contains("file grew") { return "发送期间文件大小发生变化。请先完成编辑，再次发送。" }
    if message.contains("checksum") || message.contains("incomplete file") { return "文件校验未通过，未保存文件。请重新发送。" }
    if message.contains("space left") { return "磁盘空间不足，请释放空间或选择其他接收目录。" }
    if message.contains("could not receive") { return "对方无法保存文件，请检查接收目录权限和可用空间。" }
    if message.contains("connection") || message.contains("refused") || message.contains("unreachable") || message.contains("closed") {
        return "连接已断开。请确认对方仍在等待，核对网络和地址后重试。"
    }
    if message.contains("no such file") { return "找不到文件或目录，请重新选择。" }
    if message.contains("identity") { return "设备身份无法读取或验证。请在「本机资料」检查所选资料目录。" }
    if message.contains("separate from") { return "请选择独立于设备资料目录的收件箱。" }
    if message.contains("lock note") { return "这份便笺已被占用。请结束其他编辑会话，或选择另一份文件。" }
    if message.contains("utf-8") { return "请选择 UTF-8 编码的纯文本文件。" }
    if raw.contains("便笺") { return raw }
    return "操作未完成，请检查设备状态和所选位置后重试。"
}

// Match Placement::resolve. Reported millimetres are already in display
// orientation. The fallback uses logical units at 96 DPI on both sides.
struct LayoutPreview {
    let local, other: CGSize
    private var gapX: Double { (local.width + other.width) / 2 + 8 }
    private var gapY: Double { (local.height + other.height) / 2 + 8 }

    init(_ source: ScreenSample?, _ target: ScreenSample?, canvas: CGSize) {
        func size(_ s: ScreenSample?) -> CGSize {
            guard let s else { return CGSize(width: 160, height: 100) }
            if let w = s.mm_w, let h = s.mm_h, w > 0, h > 0 { return CGSize(width: w, height: h) }
            return CGSize(width: Double(max(1, s.width)) * 25.4 / 96,
                          height: Double(max(1, s.height)) * 25.4 / 96)
        }
        let a = size(source), b = size(target ?? source)
        func bound(_ a: Double, _ b: Double) -> Double { max(a + b, 1.5 * a + 0.5 * b) }
        let scale = min(max(1, canvas.width - 32) / bound(a.width, b.width),
                        max(1, canvas.height - 32) / bound(a.height, b.height))
        local = CGSize(width: a.width * scale, height: a.height * scale)
        other = CGSize(width: b.width * scale, height: b.height * scale)
    }

    func delta(_ side: String, _ shift: Double) -> CGSize {
        switch side {
        case "left", "right":
            return CGSize(width: side == "left" ? -gapX : gapX, height: local.height * shift / 100)
        default:
            return CGSize(width: local.width * shift / 100, height: side == "top" ? -gapY : gapY)
        }
    }

    func origin(_ delta: CGSize) -> CGSize {
        func center(_ a: Double, _ b: Double, _ d: Double) -> Double {
            -(min(-a/2, d-b/2) + max(a/2, d+b/2)) / 2
        }
        return CGSize(width: center(local.width, other.width, delta.width),
                      height: center(local.height, other.height, delta.height))
    }

    func snap(_ drop: CGSize, from current: String) -> (String, Double) {
        // Project onto each allowed segment. At a corner, keep the current
        // side unless another edge is closer by more than four points.
        func candidate(_ side: String) -> (Double, Double) {
            let vertical = side == "left" || side == "right"
            let shift = min(100, max(-100, 100 * (vertical ? drop.height / local.height : drop.width / local.width)))
            let near = delta(side, shift)
            return (hypot(drop.width - near.width, drop.height - near.height), shift.rounded())
        }
        var best = current
        var (distance, offset) = candidate(best)
        distance -= 4
        for side in ["left", "top", "right", "bottom"] where side != current {
            let (d, v) = candidate(side)
            if d < distance { best = side; distance = d; offset = v }
        }
        return (best, abs(offset) <= 3 ? 0 : offset)
    }
}

/// Both facing edges in source-edge units. Tile spacing is purely cosmetic.
struct EdgePreview {
    let start, length, lo, hi, usableLo, usableHi, point: Double
    var valid: Bool { hi - lo + 1e-12 >= 0.25 * min(1, length) }
    var lands: Bool { valid && point >= usableLo - 1e-12 && point <= usableHi + 1e-12 }

    init(_ layout: LayoutPreview, _ route: ScreenRoute) {
        let vertical = ["left", "right"].contains(route.side)
        length = vertical ? layout.other.height / layout.local.height : layout.other.width / layout.local.width
        start = (1 - length) / 2 + Double(route.offset) / 100
        lo = max(0, start)
        hi = min(1, start + length)
        let margin = (hi - lo) * Double(route.dead) / 100
        usableLo = lo + margin
        usableHi = hi - margin
        point = Double(route.position) / 100
    }

    var hint: String {
        guard valid else { return "重叠不足短边的 25%，请减小偏移或居中" }
        let range = String(format: "预计可交接 %.1f%%–%.1f%%", usableLo * 100, usableHi * 100)
        return lands ? range : range + " · 试算点在范围外"
    }
}
