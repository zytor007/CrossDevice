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
                TextField(L("ui.search_devices_files_or_locations"), text: $query).textFieldStyle(.plain)
                    .accessibilityLabel(L("ui.search_activity"))
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.muted) }
                        .buttonStyle(.plain).accessibilityLabel(L("ui.clear_search"))
                }
            }.padding(11).surface()
            HStack(spacing: 10) {
                Picker(L("ui.type"), selection: $kind) {
                    Text(L("ui.all_types")).tag(Optional<ActivityKind>.none)
                    ForEach(ActivityKind.allCases, id: \.self) { value in Text(value.label).tag(Optional(value)) }
                }.frame(width: 140)
                Picker(L("ui.result"), selection: $result) {
                    Text(L("ui.all_results")).tag(Optional<Outcome>.none)
                    ForEach(Outcome.allCases, id: \.self) { value in Text(value.label).tag(Optional(value)) }
                }.frame(width: 140)
                Text(L("ui.results", "\(filtered.count)")).foregroundStyle(Ink.muted).monospacedDigit()
                Spacer()
                Button(L("ui.clear_results")) { confirmClear = true }.buttonStyle(.plain).foregroundStyle(Ink.danger)
                    .disabled(filtered.isEmpty)
            }
            ActivityRows(desk: desk, entries: filtered, filtered: !query.isEmpty || kind != nil || result != nil)
        }
        .alert(L("ui.delete_the_activities_shown"), isPresented: $confirmClear) {
            Button(L("ui.cancel"), role: .cancel) {}
            Button(L("ui.delete_entries", "\(filtered.count)"), role: .destructive) {
                desk.removeActivities(Set(filtered.map(\.id)))
            }
        } message: {
            Text(L("ui.only_activity_entries_will_be_removed"))
        }
    }
}

struct ActivityRows: View {
    @ObservedObject var desk: Workspace
    let entries: [Activity]
    var filtered = false

    var body: some View {
        if entries.isEmpty {
            EmptyRow(icon: filtered ? "magnifyingglass" : "clock", title: filtered ? L("ui.no_matching_activity") : L("ui.no_activity_yet"),
                     detail: filtered ? L("ui.try_other_search_terms_or_filters") : L("ui.pairings_file_transfers_and_shared_notes"))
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
                }.buttonStyle(.plain).foregroundStyle(Ink.muted).help(L("ui.show_in_finder"))
                    .accessibilityLabel(L("ui.show_in_finder"))
            }
            if entry.sentName != nil {
                Button { desk.resend(entry) } label: { Image(systemName: "arrow.clockwise").frame(width: 26, height: 26) }
                    .buttonStyle(.plain).foregroundStyle(Ink.accent).help(L("ui.send_this_file_again"))
                    .accessibilityLabel(L("ui.send_this_file_again"))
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
                        if selected { StatusDot(text: L("ui.current"), color: Ink.green) }
                    }
                    ServiceStatus(nearby: desk.nearby, peer: peer, last: desk.store.activities.first { $0.peerID == peer && $0.outcome == .done }?.date)
                    Text(briefID(peer)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
                }
                Spacer()
                Button { alias = desk.store.devices[peer]?.alias ?? desk.store.devices[peer]?.name ?? ""; editingAlias = true } label: {
                    Label(L("ui.alias"), systemImage: "pencil")
                }.buttonStyle(ActionStyle()).help(L("ui.set_a_local_alias"))
                Button { desk.select(peer) } label: {
                    Label(selected ? L("ui.current_device") : L("ui.make_current"), systemImage: selected ? "checkmark.circle.fill" : "circle")
                }.buttonStyle(selected ? ActionStyle() : ActionStyle(primary: true))
                    .disabled(selected || desk.busy)
                Menu {
                    Button(L("ui.copy_fingerprint")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(peer, forType: .string); copied = true }
                    let address = desk.suggested(.send, peer: peer)
                    if !address.isEmpty {
                        Button(L("ui.copy_inbox_address")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(address, forType: .string); copied = true }
                    }
                    Divider()
                    Button(L("ui.unpair"), role: .destructive, action: onRemove)
                } label: { Image(systemName: "ellipsis").frame(width: 30, height: 30) }
                    .menuStyle(.borderlessButton).help(L("ui.more_device_actions"))
            }
            HStack {
                Text(desk.store.devices[peer]?.host.isEmpty == false ? desk.store.devices[peer]!.host : L("ui.no_address_available"))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted).textSelection(.enabled)
                Spacer()
                Button { desk.open(.send) } label: { Label(L("ui.send_files_2"), systemImage: "paperplane") }
                    .buttonStyle(ActionStyle()).disabled(!selected || desk.busy)
                Button { desk.open(.note) } label: { Label(L("ui.share_a_note"), systemImage: "square.and.pencil") }
                    .buttonStyle(ActionStyle()).disabled(!selected || desk.busy)
            }
        }.padding(17).surface()
            .alert(L("ui.device_alias"), isPresented: $editingAlias) {
                TextField(L("ui.device_name"), text: $alias)
                Button(L("ui.cancel"), role: .cancel) {}
                Button(L("ui.save")) { desk.rename(peer, to: alias) }
            } message: {
                Text(L("ui.an_alias_is_stored_here_the"))
            }
            .overlay(alignment: .bottomTrailing) {
                if copied { Text(L("ui.copied")).font(.caption).padding(7).background(Ink.panel, in: Capsule()).padding(9).transition(.opacity) }
            }
            .onChange(of: copied) { value in if value { DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false } } }
    }
}
