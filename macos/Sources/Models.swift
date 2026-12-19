import Foundation

enum Page: String, CaseIterable, Identifiable {
    case home = "工作台", devices = "配对设备", activity = "活动记录", clipboard = "剪贴板", settings = "本机资料"
    var label: String {
        switch self {
        case .home: return L("ui.workspace")
        case .devices: return L("ui.devices")
        case .activity: return L("ui.activity")
        case .clipboard: return L("ui.clipboard")
        case .settings: return L("ui.this_device")
        }
    }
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
    var label: String {
        switch self {
        case .pair: return L("ui.devices")
        case .send: return L("ui.send_files_2")
        case .inbox: return L("ui.local_inbox")
        case .note: return L("ui.shared_note")
        }
    }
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
            return L("ui.cannot_read_file_remove_it_and")
        }
        guard size <= 4 * 1024 * 1024 * 1024 else { return L("ui.each_file_must_be_gib_or") }
        guard !name.isEmpty, name.utf8.count <= 255, !name.hasSuffix(" "), !name.hasSuffix("."),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)) == nil,
              name.range(of: #"(?i)^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[1-9¹²³]|LPT[1-9¹²³])\s*(\.|$)"#,
                         options: .regularExpression) == nil else { return L("ui.use_a_valid_file_name_of") }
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
    var title = L("ui.starting")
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
    var label: String {
        switch self {
        case .pairing: return L("ui.devices_4")
        case .file: return L("ui.files")
        case .note: return L("ui.notes")
        }
    }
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
        case .done: return L("ui.completed")
        case .failed: return L("ui.incomplete")
        case .cancelled: return L("ui.cancelled")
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
    let unit = value < 1 << 20 ? 10 : value < 1 << 30 ? 20 : 30
    let size = Double(value) / Double(1 << unit)
    let suffix = unit == 10 ? "KiB" : unit == 20 ? "MiB" : "GiB"
    return size.formatted(.number.locale(L10n.locale).precision(.fractionLength(0...1))) + " " + suffix
}
func errorAdvice(_ raw: String, action: Action?) -> String {
    let message = raw.lowercased()
    if message.contains("missing saved receipt") { return L("ui.no_receipt_check_the_inbox_then") }
    if message.contains("previously saved file moved or removed") { return L("ui.previously_saved_file_moved_or_removed") }
    if message.contains("insufficient disk space") || message.contains("no space left") {
        return action == .inbox || message.contains("no space left")
            ? L("ui.free_space_for_the_checkpoint_and")
            : L("ui.free_space_for_the_checkpoint_and_2")
    }
    if message.contains("source changed") { return L("ui.source_changed_resume_blocked_check_the") }
    if message.contains("checksum") { return L("ui.checksum_mismatch_nothing_saved_clear_the") }
    if message.contains("already exists") { return L("ui.a_file_with_this_name_already") }
    if message.contains("address already in use") { return L("ui.port_in_use_choose_another_port") }
    if action == .send && (message.contains("connection lost") || message.contains("timed out") || message.contains("elapsed")) {
        return L("ui.connection_interrupted_check_the_inbox_before")
    }
    if message.contains("timed out") || message.contains("elapsed") {
        return action?.flow == .pair ? L("ui.pairing_timed_out_restart_on_both") :
            L("ui.connection_timed_out_check_the_network")
    }
    if message.contains("permission") || message.contains("not permitted") { return L("ui.cannot_access_this_file_or_folder") }
    if message.contains("denied") || message.contains("revoked") || message.contains("pair this peer") || message.contains("unexpected input peer") {
        return action?.flow == .pair ? L("ui.pairing_needs_both_confirmations_reconnect_and") :
            L("ui.peer_did_not_authorize_this_connection")
    }
    if message.contains("4 gib") { return L("ui.maximum_size_is_gib_choose_a") }
    if message.contains("invalid file name") { return L("ui.unsupported_file_name_rename_and_retry") }
    if message.contains("file shrank") || message.contains("file grew") { return L("ui.file_size_changed_during_transfer_finish") }
    if message.contains("checksum") || message.contains("incomplete file") { return L("ui.file_verification_failed_nothing_saved_send") }
    if message.contains("space left") { return L("ui.not_enough_disk_space_free_space") }
    if message.contains("could not receive") { return L("ui.peer_could_not_save_the_file") }
    if message.contains("connection") || message.contains("refused") || message.contains("unreachable") || message.contains("closed") {
        return L("ui.disconnected_check_the_other_device_network")
    }
    if message.contains("no such file") { return L("ui.file_or_folder_missing_choose_again") }
    if message.contains("identity") { return L("ui.cannot_verify_device_identity_check_the") }
    if message.contains("separate from") { return L("ui.choose_an_inbox_outside_the_device") }
    if message.contains("lock note") { return L("ui.note_already_open_end_the_other") }
    if message.contains("utf-8") { return L("ui.choose_a_utf_plain_text_file") }
    return L("ui.could_not_finish_check_the_device")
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
        guard valid else { return L("ui.overlap_below_of_shorter_edge_reduce_2") }
        let range = String(format: L("ui.preview_f_f"), usableLo * 100, usableHi * 100)
        return lands ? range : range + L("ui.point_outside_range")
    }
}
