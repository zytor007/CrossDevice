import AppKit
import Combine
import Darwin
import Foundation
import UserNotifications

extension ScreenSample {
    static func current() -> [ScreenSample] {
        NSScreen.screens.compactMap { screen in
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = n.uint32Value
            let rect = CGDisplayBounds(id)
            let mode = CGDisplayCopyDisplayMode(id)
            let mm = CGDisplayScreenSize(id)
            let known = mm.width > 10 && mm.height > 10
            let rotation = Int(CGDisplayRotation(id)) % 360
            let swap = rotation == 90 || rotation == 270
            return ScreenSample(x: Int(rect.minX), y: Int(rect.minY), width: Int(screen.frame.width),
                height: Int(screen.frame.height), pixels_w: mode?.pixelWidth ?? CGDisplayPixelsWide(id),
                pixels_h: mode?.pixelHeight ?? CGDisplayPixelsHigh(id), scale: screen.backingScaleFactor,
                mm_w: known ? (swap ? mm.height : mm.width) : nil, mm_h: known ? (swap ? mm.width : mm.height) : nil,
                rotation: rotation)
        }
    }
}

final class Workspace: ObservableObject {
    let nearby = Nearby()
    @Published var menuEnabled = false
    @Published var notifyInbox = false
    private var noticeRequest = UUID()

    func setInboxNotices(_ enabled: Bool) {
        noticeRequest = UUID()
        let token = noticeRequest
        notifyInbox = enabled
        guard enabled else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { [weak self] granted, _ in
            DispatchQueue.main.async {
                guard let self, self.noticeRequest == token, !granted else { return }
                self.notifyInbox = false
                self.problem = "系统未允许通知。可在系统设置中为 CrossDevice 开启通知。"
            }
        }
    }

    func background() {
        stopClipboard()
        stop(.note)
        stop(.pair)
        sheet = nil
    }
    private func receivedNotice() {
        guard notifyInbox else { return }
        let content = UNMutableNotificationContent()
        content.title = "CrossDevice 已收到文件"
        content.body = "文件已校验并保存。打开收件目录查看。"
        let request = UNNotificationRequest(identifier: "inbox", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
    @Published var page: Page = .home
    @Published var sheet: Flow?
    @Published private(set) var afterPairing: Flow?
    @Published var draft: [SendItem] = []
    @Published var joining = false
    private var selectedPairAddress = ""
    @Published private(set) var profile: URL
    @Published private(set) var name: String
    @Published private(set) var identity = ""
    @Published private(set) var peers: [String] = []
    @Published private(set) var store = DeskStorage()
    @Published private(set) var runs: [Flow: DeskRun] = [:]
    @Published private(set) var addresses = LocalNetwork.addresses()
    @Published private(set) var refreshing = false
    @Published private(set) var forgetting: String?
    @Published var problem: String?

    let executable: URL
    @Published var clipboard: PeerProcess?
    @Published var clipboardStatus = ""
    var clipboardPeer = ""
    var clipboardWatch: ClipboardWatch?
    var clipboardCancelled = false
    var clipboardDigest = ""
    var clipboardUntil = Date.distantPast
    private let initialName: String
    private var processes: [Flow: PeerProcess] = [:]
    private var reader: PeerProcess?
    private var revoker: PeerProcess?
    private var addressWatch: AnyCancellable?
    private var refreshAgain = false
    private var shuttingDown = false

    init(profile: URL, name: String, executable: URL) {
        self.profile = profile.standardizedFileURL
        self.executable = executable
        self.name = name
        initialName = name
        loadMetadata()
        refresh()
        // IP changes can leave the default path and reachability unchanged.
        addressWatch = Timer.publish(every: 5, tolerance: 1, on: .main, in: .common)
            .autoconnect().sink { [weak self] _ in self?.refreshAddresses() }
    }

    func refreshAddresses(_ current: [String] = LocalNetwork.addresses()) {
        guard !shuttingDown, current != addresses else { return }
        addresses = current
    }

    var selected: String? {
        if let id = store.selectedPeer, peers.contains(id) { return id }
        return peers.first
    }
    var busy: Bool { clipboard != nil || runs.values.contains(where: \.active) }
    var inboxURL: URL {
        if let path = store.inboxPath { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CrossDevice", isDirectory: true)
    }
    func label(_ id: String) -> String {
        if let alias = store.devices[id]?.alias, !alias.isEmpty { return alias }
        guard let value = store.devices[id]?.name, !value.isEmpty else { return briefID(id) }
        return value
    }
    func rename(_ id: String, to name: String) {
        guard peers.contains(id) else { return }
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        editStore { $0.devices[id, default: DeviceInfo()].alias = clean.isEmpty ? nil : clean }
    }
    func removeActivities(_ ids: Set<UUID>) {
        editStore { $0.activities.removeAll { ids.contains($0.id) } }
    }
    func openSend(_ files: [URL]) {
        guard !files.isEmpty, !sending else { return }
        draft.appendFiles(files)
        open(.send)
    }
    var sending: Bool { runs[.send]?.active == true }
    func restoreQueue(_ peer: String) {
        guard peers.contains(peer), !sending, draft.isEmpty,
              let files = store.devices[peer]?.pending else { return }
        draft = files.map { SendItem(URL(fileURLWithPath: $0.path), as: $0.name) }
    }
    func forgetQueue(_ peer: String) {
        guard !sending else { return }
        editStore { $0.devices[peer]?.pending = nil }
    }
    func resend(_ entry: Activity) {
        guard !sending, let peer = entry.peerID, peers.contains(peer),
              let path = entry.path, let name = entry.sentName else { return }
        select(peer)
        draft = [SendItem(URL(fileURLWithPath: path), as: name)]
        open(.send)
    }
    func select(_ id: String) {
        guard peers.contains(id), store.selectedPeer != id else { return }
        editStore { $0.selectedPeer = id }
    }
    func suggested(_ flow: Flow, peer: String) -> String {
        if flow == .pair { return selectedPairAddress }
        if flow == .send, let address = Nearby.suggestedInbox(for: peer, previous: store.devices[peer]?.fileAddress, in: nearby.devices) { return address }
        guard let info = store.devices[peer] else { return "" }
        if flow == .note, let address = info.noteAddress { return address }
        return info.host.isEmpty ? "" : "\(info.host):\(flow.port)"
    }
    func shareAddresses(_ run: DeskRun) -> [String] {
        guard let raw = run.address, let endpoint = Endpoint(raw) else { return [] }
        if endpoint.host != "0.0.0.0" { return [raw] }
        return addresses.map { "\($0):\(endpoint.port)" }
    }
    private var metadata: URL { profile.appendingPathComponent("workspace.json") }
    private func readStore() throws -> DeskStorage {
        do { return try JSONDecoder().decode(DeskStorage.self, from: Data(contentsOf: metadata)) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return DeskStorage()
        }
    }
    private func loadMetadata() {
        do { store = try readStore() }
        catch {
            store = DeskStorage()
            problem = "无法读取工作台记录。可在「本机资料」中打开目录检查 workspace.json。"
        }
    }
    private func editStore(_ change: (inout DeskStorage) -> Void) {
        // Read under the same lock as the atomic replacement. Separate windows
        // sharing a profile can complete transfers and revoke peers concurrently.
        let lock = Darwin.open(profile.appendingPathComponent(".workspace.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { problem = "无法写入资料目录。"; return }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { problem = "无法锁定工作台记录。"; return }
        do {
            var latest = try readStore()
            change(&latest)
            try JSONEncoder().encode(latest).write(to: metadata, options: .atomic)
            store = latest
        } catch { problem = "工作台记录未能保存。\(error.localizedDescription)" }
    }
    private func record(_ entry: Activity, updating: (inout DeskStorage) -> Void = { _ in }) {
        editStore { latest in
            updating(&latest)
            latest.activities.insert(entry, at: 0)
            latest.activities = Array(latest.activities.prefix(100))
        }
    }

    func applyRoute(_ peer: String, _ route: ScreenRoute) {
        guard peers.contains(peer) else { return }
        if !route.revision.isEmpty {
            guard let run = runs[.note], run.active, !run.stopping, run.phase == "local",
                run.peer == peer, run.revision == route.revision, let process = processes[.note] else { return }
            guard run.localScreens == ScreenSample.current() else { screensChanged(); return }
            do {
                var command = route
                command.request = run.mapRequest + 1
                let data = try JSONEncoder().encode(command)
                try process.answer("map " + String(decoding: data, as: UTF8.self))
                runs[.note]?.mapRequest = run.mapRequest + 1
                runs[.note]?.mappingPending = true
                runs[.note]?.mapping = nil
            } catch { problem = "会话已结束，请重新连接。"; return }
        }
        editStore { $0.devices[peer, default: DeviceInfo()].route = route }
    }

    func screensChanged() {
        if let run = runs[.note], run.active, !run.localScreens.isEmpty, run.localScreens != ScreenSample.current() {
            stop(.note)
            problem = "显示器布局已变化，请重新连接便笺并确认布局。"
        }
    }

    func disableRoute(_ peer: String) {
        guard let run = runs[.note], run.active, !run.stopping, run.peer == peer,
              run.mappingPending || run.mapping?.valid == true else { return }
        let request = run.mapRequest + 1
        runs[.note]?.mapRequest = request
        runs[.note]?.mappingPending = false
        runs[.note]?.mapping = nil
        do { try processes[.note]?.answer("unmap \(request)") }
        catch { stop(.note) }
    }
    func enableNearby(_ enabled: Bool) {
        editStore { $0.discovery = enabled }
        if enabled { nearby.start(executable: executable, profile: profile, name: name) }
        else { nearby.stop() }
    }

    func switchProfile(_ url: URL, onSuccess: @escaping () -> Void = {}) {
        guard !busy, !refreshing, forgetting == nil else { return }
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("identity.json").path) else {
            problem = "请选择包含 identity.json 的设备资料目录。"
            return
        }
        refresh(candidate: url.standardizedFileURL, onSuccess: onSuccess)
    }
    func refresh(candidate: URL? = nil, onSuccess: @escaping () -> Void = {}) {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        refreshAddresses()
        var found: [String] = []
        var reason = ""
        var fingerprint = ""
        var deviceName = initialName
        do {
            reader = try PeerProcess(executable: executable, arguments: [(candidate ?? profile).path, initialName, "peers"]) {
                event in
                switch event.event {
                case "identity":
                    fingerprint = event.fingerprint ?? ""
                    if let name = event.name { deviceName = name }
                case "peer": if let id = event.fingerprint { found.append(id) }
                case "error": reason = event.message ?? ""
                default: break
                }
            } finished: { [weak self] code in
                guard let self else { return }
                self.reader = nil
                self.refreshing = false
                if code == 0 && !fingerprint.isEmpty {
                    if let candidate {
                        guard !self.busy, self.forgetting == nil, self.sheet == nil else {
                            self.problem = "正在协作，未切换设备资料。请结束操作后重试。"
                            return
                        }
                        self.nearby.stop()
                        self.profile = candidate
                        self.runs = [:]
                        self.draft = []
                        self.afterPairing = nil
                        self.problem = nil
                        onSuccess()
                    }
                    self.name = deviceName
                    self.identity = fingerprint
                    self.loadMetadata()
                    if self.store.discovery == true && !self.shuttingDown {
                        self.nearby.start(executable: self.executable, profile: self.profile, name: deviceName)
                    } else { self.nearby.stop() }
                    self.peers = found.sorted { self.label($0).localizedStandardCompare(self.label($1)) == .orderedAscending }
                } else {
                    if candidate == nil { self.identity = ""; self.peers = [] }
                    self.problem = (candidate == nil ? "" : "未切换资料。") + errorAdvice(reason, action: nil)
                }
                if self.refreshAgain { self.refreshAgain = false; self.refresh() }
            }
        } catch {
            refreshing = false
            problem = "无法启动 cd-peer。\(error.localizedDescription)"
        }
    }
    func forget(_ peer: String) {
        guard peers.contains(peer), forgetting == nil else { return }
        let peerName = label(peer)
        if clipboardPeer == peer { stopClipboard() }
        forgetting = peer
        var reason = ""
        do {
            revoker = try PeerProcess(executable: executable, arguments: [profile.path, name, "forget", peer]) { event in
                if event.event == "error" { reason = event.message ?? "" }
            } finished: { [weak self] code in
                guard let self else { return }
                self.forgetting = nil
                self.revoker = nil
                if code == 0 {
                    for flow in [Flow.send, .note] where self.runs[flow]?.peer == peer { self.stop(flow) }
                    self.peers.removeAll { $0 == peer }
                    self.record(Activity(kind: .pairing, title: "已移除设备", detail: peerName)) { latest in
                        latest.devices.removeValue(forKey: peer)
                        if latest.selectedPeer == peer { latest.selectedPeer = nil }
                    }
                } else { self.problem = errorAdvice(reason, action: nil) }
                self.refresh()
            }
        } catch { forgetting = nil; problem = error.localizedDescription }
    }

    func open(_ flow: Flow, then next: Flow? = nil, join: Bool = false, pairAddress: String = "") {
        selectedPairAddress = pairAddress
        if flow == .pair && (runs[.pair]?.active != true || next != nil) { afterPairing = next }
        joining = join
        if runs[flow]?.active != true { runs.removeValue(forKey: flow) }
        sheet = flow
    }
    func reset(_ flow: Flow) {
        if runs[flow]?.active != true { runs.removeValue(forKey: flow) }
    }
    /// Returns a validation message before launching any process.
    @discardableResult
    func start(_ action: Action, address: String, peer: String = "", path: URL? = nil,
               attachments: Bool = false, exchangeScreens: Bool = false, files: [SendItem] = []) -> String? {
        let flow = action.flow
        guard !identity.isEmpty else { return "本机身份尚未就绪，请返回工作台刷新。" }
        guard !shuttingDown, runs[flow]?.active != true else { return "此操作正在进行。" }
        guard let endpoint = Endpoint(address), action.listening || endpoint.isDestination else {
            return "请输入有效的 IP 地址和端口，如 192.168.1.12:\(flow.port)。"
        }
        if [.send, .noteHost, .noteJoin].contains(action), !peers.contains(peer) || forgetting == peer {
            return "请先选择一台已配对设备。"
        }
        let addr = endpoint.string
        var run = DeskRun(action: action, endpoint: addr, peer: peer, path: path)
        run.attachments = attachments
        run.title = action.listening ? "正在启动" : "正在连接对方"
        run.detail = action.listening ? "" : addr
        var args: [String]
        switch action {
        case .pairHost: args = ["pair-listen", addr]
        case .pairJoin: args = ["pair", addr]
        case .inbox:
            guard let path else { return "请选择接收文件的目录。" }
            if path.resolvingSymlinksInPath().path == profile.resolvingSymlinksInPath().path {
                return "请选择独立于设备资料目录的收件箱。"
            }
            args = ["serve", addr, path.path]
        case .send:
            run.items = files.isEmpty ? (path.map { [SendItem($0)] } ?? []) : files.unsaved
            guard !run.items.isEmpty else { return "请选择要发送的文件。" }
            for item in run.items {
                if let advice = item.validation { return "「\(item.name)」\(advice)" }
            }
            editStore { $0.devices[peer, default: DeviceInfo()].remember(run.items) }
            draft = []
            sendNext(run)
            return nil
        case .noteHost:
            guard let path else { return "请选择或新建一份 UTF-8 文本便笺。" }
            if path.deletingLastPathComponent().resolvingSymlinksInPath().path == profile.resolvingSymlinksInPath().path {
                return "请将便笺保存在设备资料目录以外的位置。"
            }
            if FileManager.default.fileExists(atPath: path.path) {
                guard (try? path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      FileManager.default.isWritableFile(atPath: path.path),
                      let handle = try? FileHandle(forReadingFrom: path) else { return "请选择可读写的纯文本文件。" }
                defer { try? handle.close() }
                guard let data = try? handle.read(upToCount: 8192) ?? Data(),
                      !data.contains(0), (0...min(3, data.count)).contains(where: { count in
                          String(data: data.dropLast(count), encoding: .utf8) != nil && (count == 0 || data.count == 8192)
                      }) else { return "便笺需要使用 UTF-8 编码的纯文本。请检查文件格式。" }
            }
            args = ["control-listen", addr, peer, "--editor", path.path] + (attachments ? ["--inbox", inboxURL.path] : [])
        case .noteJoin: args = ["control", addr, peer, "--pad"]
        }
        if flow == .note && exchangeScreens {
            run.localScreens = ScreenSample.current()
            guard !run.localScreens.isEmpty, let data = try? JSONEncoder().encode(run.localScreens) else {
                return "无法读取显示器，请取消布局交换后重试。"
            }
            args += ["--screens", String(decoding: data, as: UTF8.self)]
        }
        launch(run, args)
        return nil
    }

    private func sendNext(_ previous: DeskRun) {
        guard let file = previous.current, !shuttingDown else { return }
        var run = previous
        run.path = file.url
        run.items[run.index].status = .working
        run.bytes = nil
        run.speed = ""
        run.sendRate = nil
        run.total = nil
        run.diagnostic = ""
        run.receipt = false
        run.title = "正在检查文件"
        run.detail = file.name
        var args = ["send", run.endpoint, run.peer, file.url.path]
        if file.name != file.url.lastPathComponent { args += ["--as", file.name] }
        launch(run, args)
    }
    private func launch(_ run: DeskRun, _ args: [String]) {
        let flow = run.action.flow
        runs[flow] = run
        let id = run.id
        do {
            processes[flow] = try PeerProcess(executable: executable, arguments: [profile.path, name] + args) {
                [weak self] event in self?.handle(event, flow: flow, id: id)
            } finished: { [weak self] code in self?.finish(flow, id: id, code: code) }
        } catch {
            runs[flow]?.diagnostic = error.localizedDescription
            finish(flow, id: id, code: 1)
        }
    }

    func confirm(_ value: String) {
        guard var run = runs[.pair], run.active, run.code != nil, !run.answered, !run.stopping,
              value.utf8.count == 6, value.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
        do {
            try processes[.pair]?.answer(value)
            run.answered = true
            run.title = "等待双方确认"
            runs[.pair] = run
        } catch { problem = "配对窗口已关闭，请重新配对。" }
    }
    func stop(_ flow: Flow, pause: Bool = false) {
        guard var run = runs[flow], run.active, !run.stopping,
              !run.receipt || (flow == .send && run.index + 1 < run.items.count) else { return }
        run.paused = pause && flow == .send
        run.stopping = true
        run.title = "正在结束"
        runs[flow] = run
        if flow == .pair, run.code != nil, !run.answered {
            do { try processes[flow]?.answer(""); return } catch {}
        }
        if flow == .note, run.phase != nil {
            do { try processes[flow]?.answer("quit"); return } catch {}
        }
        processes[flow]?.stop()
    }
    func shutdown() {
        shuttingDown = true
        addressWatch?.cancel()
        stopClipboard()
        nearby.stop()
        for process in processes.values { process.stop() }
        reader?.stop()
        revoker?.stop()
    }

    private func handle(_ event: PeerEvent, flow: Flow, id: UUID) {
        guard var run = runs[flow], run.id == id else { return }
        run.sendRate = event.event == "progress" ? event.rate : nil
        if let rate = event.rate, rate > 0, let eta = event.eta, eta > 0 {
            run.speed = " · \(byteLabel(rate))/s · 剩余约 \(eta) 秒"
        } else { run.speed = "" }
        switch event.event {
        case "listening":
            refreshAddresses()
            run.address = event.address
            if run.action == .pairHost { nearby.set("pair", event.address) }
            if run.action == .inbox { nearby.set("files", event.address) }
            run.title = flow == .pair ? "等待对方配对" : (flow == .inbox ? "收件箱已开启" : "等待对方加入")
            run.detail = run.path?.lastPathComponent ?? ""
            editStore { latest in
                latest.ports[flow.rawValue] = String(Endpoint(run.endpoint)!.port)
                if flow == .inbox { latest.inboxPath = run.path?.path }
                if flow == .note { latest.notePath = run.path?.path }
            }
        case "compare":
            if run.action == .pairHost { nearby.set("pair", nil) }
            run.code = event.code
            run.peer = event.fingerprint ?? ""
            run.candidateName = event.name ?? ""
            run.candidateHost = Endpoint(event.address ?? "")?.host ?? ""
            run.title = "核对配对码"
            run.detail = run.candidateName
            if sheet == nil { sheet = .pair }
        case "paired":
            guard let peer = event.fingerprint, peer == run.peer else { return }
            run.receipt = true
            run.code = nil
            run.title = "配对成功"
            run.detail = run.candidateName.isEmpty ? briefID(peer) : run.candidateName
            record(Activity(kind: .pairing, title: "已配对设备", detail: run.detail)) { latest in
                var info = latest.devices[peer] ?? DeviceInfo()
                info.name = run.candidateName
                info.host = run.action == .pairJoin ? Endpoint(run.endpoint)!.host : run.candidateHost
                latest.devices[peer] = info
                latest.selectedPeer = peer
            }
            refresh()
        case "preparing" where flow == .send && !run.stopping && !run.receipt:
            let local = event.phase == "scanning" || event.phase == "hashing" || event.phase == "verifying"
            run.title = ["scanning": "正在检查文件", "hashing": "正在校验源文件",
                         "connecting": "正在连接对方", "negotiating": "等待对方确认收件",
                         "verifying": "正在核对续传数据"][event.phase ?? ""] ?? "正在准备发送"
            if let total = event.total, total > 0, let count = event.bytes {
                run.title += " · \(count * 100 / total)%"
            }
            run.detail = run.current?.name ?? ""
            if event.delayed == true {
                run.detail = local ? "读取较慢。请检查源文件所在磁盘，或暂停后再继续。"
                    : "等待超过 5 秒。请检查网络和对方收件箱，或暂停后再继续。"
            }
        case "waiting" where flow == .send && !run.stopping && !run.receipt:
            run.title = event.bytes == event.total ? "仍在等待保存回执" : "发送进度暂未更新"
            run.detail = event.bytes == event.total
                ? "文件可能正在校验。重试前请先核对对方收件箱。"
                : "请检查网络和对方收件箱。可以继续等待，或暂停后再继续。"
        case "progress" where !run.stopping:
            run.detail = run.current?.name ?? ""
            run.bytes = event.bytes
            run.total = event.total
            if let size = event.total, run.current != nil { run.items[run.index].size = size }
            run.title = event.bytes == event.total ? "等待对方确认保存" : "正在发送文件"
        case "receiving":
            guard flow == .inbox, let path = event.path else { return }
            run.bytes = event.bytes
            run.total = event.total
            run.title = event.bytes == event.total ? "正在校验文件" : "正在接收文件"
            run.detail = "\(URL(fileURLWithPath: path).lastPathComponent) · \(label(event.fingerprint ?? ""))"
        case "reconfirmed" where flow == .inbox:
            run.title = "收件箱已开启"
            run.detail = "已补发保存回执，未新增文件"
        case "received", "sent":
            guard let path = event.path, let count = event.bytes else { return }
            let file = URL(fileURLWithPath: path)
            let sent = event.event == "sent"
            let sender = event.fingerprint ?? run.peer
            let device = label(sender)
            let title = sent ? (event.reconfirmed == true ? "已核实上次保存" : "对方已保存文件") : "已收到文件"
            let filename = run.current?.name ?? file.lastPathComponent
            run.detail = "\(filename) · \(byteLabel(count))"
            if flow == .send {
                run.receipt = true
                run.title = title
                run.items[run.index].size = count
                run.items[run.index].status = .success
                if event.reconfirmed == true { run.items[run.index].message = title }
            } else if flow == .inbox {
                run.bytes = nil
                run.total = nil
                run.receivedCount += 1
                receivedNotice()
                run.receivedBytes += count
                run.title = "收件箱已开启"
                run.detail = "最近收到 · " + run.detail
            }
            record(Activity(kind: .file, title: title + " · " + filename,
                            detail: "\(device) · \(byteLabel(count))", path: path,
                            peerID: sender, sentName: flow == .send ? filename : nil, received: !sent)) { latest in
                if flow == .send && peers.contains(run.peer) {
                    latest.devices[run.peer, default: DeviceInfo()].fileAddress = run.endpoint
                    latest.devices[run.peer]?.remember(run.items)
                }
            }
        case "screens" where flow == .note && event.fingerprint == run.peer && !run.stopping:
            run.revision = event.revision ?? ""
            run.remoteScreens = event.screens ?? []
        case "mapped" where flow == .note && event.fingerprint == run.peer && !run.stopping:
            // Request zero is an unsolicited safety reset, e.g. suspension.
            guard (event.request == 0 && event.valid == false) ||
                    (event.request == run.mapRequest && (run.mappingPending || event.valid == false)) else { return }
            run.mappingPending = false
            run.mapping = event
        case "state":
            run.phase = event.phase
            run.title = ["local": "便笺会话已连接", "pending": "等待交接确认", "remote": "对端输入已启用",
                         "returning": "正在归还控制", "suspended": "便笺会话已暂停"][event.phase ?? ""] ?? "便笺会话"
            run.detail = label(run.peer)
            if run.action == .noteJoin, store.devices[run.peer]?.noteAddress != run.endpoint {
                editStore { $0.devices[run.peer, default: DeviceInfo()].noteAddress = run.endpoint }
            }
        case "error", "file_error":
            let raw = event.message ?? ""
            if (flow == .inbox && run.address != nil && !run.stopping) || event.event == "file_error" {
                if flow == .inbox {
                    run.title = "收件箱已开启"
                    run.bytes = nil
                    run.total = nil
                }
                run.detail = errorAdvice(raw, action: run.action)
                record(Activity(kind: .file, title: "文件未能传输", detail: run.detail, outcome: .failed))
            } else { run.diagnostic = raw }
        default: return
        }
        runs[flow] = run
    }

    private func finishSend(_ task: DeskRun) {
        var run = task
        let i = run.index
        let item = run.items[i]
        if !run.receipt {
            let cancelled = run.stopping || shuttingDown
            let advice = run.paused ? "已暂停，继续时会核对源文件和已收内容。" : cancelled ? "已停止发送。若对方已收到文件，请勿重复发送。" : errorAdvice(run.diagnostic, action: .send)
            run.items[i].status = cancelled ? .cancelled : .failed
            run.items[i].message = advice
            let title = run.paused ? "已暂停发送" : cancelled ? "已取消发送" : "发送失败"
            record(Activity(kind: .file, title: title + " · " + item.name,
                            detail: label(run.peer) + " · " + advice, outcome: cancelled ? .cancelled : .failed,
                            path: item.url.path, peerID: run.peer, sentName: item.name))
            run.detail = advice
        }
        // A rejected name is specific to one file. A lost connection or revoked
        // identity would otherwise incur another timeout for every remaining item.
        let rejected = run.diagnostic.contains("already exists") || run.diagnostic.contains("invalid file name") || run.diagnostic.contains("previously saved file moved or removed")
        if !run.stopping, !shuttingDown, (run.receipt || rejected), i + 1 < run.items.count,
           peers.contains(run.peer), forgetting != run.peer {
            run.index += 1
            sendNext(run)
            return
        }
        let saved = run.items.savedCount
        let count = run.items.count
        run.status = saved == count ? .success : (run.stopping ? .cancelled : .failed)
        if count > 1 {
            run.title = saved == count ? "对方已保存全部文件" : (run.stopping ? "已停止发送" : saved == 0 ? "文件未能发送" : "部分文件未保存")
            run.detail = "「\(label(run.peer))」已保存 \(saved) / \(count) 项"
        } else if !run.receipt {
            run.title = run.stopping ? "已取消发送" : "文件未能发送"
        }
        if run.stopping && !run.paused && !shuttingDown {
            editStore { $0.devices[run.peer]?.pending = nil }
        }
        if run.paused && saved < count {
            run.title = "已暂停 · 已保存 \(saved) / \(count)"
            run.detail = "继续时重新验证设备和文件。小于 1 MiB 的文件从头发送。"
            draft = run.items.unsaved
        }
        runs[.send] = run
    }

    private func finish(_ flow: Flow, id: UUID, code: Int32) {
        guard var run = runs[flow], run.id == id else { return }
        run.remoteScreens = []
        run.localScreens = []
        run.revision = ""
        run.mapping = nil
        run.mappingPending = false
        processes.removeValue(forKey: flow)
        if flow == .send { finishSend(run); return }
        if flow == .pair { nearby.set("pair", nil) }
        if flow == .inbox { nearby.set("files", nil) }
        run.code = nil
        if run.receipt {
            run.status = .success
        } else if run.stopping || (code == 0 && flow == .note) {
            let normalEnd = (flow == .inbox && run.address != nil) || (flow == .note && run.phase != nil)
            run.status = normalEnd ? .success : .cancelled
            run.title = normalEnd ? (flow == .inbox ? "收件箱已关闭" : "便笺会话已结束") : "操作已取消"
            run.detail = run.path?.lastPathComponent ?? (run.peer.isEmpty ? "" : label(run.peer))
            if flow == .inbox, normalEnd { run.detail = "已接收 \(run.receivedCount) 个文件 · \(byteLabel(run.receivedBytes))" }
            record(Activity(kind: kind(flow), title: normalEnd ? run.title : "\(flow.rawValue)已取消",
                            detail: run.detail, outcome: normalEnd ? .done : .cancelled,
                            path: normalEnd ? run.path?.path : nil, peerID: run.peer.isEmpty ? nil : run.peer))
        } else {
            run.status = .failed
            run.title = "\(flow.rawValue)未完成"
            run.detail = errorAdvice(run.diagnostic, action: run.action)
            record(Activity(kind: kind(flow), title: run.title, detail: run.detail, outcome: .failed))
        }
        runs[flow] = run
        if flow == .pair || flow == .note { refresh() }
    }
    private func kind(_ flow: Flow) -> ActivityKind {
        switch flow {
        case .pair: return .pairing
        case .send, .inbox: return .file
        case .note: return .note
        }
    }
}
