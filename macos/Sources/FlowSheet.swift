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
        case .pairHost: return "等待配对"
        case .pairJoin: return "连接对方"
        case .send: return "发送文件"
        case .inbox: return "开启收件箱"
        case .noteHost: return "等待加入"
        case .noteJoin: return "加入便笺"
        }
    }
    private var validAnswer: Bool { answer.utf8.count == 6 && answer.utf8.allSatisfy { (48...57).contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                SymbolTile(symbol: flow.icon)
                Text(flow.rawValue).font(.system(size: 22, weight: .semibold))
                Spacer()
                Button { desk.sheet = nil } label: { Image(systemName: "xmark").padding(7) }
                    .buttonStyle(.plain).foregroundStyle(Ink.muted).accessibilityLabel("关闭面板")
                    .help(run?.active == true ? "返回工作台，操作继续进行" : "关闭")
            }.padding(.bottom, 20)
            ScrollView {
                Group {
                    if let run {
                        if run.active { running(run) } else { result(run) }
                    } else if requiresPairing {
                        EmptyRow(icon: "link", title: "先配对一台设备", detail: "完成双方核对后，就可以选择对方进行协作。").surface()
                        HStack {
                            Spacer()
                            Button("开始配对") { desk.open(.pair, then: flow) }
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
                Picker("协作方式", selection: $hosting) {
                    Text(flow == .pair ? "在本机等待" : "共享本机便笺").tag(true)
                    Text(flow == .pair ? "连接对方" : "加入对方便笺").tag(false)
                }.pickerStyle(.segmented).labelsHidden()
            }
            if needsPeer {
                FieldTitle(title: "协作设备")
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
                    .accessibilityLabel("协作设备").frame(maxWidth: .infinity, alignment: .leading)
            }
            if local {
                VStack(alignment: .leading, spacing: 7) {
                    Text(localHint).font(.callout).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    DisclosureGroup("监听端口 · " + port, isExpanded: $portSettings) {
                        TextField("1–65535", text: $port).textFieldStyle(.roundedBorder).frame(width: 112)
                            .accessibilityLabel("监听端口").frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.callout).foregroundStyle(Ink.muted)
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    if flow == .pair {
                        NearbyPicker(nearby: desk.nearby, address: $address, enable: desk.enableNearby)
                    }
                    FieldTitle(title: flow == .send ? "对方收件地址" : (flow == .note ? "对方便笺地址" : "对方配对地址"))
                    TextField("例如 192.168.1.12:\(flow.port)", text: addressBinding)
                        .focused($editingAddress)
                        .onChange(of: editingAddress) { _ in refreshSuggestion() }
                        .onChange(of: Nearby.inboxAddresses(for: peer, in: nearby.devices)) { _ in refreshSuggestion() }
                        .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
                    if flow == .send {
                        HStack {
                            InboxRoutes(nearby: desk.nearby, peer: peer, address: addressBinding)
                            if manualRoute {
                                Button("恢复推荐地址") {
                                    editingAddress = false
                                    manualRoute = false
                                    address = desk.suggested(.send, peer: peer)
                                }.buttonStyle(.link)
                            }
                        }
                    }
                    Text(flow == .send ? (manualRoute ? "已固定手动地址，附近设备变化时不会覆盖。" :
                            (nearby.inbox(peer) == nil ? "未发现在线收件服务。请核对地址，并让对方开启收件箱。" : "已按设备身份推荐地址。确认后再发送。")) :
                            (flow == .note ? "请对方先共享便笺，复制显示的会话地址。" : "也可以粘贴另一台设备显示的配对地址。"))
                        .font(.callout).foregroundStyle(Ink.muted)
                }
            }
            if flow == .send { SendQueueEditor(desk: desk, peer: peer, issue: $issue) }
            if flow == .inbox {
                pathPicker("接收目录", url: inbox, button: "选择目录…") {
                    Panels.open(folder: true, title: "选择收件箱目录", directory: inbox.deletingLastPathComponent()) { value in
                        inbox = value
                    }
                }
            }
            if flow == .note {
                Toggle("本次与所选设备交换显示器位置、尺寸、缩放和旋转", isOn: $exchangeScreens)
                Text("双方勾选后生效。仅交换布局，不共享画面。").font(.caption).foregroundStyle(Ink.muted)
            }
            if flow == .note && hosting {
                pathPicker("UTF-8 文本便笺", url: note, button: "选择已有…") {
                    Panels.open(title: "选择已有 UTF-8 文本便笺") { note = $0 }
                }
                Button("新建便笺…") { Panels.newNote { note = $0 } }
                    .buttonStyle(.link)
                Toggle("允许在会话内接收附件", isOn: $attachments)
                if attachments { Text(desk.inboxURL.path).font(.caption).foregroundStyle(Ink.muted).textSelection(.enabled) }
            }
            if !issue.isEmpty { Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(Ink.danger).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Button("取消") { desk.sheet = nil }.buttonStyle(ActionStyle()).keyboardShortcut(.cancelAction)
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
        case .pair: return "开始后，对方可以在「连接对方」中找到本机，或输入你提供的配对地址。双方有 60 秒完成核对。"
        case .note: return "开始后，把会话地址交给所选设备。你可以随时收回便笺控制。"
        default: return "开启后，已配对设备可以向下方目录发送文件。同名文件会被拒收。"
        }
    }
    private func pathPicker(_ title: String, url: URL?, button: String, choose: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            FieldTitle(title: title)
            HStack {
                Text(url?.path ?? "尚未选择").font(.callout).foregroundStyle(Ink.muted).lineLimit(2)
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
                        Text("\(max(0, Int(ceil(task.started.addingTimeInterval(60).timeIntervalSince(clock.date))))) 秒")
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.muted)
                    }
                }
            }
            if let code = task.code {
                VStack(alignment: .leading, spacing: 10) {
                    Text(task.candidateName.isEmpty ? "对端设备" : task.candidateName).font(.headline)
                    Text("本机显示的配对码").font(.callout).foregroundStyle(Ink.muted)
                    Text(code).font(.system(size: 35, weight: .semibold, design: .monospaced)).tracking(7)
                        .accessibilityLabel("配对码 \(code.map(String.init).joined(separator: " "))")
                    if !task.answered {
                        Divider()
                        FieldTitle(title: "输入对方屏幕上的六位数字")
                        TextField("六位配对码", text: $answer).textFieldStyle(.roundedBorder)
                            .font(.system(size: 17, design: .monospaced)).focused($codeFocused)
                            .onAppear { codeFocused = true }
                            .onSubmit { if validAnswer { desk.confirm(answer) } }
                    } else { Text("已提交，等待另一台设备完成核对。").foregroundStyle(Ink.muted) }
                }.padding(17).frame(maxWidth: .infinity, alignment: .leading).surface()
            } else if task.address != nil, task.phase == nil, !task.receipt {
                addressBox(task)
                if flow == .pair { DiscoveryHint(nearby: desk.nearby) }
            }
            if flow == .send, task.items.count > 1 {
                let saved = task.items.savedCount
                VStack(alignment: .leading, spacing: 5) {
                    Text("已保存 \(saved) / \(task.items.count) 项 · 未保存 \(task.items.count - saved) 项 · 共 \(byteLabel(task.items.totalSize))")
                        .font(.callout.monospacedDigit())
                    ProgressView(value: task.fraction ?? 0)
                    if let seconds = task.queueSeconds {
                        Text("按当前速度，队列传输还需约 \(seconds) 秒").foregroundStyle(Ink.muted).font(.caption)
                    }
                }
            }
            if let bytes = task.bytes, let total = task.total {
                VStack(alignment: .leading, spacing: 7) {
                    ProgressView(value: Double(bytes), total: Double(max(total, 1)))
                    Text("\(byteLabel(bytes)) / \(byteLabel(total))\(task.speed)").font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                    if flow == .send, !task.items.isEmpty {
                        Text("第 \(min(task.index + 1, task.items.count)) / \(task.items.count) 项 · \(task.current?.name ?? "")")
                            .font(.caption).foregroundStyle(Ink.muted).lineLimit(1)
                    } else if flow == .inbox {
                        Text("正在保存到 \(task.path?.lastPathComponent ?? "接收目录")")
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
                        Text("对方未授权或版本较旧，仅可按同尺寸估算。").font(.caption)
                    } else {
                        Button("编辑屏幕布局 · 对方有 \(task.remoteScreens.count) 块屏幕") {
                            desk.page = .settings
                            desk.sheet = nil
                        }.buttonStyle(ActionStyle())
                    }
                }
                Text(task.action == .noteHost ? "在已打开的便笺窗口中允许交接或直接编辑。" : "在输入面板中点击「申请交接」开始编辑。")
                    .font(.callout).foregroundStyle(Ink.muted)
            }
            if flow == .inbox, task.address != nil, let url = task.path {
                HStack {
                    Label(task.receivedCount == 0 ? "等待文件" : "已收 \(task.receivedCount) 个 · \(byteLabel(task.receivedBytes))",
                          systemImage: "tray.and.arrow.down").font(.callout).foregroundStyle(Ink.muted)
                    Spacer()
                }
                Button { NSWorkspace.shared.open(url) } label: { Label("打开接收目录", systemImage: "folder") }.buttonStyle(ActionStyle())
            }
            Divider()
            HStack {
                if flow == .send && !task.receipt {
                    Button("暂停队列") { desk.stop(.send, pause: true) }.buttonStyle(ActionStyle()).disabled(task.stopping)
                }
                if !task.receipt {
                    Button(flow == .inbox ? "关闭收件箱" : (flow == .note ? "结束会话" : "取消操作")) { desk.stop(flow) }
                        .buttonStyle(ActionStyle()).disabled(task.stopping)
                }
                Spacer()
                if task.code != nil && !task.answered {
                    Button("确认配对") { desk.confirm(answer) }.buttonStyle(ActionStyle(primary: true))
                        .disabled(!validAnswer || task.stopping).keyboardShortcut(.defaultAction)
                } else {
                    Button("返回工作台") { desk.sheet = nil }.buttonStyle(ActionStyle(primary: true))
                }
            }
        }
    }

    private func addressBox(_ task: DeskRun) -> some View {
        let list = desk.shareAddresses(task)
        let value = list.contains(advertised) ? advertised : list.first ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            FieldTitle(title: "交给对方的地址")
            if list.isEmpty {
                Text("暂无局域网地址。连接网络后，这里会自动更新。")
                    .font(.callout).foregroundStyle(Ink.muted)
            } else {
                HStack {
                    if list.count > 1 {
                        Picker("网络地址", selection: Binding(get: { value }, set: { advertised = $0 })) {
                            ForEach(list, id: \.self) { Text($0).tag($0) }
                        }.labelsHidden()
                    } else { Text(value).font(.system(size: 17, weight: .semibold, design: .monospaced)).textSelection(.enabled) }
                    Spacer()
                    CopyButton(value: value, label: "复制地址")
                }
                Text(value.hasPrefix("127.") ? "回环地址仅供同一台 Mac 使用。" :
                        (flow == .inbox ? "对方在「发送文件」中输入此地址。" :
                            (flow == .pair ? "对方在「配对设备」中选择「连接对方」。" : "对方在「协作便笺」中选择「加入对方便笺」。")))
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
                    Text("未保存的文件").font(.headline)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            ForEach(task.items.filter { $0.status != .success }) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: item.status == .failed ? "exclamationmark.circle" : "pause.circle")
                                        .foregroundStyle(item.status == .failed ? Ink.danger : Ink.muted)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(item.name)
                                        Text(item.message.isEmpty ? "尚未发送" : item.message)
                                            .font(.callout).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }.frame(height: min(190, CGFloat(task.items.count - task.items.savedCount) * 61))
                    if task.items.savedCount > 0 {
                        Text("已保存的文件不会再次发送。").font(.caption).foregroundStyle(Ink.muted)
                    }
                }.padding(14).surface()
            }
            if task.status == .failed, task.detail != task.diagnostic, !task.diagnostic.isEmpty {
                DisclosureGroup("技术详情") { Text(task.diagnostic).font(.caption).textSelection(.enabled) }
            }
            HStack {
                if flow == .send, task.items.contains(where: { $0.status != .success }), !task.items.isEmpty {
                    Button(task.paused ? "继续发送" : "重试未完成项") {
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
                    Button("重新设置") { answer = ""; issue = ""; desk.reset(flow) }.buttonStyle(ActionStyle())
                }
                Spacer()
                if flow == .pair, task.status == .success, let next = desk.afterPairing {
                    Button("继续" + next.rawValue) { desk.open(next) }.buttonStyle(ActionStyle(primary: true)).keyboardShortcut(.defaultAction)
                } else {
                    Button("完成") { desk.sheet = nil }.buttonStyle(ActionStyle(primary: true)).keyboardShortcut(.defaultAction)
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
                FieldTitle(title: "发送队列")
                if desk.draft.isEmpty, let pending = desk.store.devices[peer]?.pending, !pending.isEmpty {
                    Button("恢复未完成项 (\(pending.count))") { desk.restoreQueue(peer) }
                        .buttonStyle(ActionStyle())
                        .help("只加入队列。请核对源文件和设备后发送。")
                    Button("忽略") { desk.forgetQueue(peer) }
                        .buttonStyle(.link)
                        .help("移除这份队列记录，保留源文件和续传数据。")
                }
                Spacer()
                Text("\(desk.draft.count) 项 · \(byteLabel(desk.draft.totalSize))")
                    .font(.caption).foregroundStyle(Ink.muted).monospacedDigit()
            }
            VStack(spacing: 0) {
                if desk.draft.isEmpty {
                    Button { choose() } label: {
                        VStack(spacing: 7) {
                            Image(systemName: "doc.badge.plus").font(.title2).foregroundStyle(Ink.accent)
                            Text("选择文件，或拖放到此处").fontWeight(.medium)
                            Text("支持多个文件，每个文件最大 4 GiB").font(.caption).foregroundStyle(Ink.muted)
                        }.frame(maxWidth: .infinity).padding(.vertical, 21).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach($desk.draft) { $item in
                                HStack(spacing: 9) {
                                    Image(systemName: "doc").foregroundStyle(Ink.accent).frame(width: 18)
                                    VStack(alignment: .leading, spacing: 3) {
                                        TextField("接收后的文件名", text: $item.name)
                                            .textFieldStyle(.plain).font(.system(size: 12, weight: .medium))
                                            .help("原文件名 \(item.url.lastPathComponent)")
                                        HStack(spacing: 6) {
                                            Text(byteLabel(item.size))
                                            if let validation = item.validation { Text(validation).foregroundStyle(Ink.danger).lineLimit(1) }
                                            else { Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle) }
                                        }.font(.system(size: 10)).foregroundStyle(Ink.muted)
                                    }
                                    Button { desk.draft.removeAll { $0.id == item.id }; issue = "" } label: {
                                        Image(systemName: "xmark").frame(width: 24, height: 24)
                                    }.buttonStyle(.plain).foregroundStyle(Ink.muted).help("从队列移除")
                                        .accessibilityLabel("移除 \(item.name)")
                                }.padding(.horizontal, 10).padding(.vertical, 8)
                                if item.id != desk.draft.last?.id {
                                    Rectangle().fill(Ink.line).frame(height: 1).padding(.leading, 37)
                                }
                            }
                        }
                    }.frame(maxHeight: 156)
                }
                HStack {
                    Text("可编辑接收文件名，原文件不会更改。").font(.caption).foregroundStyle(Ink.muted)
                    Spacer()
                    Button("添加文件…", action: choose).buttonStyle(.plain).foregroundStyle(Ink.accent)
                }.padding(.horizontal, 11).padding(.vertical, 8).background(Ink.panel.opacity(0.65))
            }
            .background(Ink.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dropping ? Ink.accent : Ink.line,
                                                                       style: StrokeStyle(lineWidth: 1.3, dash: dropping ? [] : [5, 4])))
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { issue = "只能添加本机文件。"; return false }
                desk.draft.appendFiles(files)
                issue = ""
                return true
            } isTargeted: { dropping = $0 }
            if desk.draft.contains(where: { $0.validation != nil }) {
                Text("请修正文件名或移除不可读取的文件后再发送。")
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
                Toggle("附近正在等待的设备", isOn: Binding(get: { nearby.enabled }, set: enable))
                Spacer()
                if nearby.enabled { Button("刷新") { nearby.refresh() } }
            }
            if !nearby.enabled { Text("发现已关闭，可手动填写 IP 和端口。").foregroundStyle(Ink.muted) } else if nearby.candidates.isEmpty {
                Text(nearby.unavailable ? "附近设备搜索不可用，请输入配对地址。" : "正在查找。请对方先点击「等待配对」。")
                    .font(.callout).foregroundStyle(Ink.muted)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(nearby.candidates) { item in
                            Button { address = item.address } label: {
                                HStack {
                                    Image(systemName: "desktopcomputer")
                                    Text("\(item.name) · \(item.platform)" + (item.fingerprint.isEmpty ? "" : " · 已配对")).lineLimit(1)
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
        if !nearby.enabled { Text("附近发现已关闭，请对方手动输入地址。").font(.callout).foregroundStyle(Ink.muted) } else if nearby.unavailable { Text("本机无法广播。对方仍可输入上方地址连接。").font(.callout).foregroundStyle(Ink.muted) }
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
                Label("附近收件地址 · \(choices.count)", systemImage: "network")
            }.fixedSize()
        }
    }
}
