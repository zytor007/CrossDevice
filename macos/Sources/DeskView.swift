import AppKit
import SwiftUI

struct DeskView: View {
    @ObservedObject var desk: Workspace
    @State private var showHelp = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Hairline().frame(width: 1)
            VStack(spacing: 0) {
                header
                if let problem = desk.problem {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(problem).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        IconButton(icon: "xmark", name: L("ui.dismiss_2"), color: Ink.danger) { desk.problem = nil }
                    }
                    .font(.system(size: 12)).foregroundStyle(Ink.danger)
                    .padding(.horizontal, 13).padding(.vertical, 11)
                    .background(Ink.dangerTint, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 32).padding(.bottom, 12)
                }
                ScrollView {
                    Group {
                        switch desk.page {
                        case .home: HomePage(desk: desk)
                        case .devices: DevicesPage(desk: desk)
                        case .activity: HistoryPage(desk: desk)
                        case .clipboard: ClipboardPage(desk: desk)
                        case .settings: ProfilePage(desk: desk)
                        }
                    }
                    .frame(maxWidth: 1000, alignment: .leading)
                    .padding(.horizontal, 32).padding(.top, 21).padding(.bottom, 29)
                    .frame(maxWidth: .infinity, alignment: .top)
                }.scrollIndicators(.automatic).id(desk.page)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Ink.canvas)
        }
        .font(.system(size: 13)).foregroundStyle(Ink.text).tint(Ink.accent)
        .frame(minWidth: 860, minHeight: 610)
        .sheet(item: $desk.sheet) { FlowSheet(desk: desk, flow: $0).id($0) }
    }

    private var header: some View {
        HStack(spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: desk.page.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.accent)
                Text(desk.page.label).font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer()
            if desk.page == .home {
                if desk.selected != nil {
                    StatusDot(text: L("ui.secure_connection"), color: Ink.green)
                    Button { desk.refresh() } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .medium))
                    }.buttonStyle(.plain).foregroundStyle(Ink.muted).help(L("ui.refresh_devices")).disabled(desk.refreshing)
                    Button { desk.open(.pair) } label: { Label(L("ui.add_device"), systemImage: "plus") }
                        .buttonStyle(ActionStyle())
                } else {
                    Button { showHelp.toggle() } label: {
                        Label(L("ui.guide"), systemImage: "questionmark.circle")
                    }.buttonStyle(ActionStyle())
                        .popover(isPresented: $showHelp, arrowEdge: .bottom) { Guide().environment(\.locale, L10n.locale) }
                }
            } else if desk.page == .devices {
                Text(L("ui.devices_2", "\(desk.peers.count)")).font(.system(size: 12)).foregroundStyle(Ink.muted)
                Button { desk.open(.pair) } label: { Label(L("ui.add_device"), systemImage: "plus") }
                    .buttonStyle(ActionStyle(primary: true))
            } else if desk.page == .activity {
                Text(L("ui.stored_locally")).font(.system(size: 12)).foregroundStyle(Ink.muted)
            }
        }
        .frame(maxWidth: 1000, minHeight: 39)
        .padding(.horizontal, 32).padding(.top, 18).padding(.bottom, 13)
        .frame(maxWidth: .infinity)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                LinkMark()
                    .frame(width: 30, height: 30)
                    .background(LinearGradient(colors: [Ink.sideSelected, Ink.sideSurface], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 1) {
                    Text("CrossDevice").font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.sideText)
                    Text(L("ui.private_peer_to_peer")).font(.system(size: 10)).foregroundStyle(Ink.sideMuted)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 17).padding(.top, 19).padding(.bottom, 25)

            Text(L("ui.workspace_2")).font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.sideMuted)
                .padding(.leading, 20).padding(.bottom, 7)
            ForEach([Page.home, .devices, .clipboard, .activity]) { page in
                SideLink(page: page, desk: desk)
                    .padding(.horizontal, 9).padding(.bottom, 2)
            }

            Hairline(color: Ink.sideLine).padding(.horizontal, 15).padding(.top, 16).padding(.bottom, 14)
            HStack(spacing: 6) {
                Text(L("ui.shortcuts")).font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.sideMuted)
                Spacer()
                if desk.busy {
                    Circle().fill(Ink.green).frame(width: 6, height: 6)
                    Text(L("ui.active")).font(.system(size: 10)).foregroundStyle(Ink.green)
                }
            }.padding(.horizontal, 17).padding(.bottom, 8)
            ForEach([Flow.inbox, Flow.note], id: \.self) { flow in
                SidebarFlow(flow: flow, desk: desk)
            }

            if desk.busy {
                Hairline(color: Ink.sideLine).padding(.horizontal, 15).padding(.top, 14).padding(.bottom, 11)
                Text(L("ui.current_task")).font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.sideMuted)
                    .padding(.horizontal, 17).padding(.bottom, 6)
                ForEach(Flow.allCases) { flow in
                    if let task = desk.runs[flow], task.active {
                        TaskLink(flow: flow, task: task, desk: desk)
                    }
                }
            }

            Spacer(minLength: 10)
            Hairline(color: Ink.sideLine).padding(.horizontal, 15)
            Button { desk.page = .settings } label: {
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 34, height: 34)
                        .foregroundStyle(desk.identity.isEmpty ? Ink.orange : Ink.accent)
                        .background(desk.identity.isEmpty ? Ink.orangeTint : Ink.tint,
                                    in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(desk.name).font(.system(size: 11, weight: .medium))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.sideText)
                        StatusDot(
                            text: desk.identity.isEmpty ? (desk.refreshing ? L("ui.loading") : L("ui.identity_unavailable")) : L("ui.device_ready"),
                            color: desk.identity.isEmpty ? Ink.orange : Ink.green
                        )
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.sideMuted)
                }
                .padding(.horizontal, 12).padding(.vertical, 11)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .padding(.horizontal, 5).padding(.bottom, 5)
                .help(L("ui.manage_identity_network_addresses_and_inbox")).accessibilityLabel(L("ui.this_device_3", "\(desk.name)"))
        }
        .frame(width: 210)
        .background(Ink.side)
    }
}

private struct SideLink: View {
    let page: Page
    @ObservedObject var desk: Workspace
    @State private var hovering = false
    private var active: Bool { page == desk.page }
    var body: some View {
        Button {
            desk.page = page
            if page == .home { desk.refresh() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: page.icon).symbolVariant(active ? .fill : .none)
                    .font(.system(size: 13, weight: .medium)).frame(width: 17)
                Text(page.label).font(.system(size: 12, weight: active ? .semibold : .regular))
                Spacer(minLength: 0)
                if page == .devices, !desk.peers.isEmpty {
                    Text("\(desk.peers.count)").font(.system(size: 10, weight: .medium)).monospacedDigit()
                        .foregroundStyle(active ? Ink.sideAccent : Ink.sideMuted)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(active ? Ink.sideSelected : Ink.sideSurface, in: Capsule())
                } else if page == .activity, !desk.store.activities.isEmpty {
                    Text("\(desk.store.activities.count)").font(.system(size: 9, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Ink.sideMuted)
                }
            }
            .foregroundStyle(active ? Ink.sideAccent : Ink.sideText)
            .padding(.horizontal, 11).frame(height: 35)
            .background(active ? Ink.sideSelected : (hovering ? Ink.sideSurface : .clear),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(alignment: .leading) {
                if active { Capsule().fill(Ink.sideAccent).frame(width: 2.5, height: 17).padding(.leading, 1) }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct SidebarFlow: View {
    let flow: Flow
    @ObservedObject var desk: Workspace
    private var running: Bool { desk.runs[flow]?.active == true }
    var body: some View {
        Button { desk.open(flow) } label: {
            HStack(spacing: 9) {
                Image(systemName: running ? "circle.fill" : flow.icon)
                    .font(.system(size: running ? 6 : 12, weight: .medium))
                    .foregroundStyle(running ? Ink.green : flow.color)
                    .frame(width: 17)
                Text(flow.label).font(.system(size: 11, weight: .regular))
                Spacer(minLength: 2)
                if let run = desk.runs[flow], run.active, let progress = run.fraction {
                    ProgressView(value: progress).tint(flow.color).frame(width: 33)
                } else {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Ink.sideMuted)
                }
            }
            .padding(.horizontal, 18).frame(height: 31)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .foregroundStyle(Ink.sideText)
            .accessibilityLabel("\(flow.label)\(running ? L("ui.active_2") : "")")
    }
}

private struct TaskLink: View {
    let flow: Flow
    let task: DeskRun
    @ObservedObject var desk: Workspace
    var body: some View {
        Button { desk.sheet = flow } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: flow.icon).font(.system(size: 10, weight: .medium)).foregroundStyle(flow.color)
                    Text(task.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                if let amount = task.fraction { ProgressView(value: amount).tint(flow.color).controlSize(.mini) }
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(Ink.sideSurface, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 12).padding(.bottom, 4)
            .foregroundStyle(Ink.sideText)
            .help(L("ui.view_progress_for", "\(flow.label)"))
    }
}

struct HomePage: View {
    @ObservedObject var desk: Workspace

    private var paired: Bool { !desk.peers.isEmpty && !desk.identity.isEmpty }
    private var selected: String? { desk.selected }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if paired {
                pairedHeading
                devicePicker
                ConnectionStage(desk: desk)
                TransferDropCard(desk: desk)
                HStack(spacing: 12) {
                    HomeAction(desk: desk, flow: .inbox,
                              detail: desk.runs[.inbox]?.active == true ? L("ui.view_progress_and_save_location") : L("ui.enable_secure_receipt_on_this_mac"))
                    HomeAction(desk: desk, flow: .note,
                              detail: desk.runs[.note]?.active == true ? L("ui.return_to_session") : L("ui.edit_text_together_with_a_paired"))
                }
                ActivityPreview(desk: desk)
            } else {
                welcome
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pairedHeading: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                Text(L("ui.ready")).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Ink.green)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Ink.greenTint, in: Capsule())
                Text(L("ui.files_travel_only_between_the_devices"))
                    .font(.system(size: 11)).foregroundStyle(Ink.muted)
            }
            Text(L("ui.your_devices_connected"))
                .font(.system(size: 29, weight: .semibold, design: .rounded)).tracking(-1)
                .foregroundStyle(Ink.text).padding(.top, 2)
            Text(selected.map(desk.label) ?? L("ui.choose_a_device_to_send_files"))
                .font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1)
        }
        .padding(.bottom, 0)
    }

    private var devicePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("ui.devices")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.muted)
                Spacer()
                Text(L("ui.devices_3", "\(desk.peers.count)")).font(.system(size: 10)).foregroundStyle(Ink.muted)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(desk.peers, id: \.self) { peer in
                        PeerPill(peer: peer, desk: desk, isSelected: selected == peer)
                    }
                    Button { desk.open(.pair) } label: {
                        Label(L("ui.add"), systemImage: "plus").font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Ink.muted).padding(.horizontal, 11).frame(height: 34)
                            .background(Ink.well.opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Ink.line, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    }.buttonStyle(.plain)
                }
            }.scrollIndicators(.hidden)
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 15) {
            GeometryReader { geometry in
                ZStack {
                    RoundedRectangle(cornerRadius: 16).fill(
                        LinearGradient(colors: [Ink.heroStart, Ink.heroMid, Ink.heroEnd],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    Circle().fill(Ink.sideAccent.opacity(0.17)).frame(width: 260, height: 260)
                        .blur(radius: 48).offset(x: geometry.size.width * 0.34, y: 62)
                    DeviceGrid().padding(.leading, geometry.size.width * 0.38)
                        .opacity(0.58).clipShape(RoundedRectangle(cornerRadius: 16))
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 8) {
                                Image(systemName: "point.3.connected.trianglepath.dotted")
                                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.sideAccent)
                                Text("CROSSDEVICE  /  PRIVATE LINK")
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .tracking(1.2).foregroundStyle(.white.opacity(0.78))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(.white.opacity(0.085), in: Capsule())

                            Spacer(minLength: 10)
                            Text(desk.identity.isEmpty ? L("ui.set_up_this_device") : L("ui.work_across_your_devices"))
                                .font(.system(size: 30, weight: .semibold, design: .rounded))
                                .tracking(-0.8).lineSpacing(-1).foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(desk.identity.isEmpty ? L("ui.verify_this_device_s_identity_to")
                                                       : L("ui.send_files_and_notes_directly_to"))
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.72))
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 7)

                            HStack(spacing: 8) {
                                if !desk.identity.isEmpty {
                                    Button { desk.open(.pair) } label: {
                                        Label(L("ui.wait_for_a_device"), systemImage: "dot.radiowaves.left.and.right")
                                    }
                                    .buttonStyle(HeroActionStyle(primary: true))
                                    .help(L("ui.let_another_device_connect_to_this"))
                                    Button { desk.open(.pair, join: true) } label: {
                                        Label(L("ui.connect_2"), systemImage: "arrow.down.left")
                                    }
                                    .buttonStyle(HeroActionStyle(primary: false))
                                    .help(L("ui.search_nearby_or_enter_the_pairing"))
                                } else {
                                    Button { desk.refresh() } label: { Label(L("ui.retry"), systemImage: "arrow.clockwise") }
                                        .buttonStyle(HeroActionStyle(primary: true)).disabled(desk.refreshing)
                                    Button { desk.page = .settings } label: { Label(L("ui.check_profile"), systemImage: "laptopcomputer") }
                                        .buttonStyle(HeroActionStyle(primary: false))
                                }
                            }.padding(.top, 15)

                            Spacer(minLength: 8)
                            HStack(spacing: 7) {
                                Image(systemName: desk.identity.isEmpty ? "exclamationmark.shield" : "lock.shield.fill")
                                Text(desk.identity.isEmpty ? L("ui.device_identity_unavailable") : L("ui.verified_end_to_end_peer_to"))
                            }
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.66))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

                        WelcomeDevices(localName: desk.name)
                            .frame(width: max(190, geometry.size.width * 0.46), height: 225)
                            .clipped().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    }
                    .padding(.leading, 22).padding(.trailing, 15).padding(.vertical, 15)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.11), lineWidth: 1))
                .shadow(color: Ink.heroStart.opacity(0.19), radius: 18, x: 0, y: 10)
            }
            .frame(height: 270)
            .accessibilityElement(children: .contain)

            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text(L("ui.pair_once_then_pick_a_device"))
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text)
                    Spacer()
                    Label(L("ui.trusted_devices_only"), systemImage: "checkmark.shield")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.green)
                }
                HStack(spacing: 10) {
                    SetupStep(number: "01", title: L("ui.connect_3"), text: L("ui.one_device_waits_the_other_joins"))
                    Rectangle().fill(Ink.line).frame(width: 22, height: 1)
                    SetupStep(number: "02", title: L("ui.check_codes"), text: L("ui.enter_the_six_digits_on_the"))
                    Rectangle().fill(Ink.line).frame(width: 22, height: 1)
                    SetupStep(number: "03", title: L("ui.work_together"), text: L("ui.send_files_or_open_a_shared"))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
            .surface(radius: 12, fill: Ink.panel, border: Ink.line)
            ActivityPreview(desk: desk)
        }
        .padding(.top, 3)
    }
}

private struct SetupStep: View {
    let number: String
    let title: String
    let text: String
    var body: some View {
        HStack(spacing: 9) {
            Text(number).font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Ink.accent).frame(width: 27, height: 27)
                .background(Ink.tint, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 11, weight: .semibold))
                Text(text).font(.system(size: 9)).foregroundStyle(Ink.muted).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HeroActionStyle: ButtonStyle {
    var primary: Bool
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 13).frame(height: 36)
            .foregroundStyle(primary ? Color(rgb: 0x23301A) : .white)
            .background(primary ? Ink.sideAccent : Color.white.opacity(0.11),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(primary ? Ink.sideAccent : .white.opacity(0.22), lineWidth: 1))
            .brightness(configuration.isPressed ? -0.06 : 0)
            .opacity(enabled ? 1 : 0.52)
    }
}

private struct WelcomeDevices: View {
    let localName: String
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let laptopWidth = min(210, width * 0.57)
            let desktopWidth = min(176, width * 0.48)
            let height = geometry.size.height
            ZStack {
                Circle().fill(Ink.sideAccent.opacity(0.16)).frame(width: width * 0.57)
                    .blur(radius: 30).position(x: width * 0.57, y: height * 0.53)
                Ellipse().stroke(.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [2, 7]))
                    .frame(width: width * 0.95, height: height * 0.75)
                    .rotationEffect(.degrees(-14)).position(x: width * 0.54, y: height * 0.56)
                Ellipse().stroke(Ink.sideAccent.opacity(0.16), lineWidth: 1)
                    .frame(width: width * 0.72, height: height * 0.54)
                    .rotationEffect(.degrees(19)).position(x: width * 0.55, y: height * 0.57)

                Path { path in
                    path.move(to: CGPoint(x: width * 0.25, y: height * 0.70))
                    path.addCurve(to: CGPoint(x: width * 0.77, y: height * 0.42),
                                  control1: CGPoint(x: width * 0.43, y: height * 0.91),
                                  control2: CGPoint(x: width * 0.58, y: height * 0.26))
                }
                .stroke(LinearGradient(colors: [Ink.sideAccent.opacity(0.12), Ink.sideAccent.opacity(0.75), Ink.green.opacity(0.7)],
                                       startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 1.2, dash: [3, 5]))

                DeviceArt(kind: .laptop)
                    .frame(width: laptopWidth)
                    .position(x: width * 0.31, y: height * 0.65)
                    .shadow(color: .black.opacity(0.28), radius: 13, x: 0, y: 8)

                DeviceArt(kind: .desktop)
                    .frame(width: desktopWidth)
                    .position(x: width * 0.72, y: height * 0.42)
                    .shadow(color: .black.opacity(0.25), radius: 12, x: 0, y: 7)

                HeroDeviceTag(title: localName, symbol: "laptopcomputer")
                    .position(x: width * 0.27, y: height * 0.13)
                HeroDeviceTag(title: L("ui.other_device"), symbol: "desktopcomputer")
                    .position(x: width * 0.75, y: height * 0.11)

                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(rgb: 0x17383A))
                    .frame(width: 28, height: 28)
                    .background(.white, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.78), lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.25), radius: 9, y: 3)
                    .position(x: width * 0.52, y: height * 0.59)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.accessibilityHidden(true)
    }
}

private struct HeroDeviceTag: View {
    let title: String
    let symbol: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
            Text(title).font(.system(size: 9, weight: .medium)).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(.white.opacity(0.88))
        .padding(.horizontal, 9).frame(height: 23)
        .background(.white.opacity(0.105), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.13), lineWidth: 1))
    }
}

private struct TransferDropCard: View {
    @ObservedObject var desk: Workspace
    @State private var dropping = false
    private var sending: Bool { desk.runs[.send]?.active == true }

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: dropping ? "arrow.down.doc.fill" : "paperplane.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(dropping ? Ink.accent : Ink.sideAccent)
                .frame(width: 42, height: 42)
                .background(dropping ? Ink.tint : Ink.sideSelected, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 4) {
                Text(sending ? L("ui.transferring_files") : L("ui.quick_send"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text)
                Text(sending ? (desk.runs[.send]?.detail.isEmpty == false ? desk.runs[.send]!.detail : L("ui.view_transfer_progress"))
                            : L("ui.drop_or_select_files_your_originals"))
                    .font(.system(size: 10)).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if let peer = desk.selected {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(L("ui.send_to")).font(.system(size: 9)).foregroundStyle(Ink.muted)
                    Text(desk.label(peer)).font(.system(size: 10, weight: .medium)).lineLimit(1)
                }.padding(.trailing, 5)
            }
            Button {
                if sending { desk.open(.send) }
                else { Panels.files { desk.openSend($0) } }
            } label: {
                Label(sending ? L("ui.progress") : L("ui.choose_files_2"), systemImage: sending ? "arrow.up.right" : "plus")
            }
            .buttonStyle(ActionStyle(primary: true))
            .keyboardShortcut("o", modifiers: [.command])
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(dropping ? Ink.tint : Ink.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(dropping ? Ink.accent : Ink.line,
                          style: StrokeStyle(lineWidth: dropping ? 1.6 : 1, dash: dropping ? [] : [4, 5])))
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty, !sending else { return false }
            desk.openSend(files)
            return true
        } isTargeted: { dropping = $0 }
        .accessibilityElement(children: .contain)
    }
}

private struct PeerPill: View {
    let peer: String
    @ObservedObject var desk: Workspace
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        Button { desk.select(peer) } label: {
            HStack(spacing: 8) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? Ink.accent : Ink.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(desk.label(peer)).font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 143, alignment: .leading)
                    Text(isSelected ? L("ui.current_device") : L("ui.click_to_switch"))
                        .font(.system(size: 9)).foregroundStyle(Ink.muted)
                }
                if isSelected {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Ink.accent)
                }
            }
            .padding(.horizontal, 9).frame(height: 36)
            .background(isSelected ? Ink.tint : (hovering ? Ink.well : Ink.panel),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(isSelected ? Ink.accent.opacity(0.32) : Ink.line.opacity(0.8)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ConnectionStage: View {
    @ObservedObject var desk: Workspace
    private var peer: String? { desk.selected }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(LinearGradient(colors: [Ink.well, Ink.canvas, Ink.orangeTint.opacity(0.72)],
                                     startPoint: .leading, endPoint: .trailing))
            DeviceGrid().padding(.horizontal, 85).clipShape(RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 0) {
                endpoint(
                    icon: "laptopcomputer",
                    eyebrow: L("ui.local"),
                    title: desk.name,
                    subtitle: desk.addresses.first ?? L("ui.no_lan_address"),
                    isLocal: true
                )
                connection
                    .frame(width: 114)
                endpoint(
                    icon: "laptopcomputer.and.iphone",
                    eyebrow: L("ui.trusted_devices"),
                    title: peer.map(desk.label) ?? L("ui.choose_a_device"),
                    subtitle: peer.flatMap { desk.store.devices[$0]?.host }.flatMap { $0.isEmpty ? nil : $0 }
                        ?? L("ui.both_device_identities_verified"),
                    isLocal: false
                )
            }.padding(.horizontal, 18)
        }
        .frame(height: 126)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.line.opacity(0.86)))
        .accessibilityElement(children: .combine)
    }

    private func endpoint(icon: String, eyebrow: String, title: String, subtitle: String, isLocal: Bool) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: isLocal ? 22 : 20, weight: .regular))
                .foregroundStyle(isLocal ? Ink.accent : Ink.green)
                .frame(width: 49, height: 49)
                .background(isLocal ? Ink.tint : Ink.greenTint, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9)
                    .strokeBorder((isLocal ? Ink.accent : Ink.green).opacity(0.1)))
            VStack(alignment: .leading, spacing: 5) {
                Text(eyebrow).font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.muted)
                Text(title).font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).help(title)
                Text(subtitle).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var connection: some View {
        ZStack {
            HStack(spacing: 4) {
                ForEach(0..<7) { _ in
                    Capsule().fill(Ink.muted.opacity(0.42)).frame(height: 1)
                    Circle().fill(Ink.muted.opacity(0.5)).frame(width: 2, height: 2)
                }
            }.padding(.horizontal, 6)
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Ink.accent)
                .frame(width: 27, height: 27)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 1.4))
                .shadow(color: .black.opacity(0.09), radius: 4, y: 1)
        }.accessibilityHidden(true)
    }
}

private struct HomeAction: View {
    @ObservedObject var desk: Workspace
    let flow: Flow
    let detail: String
    @State private var hovering = false
    private var task: DeskRun? { desk.runs[flow] }
    private var active: Bool { task?.active == true }

    var body: some View {
        Button { desk.open(flow) } label: {
            HStack(spacing: 10) {
                SymbolTile(symbol: active ? "circle.inset.filled" : flow.icon,
                           color: flow.color, fill: flow.fill, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(flow.label).font(.system(size: 12, weight: .semibold))
                    Text(active ? (task?.detail.isEmpty == false ? task!.detail : task!.title) : detail)
                        .font(.system(size: 10)).foregroundStyle(Ink.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 3)
                Image(systemName: active ? "arrow.clockwise" : "arrow.up.right")
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(hovering ? flow.color : Ink.muted)
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 59)
            .background(hovering ? Ink.well.opacity(0.65) : Ink.panel,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(hovering ? flow.color.opacity(0.48) : Ink.line))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }
    }
}

private struct ActivityPreview: View {
    @ObservedObject var desk: Workspace
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("ui.recent_activity")).font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    desk.page = .activity
                } label: {
                    HStack(spacing: 4) {
                        Text(L("ui.all"))
                        Image(systemName: "arrow.right").font(.system(size: 9, weight: .medium))
                    }.font(.system(size: 10, weight: .medium))
                }.buttonStyle(.plain).foregroundStyle(Ink.accent)
            }
            ActivityRows(desk: desk, entries: Array(desk.store.activities.prefix(2)), filtered: false)
        }
    }
}

private struct Guide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("ui.getting_started")).font(.system(size: 14, weight: .semibold))
            step(.pair, L("ui.choose_wait_to_pair_on_one"))
            step(.send, L("ui.after_pairing_select_the_peer_enable"))
            step(.note, L("ui.share_a_utf_note_and_join"))
            Hairline()
            Text(L("ui.if_discovery_is_unavailable_enter_the"))
                .font(.system(size: 11)).foregroundStyle(Ink.muted).lineSpacing(3)
        }.padding(16).frame(width: 308).fixedSize(horizontal: false, vertical: true)
    }

    private func step(_ flow: Flow, _ description: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            SymbolTile(symbol: flow.icon, color: flow.color, fill: flow.fill, size: 29)
            Text(description).font(.system(size: 11)).foregroundStyle(Ink.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
