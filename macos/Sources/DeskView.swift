import AppKit
import SwiftUI

struct DeskView: View {
    @ObservedObject var desk: Workspace
    @State private var showHelp = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Ink.line).frame(width: 1)
            VStack(spacing: 0) {
                header
                if let problem = desk.problem {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.circle")
                        Text(problem).textSelection(.enabled)
                        Spacer()
                        Button { desk.problem = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).accessibilityLabel("关闭提示")
                    }.font(.callout).foregroundStyle(Ink.danger).padding(12)
                        .background(Ink.dangerTint, in: RoundedRectangle(cornerRadius: 10))
                        .padding(.horizontal, 30).padding(.bottom, 10)
                }
                ScrollView {
                    Group {
                        switch desk.page {
                        case .home: HomePage(desk: desk)
                        case .devices: DevicesPage(desk: desk)
                        case .activity: HistoryPage(desk: desk)
                        case .settings: ProfilePage(desk: desk)
                        }
                    }.frame(maxWidth: 1060).padding(.horizontal, 30).padding(.bottom, 28)
                        .frame(maxWidth: .infinity)
                }.id(desk.page)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Ink.canvas)
        }
        .font(.system(size: 13)).foregroundStyle(Ink.text).tint(Ink.accent)
        .frame(minWidth: 860, minHeight: 610)
        .sheet(item: $desk.sheet) { FlowSheet(desk: desk, flow: $0).id($0) }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text(desk.page.rawValue).font(.system(size: 25, weight: .bold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if desk.page == .devices {
                Button { desk.open(.pair) } label: { Label("配对新设备", systemImage: "plus") }
                    .buttonStyle(ActionStyle(primary: true))
            } else if desk.page == .home {
                if desk.selected != nil {
                    Button { desk.open(.pair) } label: { Label("配对新设备", systemImage: "plus") }
                        .buttonStyle(.plain).foregroundStyle(Ink.accent)
                    Divider().frame(height: 16)
                }
                Button { showHelp.toggle() } label: {
                    Image(systemName: "questionmark.circle").font(.system(size: 17)).frame(width: 26, height: 30)
                }.buttonStyle(.plain).foregroundStyle(Ink.muted).help("协作指南").accessibilityLabel("协作指南")
                    .popover(isPresented: $showHelp, arrowEdge: .bottom) { Guide() }
            } else if desk.page == .activity {
                Text("仅在本机保留最近 100 条").font(.callout).foregroundStyle(Ink.muted)
            }
        }.frame(maxWidth: 1060, minHeight: 35).padding(.horizontal, 30).padding(.top, 23).padding(.bottom, 18)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                LinkMark()
                Text("CrossDevice").font(.system(size: 18, weight: .bold, design: .rounded))
            }.padding(.leading, 19).padding(.top, 24).padding(.bottom, 30)
            ForEach([Page.home, .devices, .activity]) { page in
                SideLink(page: page, desk: desk).padding(.horizontal, 12).padding(.bottom, 5)
            }
            if desk.busy {
                Text("正在进行").font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.muted)
                    .padding(.top, 23).padding(.bottom, 9).padding(.leading, 23)
                ForEach(Flow.allCases) { flow in
                    if let task = desk.runs[flow], task.active {
                        Button { desk.sheet = flow } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 8) {
                                    Image(systemName: flow.icon).frame(width: 17).foregroundStyle(flow.color)
                                    Text(task.title).lineLimit(1).font(.system(size: 12, weight: .medium))
                                    Spacer(minLength: 0)
                                }
                                if let amount = task.fraction {
                                    ProgressView(value: amount).controlSize(.small)
                                }
                            }.padding(.horizontal, 10).padding(.vertical, 9)
                                .background(Ink.panel.opacity(0.85), in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(.horizontal, 13).padding(.bottom, 6).help("查看" + flow.rawValue)
                    }
                }
            }
            Spacer(minLength: 16)
            Rectangle().fill(Ink.line).frame(height: 1).padding(.horizontal, 16)
            Button { desk.page = .settings } label: {
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer").font(.system(size: 17, weight: .medium))
                        .frame(width: 35, height: 35).foregroundStyle(Ink.accent).background(Ink.panel, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(desk.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        StatusDot(text: desk.identity.isEmpty ? (desk.refreshing ? "正在读取" : "身份未就绪") : "本机就绪",
                                  color: desk.identity.isEmpty ? Ink.orange : Ink.green)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "gearshape").font(.system(size: 14)).foregroundStyle(Ink.muted)
                }.padding(10).background(desk.page == .settings ? Ink.tint : .clear, in: RoundedRectangle(cornerRadius: 11))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).padding(10).help("本机资料与接收目录  ⌘,").accessibilityLabel("本机资料，\(desk.name)")
        }.frame(width: 192).background(Ink.side)
    }
}

private struct SideLink: View {
    let page: Page
    @ObservedObject var desk: Workspace
    @State private var hover = false
    private var active: Bool { page == desk.page }
    var body: some View {
        Button { desk.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.icon).symbolVariant(active ? .fill : .none)
                    .font(.system(size: 16, weight: .medium)).frame(width: 21)
                Text(page.rawValue).font(.system(size: 14, weight: active ? .semibold : .regular))
                Spacer(minLength: 1)
                if page == .devices, !desk.peers.isEmpty {
                    Text("\(desk.peers.count)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Ink.muted.opacity(0.12), in: Capsule())
                }
            }.padding(.horizontal, 13).frame(height: 41)
                .foregroundStyle(active ? Ink.accent : Ink.text)
                .background(active ? Ink.panel : hover ? Ink.panel.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(active ? 0.045 : 0), radius: 3, y: 1)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct HomePage: View {
    @ObservedObject var desk: Workspace
    @State private var dropping = false
    private var peer: String? { desk.selected }

    var body: some View {
        VStack(alignment: .leading, spacing: 23) {
            hero
            HStack(alignment: .top, spacing: 13) {
                ToolCard(desk: desk, flow: .send, detail: "可多选或拖入文件")
                ToolCard(desk: desk, flow: .inbox, detail: "开启后接收配对设备的文件")
                ToolCard(desk: desk, flow: .note, detail: "共享或加入一份文本便笺")
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionTitle(text: "最近活动")
                    Spacer()
                    Button { desk.page = .activity } label: {
                        HStack(spacing: 5) { Text("查看全部"); Image(systemName: "chevron.right").font(.caption) }
                    }.buttonStyle(.plain).foregroundStyle(Ink.accent).font(.system(size: 12, weight: .medium))
                }
                ActivityRows(desk: desk, entries: Array(desk.store.activities.prefix(3)), filtered: false)
            }
        }
    }

    private var hero: some View {
        let pairing = desk.runs[.pair]?.active == true
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: peer == nil ? "wifi" : "checkmark.shield")
                    Text(peer == nil ? "局域网协作" : "已配对 · 当前设备")
                    if let peer { Text(briefID(peer)).font(.system(size: 11, design: .monospaced)) }
                }.font(.system(size: 12, weight: .medium)).foregroundStyle(Color(rgb: 0xE1E6FF))
                Text(peer.map(desk.label) ?? "连接第一台设备")
                    .font(.system(size: 27, weight: .bold)).lineLimit(1).truncationMode(.middle)
                    .padding(.top, 8).help(peer.map(desk.label) ?? "连接第一台设备")
                Text(peer == nil ? "让两台设备接入同一网络，再分别核对配对码。" :
                        (desk.sending ? "可在侧栏查看队列进度和每个文件的保存结果。" : "拖入文件开始发送，或请对方开启收件箱。"))
                    .font(.system(size: 13)).foregroundStyle(Color(rgb: 0xF0F2FF)).padding(.top, 7).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 9) {
                    if pairing {
                        Button("查看配对进度") { desk.sheet = .pair }.buttonStyle(ActionStyle(onBlue: true))
                    } else if peer == nil {
                        Button { desk.open(.pair) } label: { Label("在本机等待", systemImage: "plus") }
                            .buttonStyle(ActionStyle(onBlue: true))
                        Button("连接对方") { desk.open(.pair, join: true) }.buttonStyle(ActionStyle(ghost: true))
                    } else {
                        Button {
                            if desk.sending || !desk.draft.isEmpty { desk.open(.send) }
                            else { Panels.files { desk.openSend($0) } }
                        } label: {
                            Label(desk.sending ? "查看进度" : (desk.draft.isEmpty ? "选择文件" : "继续发送"), systemImage: "paperplane")
                        }.buttonStyle(ActionStyle(onBlue: true))
                        Button(desk.peers.count > 1 ? "切换设备" : "设备详情") { desk.page = .devices }
                            .buttonStyle(ActionStyle(ghost: true))
                    }
                }.padding(.top, 19)
            }.frame(minWidth: 295, maxWidth: .infinity, alignment: .leading).padding(.leading, 26).foregroundStyle(.white)
            ConnectionArt(paired: peer != nil).frame(minWidth: 210, idealWidth: 316, maxWidth: 344)
                .padding(.trailing, 11)
        }.frame(height: 186).background(BannerBackground())
            .overlay {
                if dropping {
                    Label(desk.sending ? "请等本次发送结束" : "松开以添加文件", systemImage: "arrow.down.doc")
                        .font(.title3.weight(.semibold)).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .foregroundStyle(.white).background(Color(rgb: 0x454DB7).opacity(0.95), in: RoundedRectangle(cornerRadius: 19))
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !desk.sending, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
                desk.openSend(urls)
                return true
            } isTargeted: { dropping = $0 }
    }
}

private struct ToolCard: View {
    @ObservedObject var desk: Workspace
    let flow: Flow
    let detail: String
    @State private var hovering = false
    @State private var dropping = false

    var body: some View {
        let run = desk.runs[flow]
        let running = run?.active == true
        Button { desk.open(flow) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SymbolTile(symbol: flow.icon, color: flow.color, fill: flow.fill, size: 39)
                    Spacer()
                    if running { StatusDot(text: flow == .inbox ? "接收中" : "进行中", color: flow.color) }
                    else { Image(systemName: "arrow.up.right").foregroundStyle(hovering ? flow.color : Ink.muted).font(.system(size: 12)) }
                }
                Text(flow.rawValue).font(.system(size: 16, weight: .semibold)).padding(.top, 12)
                Text(dropping ? "松开以添加文件" : running ? (run?.detail.isEmpty == false ? run!.detail : run!.title) : detail)
                    .font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle).padding(.top, 5)
            }.padding(17).frame(maxWidth: .infinity, alignment: .topLeading).surface()
                .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(hovering || dropping ? flow.color : .clear, lineWidth: 1.5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }
            .dropDestination(for: URL.self) { files, _ in
                guard flow == .send, !desk.sending, !files.isEmpty, files.allSatisfy(\.isFileURL) else { return false }
                desk.openSend(files)
                return true
            } isTargeted: { dropping = flow == .send && !desk.sending && $0 }
    }
}

private struct Guide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SectionTitle(text: "协作指南")
            step(.pair, "一台设备等待，另一台选择「连接对方」。双方在 60 秒内输入另一台设备上的六位数字。")
            step(.send, "请对方开启收件箱。拖入或选择文件，核对收件设备和地址，确认发送后等待保存回执。")
            step(.note, "一台共享纯文本，另一台加入并申请交接。只有本次许可有效，编辑范围仅限这份便笺。")
            Divider()
            Text("搜不到设备时，确认两端在同一局域网，允许本地网络访问，或直接粘贴对方显示的地址。")
                .font(.callout).foregroundStyle(Ink.muted)
        }.padding(20).frame(width: 342).fixedSize(horizontal: false, vertical: true)
    }
    private func step(_ flow: Flow, _ description: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SymbolTile(symbol: flow.icon, color: flow.color, fill: flow.fill, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(flow.rawValue).fontWeight(.semibold)
                Text(description).foregroundStyle(Ink.muted).lineSpacing(2)
            }
        }
    }
}
