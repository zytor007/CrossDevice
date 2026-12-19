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
                self.problem = L("ui.notifications_disabled_enable_them_for_crossdevice")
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
        content.title = L("ui.crossdevice_received_a_file")
        content.body = L("ui.verified_and_saved_open_the_inbox")
        let request = UNNotificationRequest(identifier: "inbox", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
    @Published var page: Page = .home
    @Published var sheet: Flow?
    @Published private(set) var afterPairing: Flow?
    @Published var draft: [SendItem] = []
    @Published var joining = false
    private var selectedPairAddress = ""
    @Published private(set) var languageChoice = "system"

    func changeLanguage(_ value: String) {
        do {
            try L10n.save(value, profile: profile)
            languageChoice = L10n.choice
        } catch { problem = L("language.write_failed") }
    }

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
        L10n.load(profile)
        languageChoice = L10n.choice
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
            problem = L("ui.cannot_read_workspace_data_check_workspace")
        }
    }
    private func editStore(_ change: (inout DeskStorage) -> Void) {
        // Read under the same lock as the atomic replacement. Separate windows
        // sharing a profile can complete transfers and revoke peers concurrently.
        let lock = Darwin.open(profile.appendingPathComponent(".workspace.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { problem = L("ui.cannot_write_to_the_profile_folder"); return }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { problem = L("ui.cannot_lock_workspace_data"); return }
        do {
            var latest = try readStore()
            change(&latest)
            try JSONEncoder().encode(latest).write(to: metadata, options: .atomic)
            store = latest
        } catch { problem = L("ui.cannot_save_workspace_data", "\(error.localizedDescription)") }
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
            } catch { problem = L("ui.session_ended_reconnect"); return }
        }
        editStore { $0.devices[peer, default: DeviceInfo()].route = route }
    }

    func screensChanged() {
        if let run = runs[.note], run.active, !run.localScreens.isEmpty, run.localScreens != ScreenSample.current() {
            stop(.note)
            problem = L("ui.displays_changed_reconnect_to_the_note")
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
            problem = L("ui.choose_a_profile_containing_identity_json")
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
                            self.problem = L("ui.end_active_sessions_before_switching_profiles")
                            return
                        }
                        self.nearby.stop()
                        self.profile = candidate
                        L10n.load(candidate)
                        self.languageChoice = L10n.choice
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
                    self.problem = (candidate == nil ? "" : L("ui.profile_unchanged")) + errorAdvice(reason, action: nil)
                }
                if self.refreshAgain { self.refreshAgain = false; self.refresh() }
            }
        } catch {
            refreshing = false
            problem = L("ui.cannot_start_cd_peer", "\(error.localizedDescription)")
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
                    self.record(Activity(kind: .pairing, title: L("ui.device_removed"), detail: peerName)) { latest in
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
        guard !identity.isEmpty else { return L("ui.device_identity_unavailable_refresh_the_workspace") }
        guard !shuttingDown, runs[flow]?.active != true else { return L("ui.already_running") }
        guard let endpoint = Endpoint(address), action.listening || endpoint.isDestination else {
            return L("ui.enter_a_valid_ip_address_and", "\(flow.port)")
        }
        if [.send, .noteHost, .noteJoin].contains(action), !peers.contains(peer) || forgetting == peer {
            return L("ui.choose_a_paired_device")
        }
        let addr = endpoint.string
        var run = DeskRun(action: action, endpoint: addr, peer: peer, path: path)
        run.attachments = attachments
        run.title = action.listening ? L("ui.starting") : L("ui.connecting_2")
        run.detail = action.listening ? "" : addr
        var args: [String]
        switch action {
        case .pairHost: args = ["pair-listen", addr]
        case .pairJoin: args = ["pair", addr]
        case .inbox:
            guard let path else { return L("ui.choose_an_inbox_folder") }
            if path.resolvingSymlinksInPath().path == profile.resolvingSymlinksInPath().path {
                return L("ui.choose_an_inbox_outside_the_device")
            }
            args = ["serve", addr, path.path]
        case .send:
            run.items = files.isEmpty ? (path.map { [SendItem($0)] } ?? []) : files.unsaved
            guard !run.items.isEmpty else { return L("ui.choose_files_to_send_2") }
            for item in run.items {
                if let advice = item.validation { return "「\(item.name)」\(advice)" }
            }
            editStore { $0.devices[peer, default: DeviceInfo()].remember(run.items) }
            draft = []
            sendNext(run)
            return nil
        case .noteHost:
            guard let path else { return L("ui.choose_or_create_a_utf_text") }
            if path.deletingLastPathComponent().resolvingSymlinksInPath().path == profile.resolvingSymlinksInPath().path {
                return L("ui.save_the_note_outside_the_device")
            }
            if FileManager.default.fileExists(atPath: path.path) {
                guard (try? path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      FileManager.default.isWritableFile(atPath: path.path),
                      let handle = try? FileHandle(forReadingFrom: path) else { return L("ui.choose_a_readable_writable_text_file") }
                defer { try? handle.close() }
                guard let data = try? handle.read(upToCount: 8192) ?? Data(),
                      !data.contains(0), (0...min(3, data.count)).contains(where: { count in
                          String(data: data.dropLast(count), encoding: .utf8) != nil && (count == 0 || data.count == 8192)
                      }) else { return L("ui.notes_require_utf_plain_text_check") }
            }
            args = ["control-listen", addr, peer, "--editor", path.path] + (attachments ? ["--inbox", inboxURL.path] : [])
        case .noteJoin: args = ["control", addr, peer, "--pad"]
        }
        if flow == .note && exchangeScreens {
            run.localScreens = ScreenSample.current()
            guard !run.localScreens.isEmpty, let data = try? JSONEncoder().encode(run.localScreens) else {
                return L("ui.cannot_read_displays_turn_off_layout")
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
        run.title = L("ui.checking_file")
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
            run.title = L("ui.waiting_for_both_confirmations")
            runs[.pair] = run
        } catch { problem = L("ui.pairing_window_closed_pair_again") }
    }
    func stop(_ flow: Flow, pause: Bool = false) {
        guard var run = runs[flow], run.active, !run.stopping,
              !run.receipt || (flow == .send && run.index + 1 < run.items.count) else { return }
        run.paused = pause && flow == .send
        run.stopping = true
        run.title = L("ui.ending")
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
        if flow == .note, ["input", "state", "local_expiry"].contains(event.event) {
            guard !run.stopping else { return }
            if event.event == "local_expiry" {
                stop(.note)
                runs[flow]?.mapping = nil
                runs[flow]?.remoteScreens = []
                runs[flow]?.phase = nil
                problem = L("control.expired")
                return
            }
        }
        run.sendRate = event.event == "progress" ? event.rate : nil
        if let rate = event.rate, rate > 0, let eta = event.eta, eta > 0 {
            run.speed = L("ui.s_about_s_left", "\(byteLabel(rate))", "\(eta)")
        } else { run.speed = "" }
        switch event.event {
        case "listening":
            refreshAddresses()
            run.address = event.address
            if run.action == .pairHost { nearby.set("pair", event.address) }
            if run.action == .inbox { nearby.set("files", event.address) }
            run.title = flow == .pair ? L("ui.waiting_for_pairing") : (flow == .inbox ? L("ui.inbox_on") : L("ui.waiting_for_peer"))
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
            run.title = L("ui.check_pairing_code")
            run.detail = run.candidateName
            if sheet == nil { sheet = .pair }
        case "paired":
            guard let peer = event.fingerprint, peer == run.peer else { return }
            run.receipt = true
            run.code = nil
            run.title = L("ui.paired_4")
            run.detail = run.candidateName.isEmpty ? briefID(peer) : run.candidateName
            record(Activity(kind: .pairing, title: L("ui.trusted_devices"), detail: run.detail)) { latest in
                var info = latest.devices[peer] ?? DeviceInfo()
                info.name = run.candidateName
                info.host = run.action == .pairJoin ? Endpoint(run.endpoint)!.host : run.candidateHost
                latest.devices[peer] = info
                latest.selectedPeer = peer
            }
            refresh()
        case "preparing" where flow == .send && !run.stopping && !run.receipt:
            let local = event.phase == "scanning" || event.phase == "hashing" || event.phase == "verifying"
            run.title = ["scanning": L("ui.checking_file"), "hashing": L("ui.verifying_source"),
                         "connecting": L("ui.connecting_2"), "negotiating": L("ui.waiting_for_inbox"),
                         "verifying": L("ui.verifying_checkpoint")][event.phase ?? ""] ?? L("ui.preparing")
            if let total = event.total, total > 0, let count = event.bytes {
                run.title += " · \(count * 100 / total)%"
            }
            run.detail = run.current?.name ?? ""
            if event.delayed == true {
                run.detail = local ? L("ui.slow_read_check_the_source_drive")
                    : L("ui.still_waiting_check_the_network_and")
            }
        case "waiting" where flow == .send && !run.stopping && !run.receipt:
            run.title = event.bytes == event.total ? L("ui.still_waiting_for_save_receipt") : L("ui.no_progress_update")
            run.detail = event.bytes == event.total
                ? L("ui.verification_may_be_underway_check_the")
                : L("ui.check_the_network_and_peer_s")
        case "progress" where !run.stopping:
            run.detail = run.current?.name ?? ""
            run.bytes = event.bytes
            run.total = event.total
            if let size = event.total, run.current != nil { run.items[run.index].size = size }
            run.title = event.bytes == event.total ? L("ui.waiting_for_save_receipt_2") : L("ui.sending_files")
        case "receiving":
            guard flow == .inbox, let path = event.path else { return }
            run.bytes = event.bytes
            run.total = event.total
            run.title = event.bytes == event.total ? L("ui.verifying_file") : L("ui.receiving_file")
            run.detail = "\(URL(fileURLWithPath: path).lastPathComponent) · \(label(event.fingerprint ?? ""))"
        case "reconfirmed" where flow == .inbox:
            run.title = L("ui.inbox_on")
            run.detail = L("ui.receipt_confirmed_again_no_new_file")
        case "received", "sent":
            guard let path = event.path, let count = event.bytes else { return }
            let file = URL(fileURLWithPath: path)
            let sent = event.event == "sent"
            let sender = event.fingerprint ?? run.peer
            let device = label(sender)
            let title = sent ? (event.reconfirmed == true ? L("ui.previous_save_confirmed") : L("ui.saved_by_receiver_2")) : L("ui.file_received")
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
                run.title = L("ui.inbox_on")
                run.detail = L("ui.last_received") + run.detail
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
            run.title = ["local": L("ui.note_connected"), "pending": L("ui.waiting_for_handoff_approval"), "remote": L("ui.remote_input_enabled"),
                         "returning": L("ui.returning_control"), "suspended": L("ui.note_paused")][event.phase ?? ""] ?? L("ui.note_session")
            run.detail = label(run.peer)
            if run.action == .noteJoin, store.devices[run.peer]?.noteAddress != run.endpoint {
                editStore { $0.devices[run.peer, default: DeviceInfo()].noteAddress = run.endpoint }
            }
        case "error", "file_error":
            let raw = event.message ?? ""
            if (flow == .inbox && run.address != nil && !run.stopping) || event.event == "file_error" {
                if flow == .inbox {
                    run.title = L("ui.inbox_on")
                    run.bytes = nil
                    run.total = nil
                }
                run.detail = errorAdvice(raw, action: run.action)
                record(Activity(kind: .file, title: L("ui.transfer_failed"), detail: run.detail, outcome: .failed))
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
            let advice = run.paused ? L("ui.paused_the_source_and_received_data") : cancelled ? L("ui.stopped_check_the_peer_s_inbox") : errorAdvice(run.diagnostic, action: .send)
            run.items[i].status = cancelled ? .cancelled : .failed
            run.items[i].message = advice
            let title = run.paused ? L("ui.sending_paused") : cancelled ? L("ui.sending_cancelled") : L("ui.send_failed")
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
            run.title = saved == count ? L("ui.all_files_saved_by_peer") : (run.stopping ? L("ui.sending_stopped") : saved == 0 ? L("ui.could_not_send_files") : L("ui.some_files_were_not_saved"))
            run.detail = L("ui.saved", "\(label(run.peer))", "\(saved)", "\(count)")
        } else if !run.receipt {
            run.title = run.stopping ? L("ui.sending_cancelled") : L("ui.could_not_send_files")
        }
        if run.stopping && !run.paused && !shuttingDown {
            editStore { $0.devices[run.peer]?.pending = nil }
        }
        if run.paused && saved < count {
            run.title = L("ui.paused_saved", "\(saved)", "\(count)")
            run.detail = L("ui.resume_checks_the_device_and_files")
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
            run.title = normalEnd ? (flow == .inbox ? L("ui.inbox_off_2") : L("ui.note_session_ended")) : L("ui.cancelled_2")
            run.detail = run.path?.lastPathComponent ?? (run.peer.isEmpty ? "" : label(run.peer))
            if flow == .inbox, normalEnd { run.detail = L("ui.received_files", "\(run.receivedCount)", "\(byteLabel(run.receivedBytes))") }
            record(Activity(kind: kind(flow), title: normalEnd ? run.title : L("ui.cancelled_3", "\(flow.label)"),
                            detail: run.detail, outcome: normalEnd ? .done : .cancelled,
                            path: normalEnd ? run.path?.path : nil, peerID: run.peer.isEmpty ? nil : run.peer))
        } else {
            run.status = .failed
            run.title = L("ui.incomplete_2", "\(flow.label)")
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
