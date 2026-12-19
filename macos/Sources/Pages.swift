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
        panel.prompt = L("ui.choose")
        panel.canChooseDirectories = folder
        panel.canCreateDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        present(panel, chosen: chosen)
    }
    static func files(chosen: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = L("ui.choose_files_to_send")
        panel.prompt = L("ui.add")
        panel.allowsMultipleSelection = true
        present(panel) { _ in chosen(panel.urls) }
    }
    static func newNote(chosen: @escaping (URL) -> Void) {
        let panel = NSSavePanel()
        panel.title = L("ui.new_shared_note")
        panel.nameFieldStringValue = L("ui.shared_note_txt")
        panel.allowedContentTypes = [.plainText]
        panel.prompt = L("ui.choose")
        present(panel, chosen: chosen)
    }
}

struct DevicesPage: View {
    @ObservedObject var desk: Workspace
    @State private var removing: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(desk.peers.isEmpty ? L("ui.confirm_both_codes_to_establish_trust") : L("ui.paired_devices_identity_checked_on_connection", "\(desk.peers.count)"),
                      systemImage: "checkmark.shield")
                    .foregroundStyle(desk.peers.isEmpty ? Ink.muted : Ink.green)
                Spacer()
                Button { desk.refresh() } label: { Label(L("ui.refresh"), systemImage: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(Ink.accent).disabled(desk.refreshing)
            }
            DiscoveryPanel(desk: desk, nearby: desk.nearby)
            if desk.peers.isEmpty {
                VStack(alignment: .leading, spacing: 15) {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("ui.add_another_device"))
                                .font(.system(size: 21, weight: .semibold, design: .rounded)).tracking(-0.4)
                            Text(L("ui.keep_both_devices_online_start_on"))
                                .font(.system(size: 11)).foregroundStyle(Ink.muted)
                        }
                        Spacer()
                    }
                    HStack(spacing: 12) {
                        PairingRouteCard(
                            index: "01",
                            title: L("ui.wait_on_this_device"),
                            detail: L("ui.start_on_this_mac_the_other"),
                            action: L("ui.wait_to_pair_2"),
                            symbol: "dot.radiowaves.left.and.right",
                            color: Ink.accent,
                            fill: Ink.tint
                        ) { desk.open(.pair) }
                        PairingRouteCard(
                            index: "02",
                            title: L("ui.connect_to_a_device"),
                            detail: L("ui.find_a_waiting_device_or_paste"),
                            action: L("ui.find_and_connect"),
                            symbol: "arrow.down.left",
                            color: Ink.green,
                            fill: Ink.greenTint
                        ) { desk.open(.pair, join: true) }
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "number.square.fill")
                            .font(.system(size: 14)).foregroundStyle(Ink.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("ui.check_both_six_digit_codes"))
                                .font(.system(size: 10, weight: .semibold))
                            Text(L("ui.confirm_only_the_digits_you_see"))
                                .font(.system(size: 9)).foregroundStyle(Ink.muted)
                        }
                        Spacer()
                        Text(L("ui.within_seconds"))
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
        }.alert(L("ui.unpair_this_device"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing) { peer in
            Button(L("ui.cancel"), role: .cancel) {}
            Button(L("ui.unpair_2"), role: .destructive) { desk.forget(peer) }
        } message: { peer in Text(L("ui.removing_ends_its_access_pair_again", "\(desk.label(peer))")) }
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
            Picker(L("language.title"), selection: Binding(get: { desk.languageChoice }, set: desk.changeLanguage)) {
                ForEach(L10n.choices, id: \.self) { value in Text(L10n.name(value)).tag(value) }
            }.frame(maxWidth: 380)
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 13) {
                    SymbolTile(symbol: "desktopcomputer", size: 45)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(desk.name).font(.title3.weight(.semibold))
                        Text(L("ui.device_identity")).foregroundStyle(Ink.muted)
                    }
                    Spacer()
                    Button { desk.refresh() } label: { Label(L("ui.refresh"), systemImage: "arrow.clockwise") }
                        .buttonStyle(ActionStyle()).disabled(desk.refreshing)
                }
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("ui.fingerprint")).fontWeight(.semibold)
                        Text(desk.identity.isEmpty ? L("ui.not_loaded") : desk.identity)
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.muted).textSelection(.enabled)
                    }
                    Spacer()
                    CopyButton(value: desk.identity, label: L("ui.copy_fingerprint_2"))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("ui.local_addresses")).fontWeight(.semibold)
                    Text(desk.addresses.isEmpty ? L("ui.only_loopback_connections_are_available") : desk.addresses.joined(separator: "  ·  "))
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.muted).textSelection(.enabled)
                }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading).surface()
            if let peer = desk.runs[.note].flatMap({ $0.active ? $0.peer : nil }) ?? desk.selected { ScreenLayout(desk: desk, peer: peer).id(peer) }
            HStack(spacing: 14) {
                SymbolTile(symbol: Flow.inbox.icon, color: Ink.green, fill: Ink.greenTint)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("ui.save_to_2")).fontWeight(.semibold)
                    Text(desk.inboxURL.path).lineLimit(2).truncationMode(.middle).textSelection(.enabled).foregroundStyle(Ink.muted)
                }
                Spacer()
                if FileManager.default.fileExists(atPath: desk.inboxURL.path) {
                    Button(L("ui.open_folder")) { NSWorkspace.shared.open(desk.inboxURL) }.buttonStyle(ActionStyle())
                }
                Button(L("ui.manage_inbox")) { desk.open(.inbox) }.buttonStyle(ActionStyle())
            }.padding(20).surface()
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: L("ui.this_session"))
                Toggle(L("ui.notify_me_when_files_arrive_hide"), isOn: Binding(get: { desk.notifyInbox }, set: desk.setInboxNotices))
                Toggle(L("ui.show_in_menu_bar_and_keep"), isOn: $desk.menuEnabled)
                Text(L("ui.closing_stops_pairing_notes_and_clipboard")).foregroundStyle(Ink.muted)
                Divider()
                Checkpoints(desk: desk).id(desk.profile)
                Divider()
                SectionTitle(text: L("ui.profile_folder"))
                Text(desk.profile.path).textSelection(.enabled).foregroundStyle(Ink.muted)
                Text(L("ui.keep_this_folder_private_to_reuse"))
                    .foregroundStyle(Ink.muted)
                HStack {
                    Button(L("ui.open_in_finder")) { NSWorkspace.shared.open(desk.profile) }.buttonStyle(ActionStyle())
                    Button(L("ui.use_existing_profile")) {
                        Panels.open(folder: true, title: L("ui.choose_an_existing_device_profile")) { url in
                            desk.switchProfile(url) {
                                UserDefaults.standard.set(url.path, forKey: "profileDirectory")
                            }
                        }
                    }.buttonStyle(ActionStyle()).disabled(desk.busy || desk.refreshing || desk.forgetting != nil)
                }
                if desk.busy { Text(L("ui.finish_active_tasks_before_switching_profiles")).font(.caption).foregroundStyle(Ink.muted) }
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
                Text(L("ui.inbox_online_2", "\(item.platform)")).foregroundStyle(Ink.green)
            } else if nearby.enabled { Text(L("ui.inbox_not_detected")).foregroundStyle(Ink.muted) }
            if let last { Text(L("ui.last_active", "\(last.formatted(.relative(presentation: .numeric).locale(L10n.locale)))")).foregroundStyle(Ink.muted) }
        }.font(.caption).lineLimit(1)
    }
}

private struct DiscoveryPanel: View {
    @ObservedObject var desk: Workspace
    @ObservedObject var nearby: Nearby
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle(L("ui.nearby_devices"), isOn: Binding(get: { nearby.enabled }, set: desk.enableNearby)).toggleStyle(.switch)
                Spacer()
                if nearby.enabled { Button(L("ui.search_again")) { desk.enableNearby(true); nearby.refresh() } }
            }
            Text(nearby.unavailable ? L("ui.discovery_unavailable_enter_the_address_manually") : L("ui.search_the_lan_and_announce_this"))
                .font(.caption).foregroundStyle(Ink.muted)
            ForEach(nearby.devices.prefix(8)) { item in
                HStack {
                    Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(Ink.green)
                    Text(item.name).lineLimit(1)
                    Text(item.platform + (item.fingerprint.isEmpty ? L("ui.unpaired_2") : L("ui.paired_3"))).foregroundStyle(Ink.muted)
                    Spacer()
                    if item.service == "pair" {
                        Button(L("ui.choose_pairing_address")) { desk.open(.pair, join: true, pairAddress: item.address) }
                    } else if desk.peers.contains(item.fingerprint) {
                        Button(L("ui.send_files_2")) { desk.select(item.fingerprint); desk.open(.send) }
                    } else { Text(L("ui.inbox_online")).foregroundStyle(Ink.muted) }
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
    @State private var hint = L("ui.clear_local_resume_progress_only_original")

    private func load(_ discard: PeerEvent? = nil) {
        guard job == nil else { return }
        rows = []
        hint = L("ui.loading_2")
        var args = ["partials"]
        if let id = discard?.id, let revision = discard?.revision { args = ["discard", id, revision] }
        do {
            job = try PeerProcess(executable: desk.executable, arguments: [desk.profile.path, desk.name] + args) { event in
                if event.event == "partial", event.id != nil, event.revision != nil { rows.append(event) }
            } finished: { status in
                job = nil
                if status != 0 { hint = L("ui.in_use_or_changed_refresh_and") }
                else if discard != nil { load() }
                else { hint = rows.isEmpty ? L("ui.no_checkpoints") : L("ui.sender_checkpoints_store_metadata_receiver_checkpoints") }
            }
        } catch { hint = L("ui.cannot_read_checkpoints") }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                SectionTitle(text: L("ui.transfer_checkpoints"))
                Spacer()
                Button(L("ui.check")) { load() }.buttonStyle(ActionStyle())
            }
            Text(hint).foregroundStyle(Ink.muted)
            ForEach(rows, id: \.id) { row in
                HStack {
                    Text(row.id?.hasPrefix("inc-") == true ? L("ui.incoming") : L("ui.outgoing_record"))
                    Text(String((row.id ?? "").dropFirst(4).prefix(10))).monospaced()
                    Text(byteLabel(row.bytes ?? 0))
                    Spacer()
                    Button(L("ui.discard")) { choice = row }.buttonStyle(ActionStyle())
                }
            }
        }.disabled(job != nil)
            .alert(L("ui.discard_this_local_checkpoint"), isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }), presenting: choice) { row in
                Button(L("ui.discard"), role: .destructive) { load(row) }
                Button(L("ui.cancel"), role: .cancel) {}
            } message: { row in Text(L("ui.keep_original_and_saved_files") + (row.id ?? "")) }
            .onDisappear { job?.stop() }
    }
}
