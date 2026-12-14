import AppKit
import SwiftUI

struct HistoryPage: View {
    @ObservedObject var desk: Workspace
    @State private var query = ""
    @State private var kind: ActivityKind?
    @State private var result: Outcome?
    @State private var confirmClear = false

    private var filtered: [Activity] {
        desk.store.activities.filter { $0.matches(query, kind: kind, result: result) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
                TextField("搜索设备、文件或位置", text: $query).textFieldStyle(.plain)
                    .accessibilityLabel("搜索活动记录")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.muted) }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }.padding(11).surface()
            HStack(spacing: 10) {
                Picker("类型", selection: $kind) {
                    Text("全部类型").tag(Optional<ActivityKind>.none)
                    ForEach(ActivityKind.allCases, id: \.self) { value in Text(value.rawValue).tag(Optional(value)) }
                }.frame(width: 140)
                Picker("结果", selection: $result) {
                    Text("全部结果").tag(Optional<Outcome>.none)
                    ForEach(Outcome.allCases, id: \.self) { value in Text(value.label).tag(Optional(value)) }
                }.frame(width: 140)
                Text("\(filtered.count) 条").foregroundStyle(Ink.muted).monospacedDigit()
                Spacer()
                Button("清除当前结果") { confirmClear = true }.buttonStyle(.plain).foregroundStyle(Ink.danger)
                    .disabled(filtered.isEmpty)
            }
            ActivityRows(desk: desk, entries: filtered, filtered: !query.isEmpty || kind != nil || result != nil)
        }
        .alert("删除显示的活动记录？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("删除 \(filtered.count) 条记录", role: .destructive) {
                desk.removeActivities(Set(filtered.map(\.id)))
            }
        } message: {
            Text("只会删除活动记录，不会更改已发送或接收的文件。")
        }
    }
}

struct ActivityRows: View {
    @ObservedObject var desk: Workspace
    let entries: [Activity]
    var filtered = false

    var body: some View {
        if entries.isEmpty {
            EmptyRow(icon: filtered ? "magnifyingglass" : "clock", title: filtered ? "没有匹配的活动" : "还没有活动记录",
                     detail: filtered ? "试试其他关键词或筛选条件。" : "配对、发送文件和便笺操作会显示在这里。")
                .frame(maxWidth: .infinity).padding(.vertical, 18).surface()
        } else {
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    row(entry)
                    if entry.id != entries.last?.id { Rectangle().fill(Ink.line).frame(height: 1).padding(.leading, 54) }
                }
            }.padding(.horizontal, 13).surface()
        }
    }

    private func row(_ entry: Activity) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SymbolTile(symbol: symbol(entry), color: tint(entry), fill: tile(entry), size: 34)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(entry.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(entry.outcome.label).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(entry.outcome == .done ? Ink.green : entry.outcome == .failed ? Ink.danger : Ink.muted)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background((entry.outcome == .done ? Ink.greenTint : entry.outcome == .failed ? Ink.dangerTint : Ink.line), in: Capsule())
                }
                Text(entry.detail).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 8) {
                    Text(entry.date, style: .date)
                    Text(entry.date, style: .time)
                    if let path = entry.path { Text(path).lineLimit(1).truncationMode(.middle) }
                }.font(.system(size: 10)).foregroundStyle(Ink.muted.opacity(0.85))
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let path = entry.path, FileManager.default.fileExists(atPath: path) {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
                    Image(systemName: "folder").frame(width: 26, height: 26)
                }.buttonStyle(.plain).foregroundStyle(Ink.muted).help("在访达中显示文件")
                    .accessibilityLabel("在访达中显示文件")
            }
            if entry.sentName != nil {
                Button { desk.resend(entry) } label: { Image(systemName: "arrow.clockwise").frame(width: 26, height: 26) }
                    .buttonStyle(.plain).foregroundStyle(Ink.accent).help("重新发送此文件")
                    .accessibilityLabel("重新发送此文件")
                    .disabled(desk.busy || entry.peerID.map { !desk.peers.contains($0) } ?? true ||
                              entry.path.map { !FileManager.default.isReadableFile(atPath: $0) } ?? true)
            }
        }.padding(.vertical, 11)
    }

    private func symbol(_ item: Activity) -> String {
        if item.kind == .pairing { return item.outcome == .done ? "link" : "link.badge.plus" }
        if item.kind == .note { return "square.and.pencil" }
        return item.received == true ? "tray.and.arrow.down.fill" : "paperplane.fill"
    }
    private func tint(_ item: Activity) -> Color {
        item.outcome == .failed ? Ink.danger : item.kind == .file && item.received == true ? Ink.green : Ink.accent
    }
    private func tile(_ item: Activity) -> Color {
        item.outcome == .failed ? Ink.dangerTint : item.kind == .file && item.received == true ? Ink.greenTint : Ink.tint
    }
}

struct DeviceRow: View {
    @ObservedObject var desk: Workspace
    let peer: String
    let onRemove: () -> Void
    @State private var alias: String
    @State private var editingAlias = false
    @State private var copied = false

    init(desk: Workspace, peer: String, onRemove: @escaping () -> Void) {
        self.desk = desk
        self.peer = peer
        self.onRemove = onRemove
        _alias = State(initialValue: desk.store.devices[peer]?.alias ?? desk.store.devices[peer]?.name ?? "")
    }

    private var selected: Bool { desk.selected == peer }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "desktopcomputer", color: selected ? Ink.green : Ink.accent,
                           fill: selected ? Ink.greenTint : Ink.tint, size: 44)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(desk.label(peer)).font(.system(size: 15, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle).help(desk.label(peer))
                        if selected { StatusDot(text: "当前", color: Ink.green) }
                    }
                    ServiceStatus(nearby: desk.nearby, peer: peer, last: desk.store.activities.first { $0.peerID == peer && $0.outcome == .done }?.date)
                    Text(briefID(peer)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
                }
                Spacer()
                Button { alias = desk.store.devices[peer]?.alias ?? desk.store.devices[peer]?.name ?? ""; editingAlias = true } label: {
                    Label("备注", systemImage: "pencil")
                }.buttonStyle(ActionStyle()).help("为设备设置本机备注")
                Button { desk.select(peer) } label: {
                    Label(selected ? "当前设备" : "设为当前", systemImage: selected ? "checkmark.circle.fill" : "circle")
                }.buttonStyle(selected ? ActionStyle() : ActionStyle(primary: true))
                    .disabled(selected || desk.busy)
                Menu {
                    Button("复制设备指纹") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(peer, forType: .string); copied = true }
                    let address = desk.suggested(.send, peer: peer)
                    if !address.isEmpty {
                        Button("复制收件地址") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(address, forType: .string); copied = true }
                    }
                    Divider()
                    Button("移除配对…", role: .destructive, action: onRemove)
                } label: { Image(systemName: "ellipsis").frame(width: 30, height: 30) }
                    .menuStyle(.borderlessButton).help("更多设备操作")
            }
            HStack {
                Text(desk.store.devices[peer]?.host.isEmpty == false ? desk.store.devices[peer]!.host : "尚无可用地址")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted).textSelection(.enabled)
                Spacer()
                Button { desk.open(.send) } label: { Label("发送文件", systemImage: "paperplane") }
                    .buttonStyle(ActionStyle()).disabled(!selected || desk.busy)
                Button { desk.open(.note) } label: { Label("共享便笺", systemImage: "square.and.pencil") }
                    .buttonStyle(ActionStyle()).disabled(!selected || desk.busy)
            }
        }.padding(17).surface()
            .alert("设备备注", isPresented: $editingAlias) {
                TextField("设备名称", text: $alias)
                Button("取消", role: .cancel) {}
                Button("保存") { desk.rename(peer, to: alias) }
            } message: {
                Text("备注只保存在本机，不会修改对方的设备名称。")
            }
            .overlay(alignment: .bottomTrailing) {
                if copied { Text("已复制").font(.caption).padding(7).background(Ink.panel, in: Capsule()).padding(9).transition(.opacity) }
            }
            .onChange(of: copied) { value in if value { DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false } } }
    }
}
