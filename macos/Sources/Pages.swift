import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Panels {
    private static func present(_ panel: NSSavePanel, chosen: @escaping (URL) -> Void) {
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let url = panel.url { chosen(url) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window.attachedSheet ?? window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
    static func open(folder: Bool = false, title: String, directory: URL? = nil, chosen: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "选择"
        panel.canChooseDirectories = folder
        panel.canCreateDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        present(panel, chosen: chosen)
    }
    static func files(chosen: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "选择要发送的文件"
        panel.prompt = "添加"
        panel.allowsMultipleSelection = true
        present(panel) { _ in chosen(panel.urls) }
    }
    static func newNote(chosen: @escaping (URL) -> Void) {
        let panel = NSSavePanel()
        panel.title = "新建协作便笺"
        panel.nameFieldStringValue = "协作便笺.txt"
        panel.allowedContentTypes = [.plainText]
        panel.prompt = "选择"
        present(panel, chosen: chosen)
    }
}

struct DevicesPage: View {
    @ObservedObject var desk: Workspace
    @State private var removing: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(desk.peers.isEmpty ? "使用双向数字核对建立信任" : "已配对 \(desk.peers.count) 台 · 连接时会重新验证身份",
                      systemImage: "checkmark.shield")
                    .foregroundStyle(desk.peers.isEmpty ? Ink.muted : Ink.green)
                Spacer()
                Button { desk.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(Ink.accent).disabled(desk.refreshing)
            }
            DiscoveryPanel(desk: desk, nearby: desk.nearby)
            if desk.peers.isEmpty {
                VStack(alignment: .leading, spacing: 15) {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("把另一台设备接入你的工作台")
                                .font(.system(size: 21, weight: .semibold, design: .rounded)).tracking(-0.4)
                            Text("两台设备需要同时在线。选一台发起，再由另一台加入。")
                                .font(.system(size: 11)).foregroundStyle(Ink.muted)
                        }
                        Spacer()
                    }
                    HStack(spacing: 12) {
                        PairingRouteCard(
                            index: "01",
                            title: "在本机等待",
                            detail: "把这台 Mac 设为发起设备。另一台可在附近查找，或输入本机地址。",
                            action: "创建配对入口",
                            symbol: "dot.radiowaves.left.and.right",
                            color: Ink.accent,
                            fill: Ink.tint
                        ) { desk.open(.pair) }
                        PairingRouteCard(
                            index: "02",
                            title: "连接另一台设备",
                            detail: "查找正在等待的设备，也可以粘贴对方显示的配对地址。",
                            action: "查找并连接",
                            symbol: "arrow.down.left",
                            color: Ink.green,
                            fill: Ink.greenTint
                        ) { desk.open(.pair, join: true) }
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "number.square.fill")
                            .font(.system(size: 14)).foregroundStyle(Ink.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("核对两边屏幕上的六位数字")
                                .font(.system(size: 10, weight: .semibold))
                            Text("只有你们亲自看到并确认的代码，才能完成配对。")
                                .font(.system(size: 9)).foregroundStyle(Ink.muted)
                        }
                        Spacer()
                        Text("60 秒内完成")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(Ink.muted).padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Ink.well, in: Capsule())
                    }
                    .padding(.horizontal, 13).padding(.vertical, 11)
                    .background(Ink.well, in: RoundedRectangle(cornerRadius: 10))
                }
                .padding(18).surface(radius: 14, fill: Ink.panel, border: Ink.line)
            }
            ForEach(desk.peers, id: \.self) { peer in
                DeviceRow(desk: desk, peer: peer) { removing = peer }
                    .dropDestination(for: URL.self) { urls, _ in
                        guard !desk.sending, !urls.isEmpty, desk.draft.isEmpty || desk.selected == peer,
                              urls.allSatisfy({ $0.isFileURL }) else { return false }
                        desk.select(peer)
                        desk.openSend(urls)
                        return true
                    }
            }
        }.alert("移除这台设备的配对？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing) { peer in
            Button("取消", role: .cancel) {}
            Button("移除配对", role: .destructive) { desk.forget(peer) }
        } message: { peer in Text("移除「\(desk.label(peer))」会终止它对本机的访问。再次协作需要重新配对。") }
    }
}

private struct PairingRouteCard: View {
    let index: String
    let title: String
    let detail: String
    let action: String
    let symbol: String
    let color: Color
    let fill: Color
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: perform) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    SymbolTile(symbol: symbol, color: color, fill: fill, size: 43)
                    Spacer()
                    Text(index).font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(color.opacity(0.78))
                }
                Spacer(minLength: 14)
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.text)
                Text(detail).font(.system(size: 10)).foregroundStyle(Ink.muted)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5)
                HStack(spacing: 6) {
                    Text(action).font(.system(size: 10, weight: .semibold))
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    Spacer()
                }
                .foregroundStyle(color).padding(.top, 12)
            }
            .padding(15).frame(maxWidth: .infinity, minHeight: 174, alignment: .leading)
            .background(LinearGradient(colors: [fill.opacity(0.52), Ink.panel], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(hovering ? color.opacity(0.52) : Ink.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityHint(detail)
    }
}

struct ProfilePage: View {
    @ObservedObject var desk: Workspace
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 13) {
                    SymbolTile(symbol: "desktopcomputer", size: 45)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(desk.name).font(.title3.weight(.semibold))
                        Text("本机设备身份").foregroundStyle(Ink.muted)
                    }
                    Spacer()
                    Button { desk.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                        .buttonStyle(ActionStyle()).disabled(desk.refreshing)
                }
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("设备指纹").fontWeight(.semibold)
                        Text(desk.identity.isEmpty ? "尚未读取" : desk.identity)
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.muted).textSelection(.enabled)
                    }
                    Spacer()
                    CopyButton(value: desk.identity, label: "复制指纹")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("本机网络地址").fontWeight(.semibold)
                    Text(desk.addresses.isEmpty ? "当前仅支持本机回环连接" : desk.addresses.joined(separator: "  ·  "))
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.muted).textSelection(.enabled)
                }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading).surface()
            if let peer = desk.runs[.note].flatMap({ $0.active ? $0.peer : nil }) ?? desk.selected { ScreenLayout(desk: desk, peer: peer).id(peer) }
            HStack(spacing: 14) {
                SymbolTile(symbol: Flow.inbox.icon, color: Ink.green, fill: Ink.greenTint)
                VStack(alignment: .leading, spacing: 6) {
                    Text("接收目录").fontWeight(.semibold)
                    Text(desk.inboxURL.path).lineLimit(2).truncationMode(.middle).textSelection(.enabled).foregroundStyle(Ink.muted)
                }
                Spacer()
                if FileManager.default.fileExists(atPath: desk.inboxURL.path) {
                    Button("打开目录") { NSWorkspace.shared.open(desk.inboxURL) }.buttonStyle(ActionStyle())
                }
                Button("管理收件箱") { desk.open(.inbox) }.buttonStyle(ActionStyle())
            }.padding(20).surface()
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "本次运行")
                Toggle("收到文件后通知我（隐藏文件名）", isOn: Binding(get: { desk.notifyInbox }, set: desk.setInboxNotices))
                Toggle("显示菜单栏图标，关窗后保留文件收发", isOn: $desk.menuEnabled)
                Text("关窗时停止配对、便笺和剪贴板。可从菜单栏重新打开工作台或退出。").foregroundStyle(Ink.muted)
                Divider()
                Checkpoints(desk: desk).id(desk.profile)
                Divider()
                SectionTitle(text: "资料目录")
                Text(desk.profile.path).textSelection(.enabled).foregroundStyle(Ink.muted)
                Text("此目录含本机私钥，请妥善保管。可选择含 identity.json 的已有目录，沿用对应的身份和配对。")
                    .foregroundStyle(Ink.muted)
                HStack {
                    Button("在访达中打开") { NSWorkspace.shared.open(desk.profile) }.buttonStyle(ActionStyle())
                    Button("使用已有资料…") {
                        Panels.open(folder: true, title: "选择已有设备资料") { url in
                            desk.switchProfile(url) {
                                UserDefaults.standard.set(url.path, forKey: "profileDirectory")
                            }
                        }
                    }.buttonStyle(ActionStyle()).disabled(desk.busy || desk.refreshing || desk.forgetting != nil)
                }
                if desk.busy { Text("结束正在进行的操作后可切换资料。").font(.caption).foregroundStyle(Ink.muted) }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading).surface()
        }
    }
}

struct ServiceStatus: View {
    @ObservedObject var nearby: Nearby
    let peer: String
    let last: Date?
    var body: some View {
        HStack(spacing: 6) {
            if let item = nearby.inbox(peer) {
                Text("收件在线 · \(item.platform)").foregroundStyle(Ink.green)
            } else if nearby.enabled { Text("未发现收件服务").foregroundStyle(Ink.muted) }
            if let last { Text("最近活动 \(last.formatted(.relative(presentation: .numeric)))").foregroundStyle(Ink.muted) }
        }.font(.caption).lineLimit(1)
    }
}

private struct DiscoveryPanel: View {
    @ObservedObject var desk: Workspace
    @ObservedObject var nearby: Nearby
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("附近设备", isOn: Binding(get: { nearby.enabled }, set: desk.enableNearby)).toggleStyle(.switch)
                Spacer()
                if nearby.enabled { Button("重新查找") { desk.enableNearby(true); nearby.refresh() } }
            }
            Text(nearby.unavailable ? "搜索不可用，可手动输入地址。" : "开启后在局域网查找设备，并在等待配对或收件时广播本机名称和平台。")
                .font(.caption).foregroundStyle(Ink.muted)
            ForEach(nearby.devices.prefix(8)) { item in
                HStack {
                    Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(Ink.green)
                    Text(item.name).lineLimit(1)
                    Text(item.platform + (item.fingerprint.isEmpty ? " · 未配对" : " · 已配对")).foregroundStyle(Ink.muted)
                    Spacer()
                    if item.service == "pair" {
                        Button("选择配对地址") { desk.open(.pair, join: true, pairAddress: item.address) }
                    } else if desk.peers.contains(item.fingerprint) {
                        Button("发送文件") { desk.select(item.fingerprint); desk.open(.send) }
                    } else { Text("收件在线").foregroundStyle(Ink.muted) }
                }.font(.callout).help(item.addresses.joined(separator: "  "))
            }
        }.padding(14).surface()
    }
}

private struct Checkpoints: View {
    @ObservedObject var desk: Workspace
    @State private var job: PeerProcess?
    @State private var rows: [PeerEvent] = []
    @State private var choice: PeerEvent?
    @State private var hint = "清理仅移除本机的续传进度，保留源文件和已保存文件。"

    private func load(_ discard: PeerEvent? = nil) {
        guard job == nil else { return }
        rows = []
        hint = "正在读取…"
        var args = ["partials"]
        if let id = discard?.id, let revision = discard?.revision { args = ["discard", id, revision] }
        do {
            job = try PeerProcess(executable: desk.executable, arguments: [desk.profile.path, desk.name] + args) { event in
                if event.event == "partial", event.id != nil, event.revision != nil { rows.append(event) }
            } finished: { status in
                job = nil
                if status != 0 { hint = "检查点正在使用、已变化或不可用，请刷新。" }
                else if discard != nil { load() }
                else { hint = rows.isEmpty ? "暂无检查点" : "发送记录仅占用少量元数据，接收暂存为已写入的文件数据。" }
            }
        } catch { hint = "无法读取检查点。" }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                SectionTitle(text: "续传检查点")
                Spacer()
                Button("查看检查点") { load() }.buttonStyle(ActionStyle())
            }
            Text(hint).foregroundStyle(Ink.muted)
            ForEach(rows, id: \.id) { row in
                HStack {
                    Text(row.id?.hasPrefix("inc-") == true ? "接收暂存" : "发送记录")
                    Text(String((row.id ?? "").dropFirst(4).prefix(10))).monospaced()
                    Text(byteLabel(row.bytes ?? 0))
                    Spacer()
                    Button("清理") { choice = row }.buttonStyle(ActionStyle())
                }
            }
        }.disabled(job != nil)
            .alert("清理这项本地续传进度？", isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }), presenting: choice) { row in
                Button("清理", role: .destructive) { load(row) }
                Button("取消", role: .cancel) {}
            } message: { row in Text("保留源文件和已保存文件。\n" + (row.id ?? "")) }
            .onDisappear { job?.stop() }
    }
}
