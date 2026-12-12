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
                Text("已配对 \(desk.peers.count) 台 · 连接时会重新验证身份").foregroundStyle(Ink.muted)
                Spacer()
                Button { desk.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(Ink.accent).disabled(desk.refreshing)
            }
            if desk.peers.isEmpty {
                VStack(spacing: 12) {
                    SymbolTile(symbol: "link", size: 54)
                    Text("添加协作设备").font(.title3.weight(.semibold))
                    Text("在同一网络的两台设备上打开 CrossDevice，一台等待，另一台连接。")
                        .foregroundStyle(Ink.muted)
                    HStack(spacing: 10) {
                        Button("在本机等待") { desk.open(.pair) }.buttonStyle(ActionStyle(primary: true))
                        Button("连接对方") { desk.open(.pair, join: true) }.buttonStyle(ActionStyle())
                    }.padding(.top, 6)
                }.padding(38).frame(maxWidth: .infinity).surface()
            }
            ForEach(desk.peers, id: \.self) { peer in
                DeviceRow(desk: desk, peer: peer) { removing = peer }
            }
        }.alert("移除这台设备的配对？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing) { peer in
            Button("取消", role: .cancel) {}
            Button("移除配对", role: .destructive) { desk.forget(peer) }
        } message: { peer in Text("移除「\(desk.label(peer))」会终止它对本机的访问。再次协作需要重新配对。") }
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
