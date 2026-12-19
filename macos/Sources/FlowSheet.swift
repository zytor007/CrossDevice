import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FlowSheet: View {
    @ObservedObject var desk: Workspace
    let flow: Flow
    @State private var hosting: Bool
    @State private var peer: String
    @ObservedObject private var nearby: Nearby
    @State private var manualRoute: Bool
    @FocusState private var editingAddress: Bool
    @State private var address: String
    @State private var port: String
    @State private var inbox: URL
    @State private var note: URL?
    @State private var attachments = false
    @State private var exchangeScreens = false
    @State private var answer = ""
    @State private var issue = ""
    @State private var portSettings = false
    @State private var advertised = ""
    @FocusState private var codeFocused: Bool

    init(desk: Workspace, flow: Flow) {
        self.desk = desk
        self.nearby = desk.nearby
        self.flow = flow
        let run = desk.runs[flow]
        let id = run?.peer.isEmpty == false ? run!.peer : desk.selected ?? ""
        _peer = State(initialValue: id)
        _manualRoute = State(initialValue: run?.action == .send)
        _address = State(initialValue: run?.action.listening == false ? run!.endpoint : desk.suggested(flow, peer: id))
        _port = State(initialValue: desk.store.ports[flow.rawValue] ?? flow.port)
        _inbox = State(initialValue: desk.inboxURL)
        _note = State(initialValue: desk.store.notePath.map { URL(fileURLWithPath: $0) })
        _hosting = State(initialValue: run?.action.listening ?? !desk.joining)
    }

    private var addressBinding: Binding<String> {
        Binding(get: { address }, set: { value in
            address = value
            manualRoute = true
        })
    }

    private func refreshSuggestion() {
        if flow == .send && !manualRoute && !editingAddress && run?.active != true {
            address = desk.suggested(.send, peer: peer)
        }
    }

    private var run: DeskRun? { desk.runs[flow] }
    private var needsPeer: Bool { flow == .send || flow == .note }
    private var requiresPairing: Bool { needsPeer && desk.peers.isEmpty }
    private var local: Bool { flow == .inbox || ((flow == .pair || flow == .note) && hosting) }
    private var action: Action {
        switch flow {
        case .pair: return hosting ? .pairHost : .pairJoin
        case .note: return hosting ? .noteHost : .noteJoin
        case .inbox: return .inbox
        case .send: return .send
        }
    }
    private var submitLabel: String {
        switch action {
        case .pairHost: return L("ui.wait_to_pair")
        case .pairJoin: return L("ui.connect")
        case .send: return L("ui.send_files_2")
        case .inbox: return L("ui.open_inbox")
        case .noteHost: return L("ui.wait_for_peer")
        case .noteJoin: return L("ui.join_note")
        }
    }
    private var validAnswer: Bool { answer.utf8.count == 6 && answer.utf8.allSatisfy { (48...57).contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                SymbolTile(symbol: flow.icon)
                Text(flow.label).font(.system(size: 22, weight: .semibold))
                Spacer()
                Button { desk.sheet = nil } label: { Image(systemName: "xmark").padding(7) }
                    .buttonStyle(.plain).foregroundStyle(Ink.muted).accessibilityLabel(L("ui.close_panel"))
                    .help(run?.active == true ? L("ui.back_to_workspace_keep_running") : L("ui.close"))
            }.padding(.bottom, 20)
            ScrollView {
                Group {
                    if let run {
                        if run.active { running(run) } else { result(run) }
                    } else if requiresPairing {
                        EmptyRow(icon: "link", title: L("ui.pair_a_device_first_3"), detail: L("ui.after_both_sides_confirm_select_a")).surface()
                        HStack {
                            Spacer()
                            Button(L("ui.pair_now")) { desk.open(.pair, then: flow) }
                                .buttonStyle(ActionStyle(primary: true)).keyboardShortcut(.defaultAction)
                        }.padding(.top, 20)
                    } else {
                        form
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 4)
            }.frame(maxHeight: 650)
        }.padding(24).frame(width: 510)
            .background(Ink.canvas).foregroundStyle(Ink.text).tint(Ink.accent)
            .onChange(of: peer) { _ in exchangeScreens = false }
            .onChange(of: run?.id) { _ in exchangeScreens = false }
            .onChange(of: run?.code) { new in
                answer = ""
                if new != nil { codeFocused = true }
            }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            if flow == .pair || flow == .note {
                Picker(L("ui.mode"), selection: $hosting) {
                    Text(flow == .pair ? L("ui.wait_on_this_device") : L("ui.share_a_local_note")).tag(true)
                    Text(flow == .pair ? L("ui.connect") : L("ui.join_a_shared_note")).tag(false)
                }.pickerStyle(.segmented).labelsHidden()
            }
            if needsPeer {
                FieldTitle(title: L("ui.collaborate_with"))
                Menu {
                    ForEach(desk.peers, id: \.self) { id in
                        Button("\(desk.label(id)) · \(id.suffix(6))") {
                            guard peer != id else { return }
                            peer = id
                            manualRoute = false
                            address = desk.suggested(flow, peer: id)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text("\(desk.label(peer)) · \(peer.suffix(6))").lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption)
                    }
                    .foregroundStyle(Ink.text)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Ink.well, in: RoundedRectangle(cornerRadius: 6))
                }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .accessibilityLabel(L("ui.collaborate_with")).frame(maxWidth: .infinity, alignment: .leading)
            }
            if local {
                VStack(alignment: .leading, spacing: 7) {
                    Text(localHint).font(.callout).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    DisclosureGroup(L("ui.listen_port") + port, isExpanded: $portSettings) {
                        TextField("1–65535", text: $port).textFieldStyle(.roundedBorder).frame(width: 112)
                            .accessibilityLabel(L("ui.listen_port_2")).frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.callout).foregroundStyle(Ink.muted)
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    if flow == .pair {
                        NearbyPicker(nearby: desk.nearby, address: $address, enable: desk.enableNearby)
                    }
                    FieldTitle(title: flow == .send ? L("ui.remote_inbox") : (flow == .note ? L("ui.peer_s_note_address") : L("ui.pairing_address")))
                    TextField(L("ui.example", "\(flow.port)"), text: addressBinding)
                        .focused($editingAddress)
                        .onChange(of: editingAddress) { _ in refreshSuggestion() }
                        .onChange(of: Nearby.inboxAddresses(for: peer, in: nearby.devices)) { _ in refreshSuggestion() }
                        .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
                    if flow == .send {
                        HStack {
                            InboxRoutes(nearby: desk.nearby, peer: peer, address: addressBinding)
                            if manualRoute {
                                Button(L("ui.use_suggested")) {
                                    editingAddress = false
                                    manualRoute = false
                                    address = desk.suggested(.send, peer: peer)
                                }.buttonStyle(.link)
                            }
                        }
                    }
                    Text(flow == .send ? (manualRoute ? L("ui.manual_address_pinned_discovery_will_keep") :
                            (nearby.inbox(peer) == nil ? L("ui.no_active_inbox_found_check_the") : L("ui.suggested_by_device_identity_check_before"))) :
                            (flow == .note ? L("ui.ask_the_peer_to_share_a") : L("ui.or_paste_the_pairing_address_shown")))
                        .font(.callout).foregroundStyle(Ink.muted)
                }
            }
            if flow == .send { SendQueueEditor(desk: desk, peer: peer, issue: $issue) }
            if flow == .inbox {
                pathPicker(L("ui.save_to_2"), url: inbox, button: L("ui.choose_folder")) {
                    Panels.open(folder: true, title: L("ui.choose_inbox_folder"), directory: inbox.deletingLastPathComponent()) { value in
                        inbox = value
                    }
                }
            }
            if flow == .note {
                Toggle(L("ui.exchange_display_positions_sizes_scaling_and"), isOn: $exchangeScreens)
                Text(L("ui.both_sides_must_agree_screen_content")).font(.caption).foregroundStyle(Ink.muted)
            }
            if flow == .note && hosting {
                pathPicker(L("ui.utf_text_note"), url: note, button: L("ui.choose_existing")) {
                    Panels.open(title: L("ui.choose_an_existing_utf_note")) { note = $0 }
                }
                Button(L("ui.new_note")) { Panels.newNote { note = $0 } }
                    .buttonStyle(.link)
                Toggle(L("ui.accept_attachments_in_this_session"), isOn: $attachments)
                if attachments { Text(desk.inboxURL.path).font(.caption).foregroundStyle(Ink.muted).textSelection(.enabled) }
            }
            if !issue.isEmpty { Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(Ink.danger).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Button(L("ui.cancel")) { desk.sheet = nil }.buttonStyle(ActionStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                Button(submitLabel) {
                    let url: URL?
                    switch action {
                    case .send: url = nil
                    case .inbox: url = inbox
                    case .noteHost: url = note
                    default: url = nil
                    }
                    issue = desk.start(action, address: local ? "0.0.0.0:\(port)" : address,
                                       peer: needsPeer ? peer : "", path: url,
                                       attachments: attachments, exchangeScreens: exchangeScreens, files: flow == .send ? desk.draft : []) ?? ""
                    if issue.isEmpty && needsPeer { desk.select(peer) }
                }.buttonStyle(ActionStyle(primary: true)).keyboardShortcut(.defaultAction)
                    .disabled(flow == .send && desk.draft.isEmpty)
            }
        }
    }

    private var localHint: String {
        switch flow {
        case .pair: return L("ui.the_other_device_can_find_you")
        case .note: return L("ui.share_the_session_address_with_the")
        default: return L("ui.paired_devices_can_send_files_to")
        }
    }
    private func pathPicker(_ title: String, url: URL?, button: String, choose: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            FieldTitle(title: title)
            HStack {
                Text(url?.path ?? L("ui.none_selected")).font(.callout).foregroundStyle(Ink.muted).lineLimit(2)
                    .truncationMode(.middle).textSelection(.enabled).help(url?.path ?? "")
                Spacer()
                Button(button, action: choose).buttonStyle(ActionStyle())
            }.padding(12).surface()
        }
    }
    @ViewBuilder private func running(_ task: DeskRun) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if task.action == .inbox && task.address != nil {
                    Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(Ink.green)
                } else { ProgressView().controlSize(.small) }
                Text(task.title).font(.headline)
                Spacer()
                if flow == .pair && !task.receipt {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        Text(L("ui.s", "\(max(0, Int(ceil(task.started.addingTimeInterval(60).timeIntervalSince(clock.date)))))"))
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.muted)
                    }
                }
            }
            if let code = task.code {
                VStack(alignment: .leading, spacing: 10) {
                    Text(task.candidateName.isEmpty ? L("ui.peer_2") : task.candidateName).font(.headline)
                    Text(L("ui.pairing_code_on_this_device")).font(.callout).foregroundStyle(Ink.muted)
                    Text(code).font(.system(size: 35, weight: .semibold, design: .monospaced)).tracking(7)
                        .accessibilityLabel(L("ui.pairing_code", "\(code.map(String.init).joined(separator: " "))"))
                    if !task.answered {
                        Divider()
                        FieldTitle(title: L("ui.six_digits_on_the_other_screen"))
                        TextField(L("ui.six_digit_code"), text: $answer).textFieldStyle(.roundedBorder)
                            .font(.system(size: 17, design: .monospaced)).focused($codeFocused)
                            .onAppear { codeFocused = true }
                            .onSubmit { if validAnswer { desk.confirm(answer) } }
                    } else { Text(L("ui.submitted_waiting_for_the_other_device")).foregroundStyle(Ink.muted) }
                }.padding(17).frame(maxWidth: .infinity, alignment: .leading).surface()
            } else if task.address != nil, task.phase == nil, !task.receipt {
                addressBox(task)
                if flow == .pair { DiscoveryHint(nearby: desk.nearby) }
            }
            if flow == .send, task.items.count > 1 {
                let saved = task.items.savedCount
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("ui.saved_unsaved_total", "\(saved)", "\(task.items.count)", "\(task.items.count - saved)", "\(byteLabel(task.items.totalSize))"))
                        .font(.callout.monospacedDigit())
                    ProgressView(value: task.fraction ?? 0)
                    if let seconds = task.queueSeconds {
                        Text(L("ui.queue_about_s_left_at_this", "\(seconds)")).foregroundStyle(Ink.muted).font(.caption)
                    }
                }
            }
            if let bytes = task.bytes, let total = task.total {
                VStack(alignment: .leading, spacing: 7) {
                    ProgressView(value: Double(bytes), total: Double(max(total, 1)))
                    Text("\(byteLabel(bytes)) / \(byteLabel(total))\(task.speed)").font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                    if flow == .send, !task.items.isEmpty {
                        Text(L("ui.item", "\(min(task.index + 1, task.items.count))", "\(task.items.count)", "\(task.current?.name ?? "")"))
                            .font(.caption).foregroundStyle(Ink.muted).lineLimit(1)
                    } else if flow == .inbox {
                        Text(L("ui.saving_to", "\(task.path?.lastPathComponent ?? L("ui.save_to_2"))"))
                            .font(.caption).foregroundStyle(Ink.muted).lineLimit(1)
                    }
                }
            }
            if !task.detail.isEmpty && task.code == nil { Text(task.detail).font(.callout).foregroundStyle(Ink.muted).textSelection(.enabled) }
            if flow == .send, task.items.count > 1 {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(task.items.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 8) {
                            Image(systemName: item.status == .success ? "checkmark.circle.fill" :
                                  item.status == .failed ? "exclamationmark.circle.fill" :
                                  item.status == .cancelled ? "minus.circle" :
                                  index == task.index && task.active ? "arrow.up.circle.fill" : "circle")
                                .foregroundStyle(item.status == .success ? Ink.green :
                                                 item.status == .failed ? Ink.danger : Ink.muted)
                            Text(item.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if item.status == .success { Text(byteLabel(item.size)).foregroundStyle(Ink.muted) }
                            else if !item.message.isEmpty { Text(item.message).foregroundStyle(Ink.danger).lineLimit(1) }
                        }.font(.caption)
                    }
                }.padding(12).surface()
            }
            if flow == .note && task.phase != nil {
                if !task.localScreens.isEmpty {
                    if task.remoteScreens.isEmpty {
                        Text(L("ui.peer_declined_or_uses_an_older")).font(.caption)
                    } else {
                        Button(L("ui.edit_layout_peer_displays", "\(task.remoteScreens.count)")) {
                            desk.page = .settings
                            desk.sheet = nil
                        }.buttonStyle(ActionStyle())
                    }
                }
                Text(task.action == .noteHost ? L("ui.allow_handoff_or_edit_directly_in") : L("ui.choose_request_control_in_the_input"))
                    .font(.callout).foregroundStyle(Ink.muted)
            }
            if flow == .inbox, task.address != nil, let url = task.path {
                HStack {
                    Label(task.receivedCount == 0 ? L("ui.waiting_for_files") : L("ui.received_3", "\(task.receivedCount)", "\(byteLabel(task.receivedBytes))"),
                          systemImage: "tray.and.arrow.down").font(.callout).foregroundStyle(Ink.muted)
                    Spacer()
                }
                Button { NSWorkspace.shared.open(url) } label: { Label(L("ui.open_folder_2"), systemImage: "folder") }.buttonStyle(ActionStyle())
            }
            Divider()
            HStack {
                if flow == .send && !task.receipt {
                    Button(L("ui.pause_queue")) { desk.stop(.send, pause: true) }.buttonStyle(ActionStyle()).disabled(task.stopping)
                }
                if !task.receipt {
                    Button(flow == .inbox ? L("ui.close_inbox") : (flow == .note ? L("ui.end_session") : L("ui.cancel_2"))) { desk.stop(flow) }
                        .buttonStyle(ActionStyle()).disabled(task.stopping)
                }
                Spacer()
                if task.code != nil && !task.answered {
                    Button(L("ui.confirm")) { desk.confirm(answer) }.buttonStyle(ActionStyle(primary: true))
                        .disabled(!validAnswer || task.stopping).keyboardShortcut(.defaultAction)
                } else {
                    Button(L("ui.back_to_workspace")) { desk.sheet = nil }.buttonStyle(ActionStyle(primary: true))
                }
            }
        }
    }

    private func addressBox(_ task: DeskRun) -> some View {
        let list = desk.shareAddresses(task)
        let value = list.contains(advertised) ? advertised : list.first ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            FieldTitle(title: L("ui.address_to_share"))
            if list.isEmpty {
                Text(L("ui.no_lan_address_this_updates_when"))
                    .font(.callout).foregroundStyle(Ink.muted)
            } else {
                HStack {
                    if list.count > 1 {
                        Picker(L("ui.network_address"), selection: Binding(get: { value }, set: { advertised = $0 })) {
                            ForEach(list, id: \.self) { Text($0).tag($0) }
                        }.labelsHidden()
                    } else { Text(value).font(.system(size: 17, weight: .semibold, design: .monospaced)).textSelection(.enabled) }
                    Spacer()
                    CopyButton(value: value, label: L("ui.copy_address"))
                }
                Text(value.hasPrefix("127.") ? L("ui.loopback_addresses_work_only_on_this") :
                        (flow == .inbox ? L("ui.enter_this_address_under_send_files") :
                            (flow == .pair ? L("ui.on_the_other_device_go_to") : L("ui.on_the_other_device_open_shared"))))
                    .font(.callout).foregroundStyle(Ink.muted)
            }
        }.padding(15).surface()
    }

    private func result(_ task: DeskRun) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: task.status == .success ? "checkmark.circle.fill" : (task.status == .failed ? "exclamationmark.circle.fill" : "minus.circle"))
                    .font(.title2).foregroundStyle(task.status == .success ? Ink.green : (task.status == .failed ? Ink.danger : Ink.muted))
                VStack(alignment: .leading, spacing: 7) {
                    Text(task.title).font(.headline)
                    if !task.detail.isEmpty { Text(task.detail).foregroundStyle(Ink.muted).textSelection(.enabled) }
                }
                Spacer()
            }.padding(16).surface()
            if flow == .send, task.items.count > 1, task.items.savedCount < task.items.count {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("ui.unsaved_files")).font(.headline)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            ForEach(task.items.filter { $0.status != .success }) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: item.status == .failed ? "exclamationmark.circle" : "pause.circle")
                                        .foregroundStyle(item.status == .failed ? Ink.danger : Ink.muted)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(item.name)
                                        Text(item.message.isEmpty ? L("ui.not_attempted") : item.message)
                                            .font(.callout).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }.frame(height: min(190, CGFloat(task.items.count - task.items.savedCount) * 61))
                    if task.items.savedCount > 0 {
                        Text(L("ui.saved_files_will_be_skipped")).font(.caption).foregroundStyle(Ink.muted)
                    }
                }.padding(14).surface()
            }
            if task.status == .failed, task.detail != task.diagnostic, !task.diagnostic.isEmpty {
                DisclosureGroup(L("ui.technical_details")) { Text(task.diagnostic).font(.caption).textSelection(.enabled) }
            }
            HStack {
                if flow == .send, task.items.contains(where: { $0.status != .success }), !task.items.isEmpty {
                    Button(task.paused ? L("ui.resume") : L("ui.retry_unsaved_2")) {
                        if task.paused {
                            issue = desk.start(.send, address: task.endpoint, peer: task.peer, files: task.items.unsaved) ?? ""
                            if !issue.isEmpty { desk.reset(flow) }
                            return
                        }
                        desk.draft = task.items.unsaved
                        answer = ""
                        issue = ""
                        desk.reset(flow)
                    }.buttonStyle(ActionStyle())
                } else if task.status != .success {
                    Button(L("ui.start_over")) { answer = ""; issue = ""; desk.reset(flow) }.buttonStyle(ActionStyle())
                }
                Spacer()
                if flow == .pair, task.status == .success, let next = desk.afterPairing {
                    Button(L("ui.continue") + next.label) { desk.open(next) }.buttonStyle(ActionStyle(primary: true)).keyboardShortcut(.defaultAction)
                } else {
                    Button(L("ui.done")) { desk.sheet = nil }.buttonStyle(ActionStyle(primary: true)).keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}

private struct SendQueueEditor: View {
    @ObservedObject var desk: Workspace
    let peer: String
    @Binding var issue: String
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                FieldTitle(title: L("ui.send_queue"))
                if desk.draft.isEmpty, let pending = desk.store.devices[peer]?.pending, !pending.isEmpty {
                    Button(L("ui.recover_unsaved", "\(pending.count)")) { desk.restoreQueue(peer) }
                        .buttonStyle(ActionStyle())
                        .help(L("ui.adds_to_the_queue_only_check"))
                    Button(L("ui.dismiss")) { desk.forgetQueue(peer) }
                        .buttonStyle(.link)
                        .help(L("ui.remove_this_queue_entry_keep_the"))
                }
                Spacer()
                Text(L("ui.items", "\(desk.draft.count)", "\(byteLabel(desk.draft.totalSize))"))
                    .font(.caption).foregroundStyle(Ink.muted).monospacedDigit()
            }
            VStack(spacing: 0) {
                if desk.draft.isEmpty {
                    Button { choose() } label: {
                        VStack(spacing: 7) {
                            Image(systemName: "doc.badge.plus").font(.title2).foregroundStyle(Ink.accent)
                            Text(L("ui.choose_files_or_drop_them_here")).fontWeight(.medium)
                            Text(L("ui.multiple_files_up_to_gib_each")).font(.caption).foregroundStyle(Ink.muted)
                        }.frame(maxWidth: .infinity).padding(.vertical, 21).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach($desk.draft) { $item in
                                HStack(spacing: 9) {
                                    Image(systemName: "doc").foregroundStyle(Ink.accent).frame(width: 18)
                                    VStack(alignment: .leading, spacing: 3) {
                                        TextField(L("ui.destination_name"), text: $item.name)
                                            .textFieldStyle(.plain).font(.system(size: 12, weight: .medium))
                                            .help(L("ui.original_name", "\(item.url.lastPathComponent)"))
                                        HStack(spacing: 6) {
                                            Text(byteLabel(item.size))
                                            if let validation = item.validation { Text(validation).foregroundStyle(Ink.danger).lineLimit(1) }
                                            else { Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle) }
                                        }.font(.system(size: 10)).foregroundStyle(Ink.muted)
                                    }
                                    Button { desk.draft.removeAll { $0.id == item.id }; issue = "" } label: {
                                        Image(systemName: "xmark").frame(width: 24, height: 24)
                                    }.buttonStyle(.plain).foregroundStyle(Ink.muted).help(L("ui.remove_from_queue"))
                                        .accessibilityLabel(L("ui.remove", "\(item.name)"))
                                }.padding(.horizontal, 10).padding(.vertical, 8)
                                if item.id != desk.draft.last?.id {
                                    Rectangle().fill(Ink.line).frame(height: 1).padding(.leading, 37)
                                }
                            }
                        }
                    }.frame(maxHeight: 156)
                }
                HStack {
                    Text(L("ui.rename_at_destination_the_original_keeps")).font(.caption).foregroundStyle(Ink.muted)
                    Spacer()
                    Button(L("ui.add_files"), action: choose).buttonStyle(.plain).foregroundStyle(Ink.accent)
                }.padding(.horizontal, 11).padding(.vertical, 8).background(Ink.panel.opacity(0.65))
            }
            .background(Ink.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dropping ? Ink.accent : Ink.line,
                                                                       style: StrokeStyle(lineWidth: 1.3, dash: dropping ? [] : [5, 4])))
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { issue = L("ui.only_local_files_can_be_added"); return false }
                desk.draft.appendFiles(files)
                issue = ""
                return true
            } isTargeted: { dropping = $0 }
            if desk.draft.contains(where: { $0.validation != nil }) {
                Text(L("ui.fix_invalid_names_or_remove_unreadable"))
                    .font(.caption).foregroundStyle(Ink.danger)
            }
        }
    }

    private func choose() {
        Panels.files { urls in desk.draft.appendFiles(urls); issue = "" }
    }
}

private struct NearbyPicker: View {
    @ObservedObject var nearby: Nearby
    @Binding var address: String
    let enable: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Toggle(L("ui.waiting_nearby"), isOn: Binding(get: { nearby.enabled }, set: enable))
                Spacer()
                if nearby.enabled { Button(L("ui.refresh")) { nearby.refresh() } }
            }
            if !nearby.enabled { Text(L("ui.discovery_off_enter_the_ip_address")).foregroundStyle(Ink.muted) } else if nearby.candidates.isEmpty {
                Text(nearby.unavailable ? L("ui.discovery_unavailable_enter_a_pairing_address") : L("ui.searching_ask_the_peer_to_choose"))
                    .font(.callout).foregroundStyle(Ink.muted)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(nearby.candidates) { item in
                            Button { address = item.address } label: {
                                HStack {
                                    Image(systemName: "desktopcomputer")
                                    Text("\(item.name) · \(item.platform)" + (item.fingerprint.isEmpty ? "" : L("ui.paired_3"))).lineLimit(1)
                                    Spacer()
                                    Text(item.address).font(.system(size: 11, design: .monospaced))
                                    Image(systemName: address == item.address ? "checkmark.circle.fill" : "circle")
                                }.padding(9).foregroundStyle(address == item.address ? Ink.accent : Ink.muted).contentShape(Rectangle())
                            }.buttonStyle(.plain).surface()
                        }
                    }
                }.frame(height: min(112, CGFloat(nearby.candidates.count) * 38))
            }
        }.padding(.bottom, 6)
    }
}
private struct DiscoveryHint: View {
    @ObservedObject var nearby: Nearby
    var body: some View {
        if !nearby.enabled { Text(L("ui.discovery_off_ask_the_peer_to")).font(.callout).foregroundStyle(Ink.muted) } else if nearby.unavailable { Text(L("ui.broadcast_unavailable_the_peer_can_still")).font(.callout).foregroundStyle(Ink.muted) }
    }
}
private struct FieldTitle: View {
    let title: String
    var body: some View { Text(title).font(.system(size: 13, weight: .semibold)) }
}

private struct InboxRoutes: View {
    @ObservedObject var nearby: Nearby
    let peer: String
    @Binding var address: String

    var body: some View {
        let choices = Nearby.inboxAddresses(for: peer, in: nearby.devices)
        if !choices.isEmpty {
            Menu {
                ForEach(choices, id: \.self) { route in
                    Button {
                        guard Nearby.inboxAddresses(for: peer, in: nearby.devices).contains(route) else { return }
                        address = route
                    } label: {
                        if route == address { Label(route, systemImage: "checkmark") }
                        else { Text(route) }
                    }
                }
            } label: {
                Label(L("ui.nearby_addresses", "\(choices.count)"), systemImage: "network")
            }.fixedSize()
        }
    }
}
