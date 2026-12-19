import AppKit
import SwiftUI

struct ScreenLayout: View {
    @ObservedObject var desk: Workspace
    let peer: String
    @State private var displays: [ScreenSample] = []
    @State private var source = 0
    @State private var target = 0
    @State private var side = "right"
    @State private var dead = 8
    @State private var position = 50.0
    @State private var shift = 0.0
    @State private var result = ""
    @State private var job: PeerProcess?
    @State private var dragOrigin: CGSize?
    private let directions = ["left", "top", "right", "bottom"]
    private var run: DeskRun? {
        guard let r = desk.runs[.note], r.active, !r.stopping, r.peer == peer else { return nil }
        return r
    }
    private var remote: [ScreenSample] { run?.remoteScreens ?? [] }
    private var route: ScreenRoute {
        ScreenRoute(revision: run?.revision ?? "", side: side, source: source, target: target,
                    offset: Int(shift), dead: dead, position: Int(position))
    }
    private func refresh() {
        displays = ScreenSample.current()
        let saved = desk.store.devices[peer]
        source = 0
        target = 0
        dragOrigin = nil
        side = "right"
        dead = 8
        shift = 0
        position = 50
        if let r = saved?.route, r.revision == route.revision, displays.indices.contains(r.source),
            (remote.isEmpty || remote.indices.contains(r.target)) {
            source = r.source
            target = r.target
            side = r.side
            shift = Double(r.offset)
            dead = r.dead
            position = Double(r.position)
        }
        result = ""
    }
    private func resetLayout() {
        desk.disableRoute(peer)
        source = 0
        target = 0
        side = "right"
        shift = 0
        position = 50
        dead = 8
    }
    private func caption(_ event: PeerEvent) -> String {
        guard let edge = event.usable, edge.count == 2 else {
            return L("ui.overlap_below_of_shorter_edge_reduce")
        }
        let range = String(format: L("ui.usable_edge_f_f"), edge[0], edge[1])
        if let xy = event.entry, xy.count == 2 {
            return L("ui.entry_2", "\(range)", "\(xy[0])", "\(xy[1])") + (event.estimated == true ? L("ui.estimated") : "")
        }
        return L("ui.preview_outside_range_2", "\(range)")
    }
    private func preview() {
        guard displays.indices.contains(source), job == nil else { return }
        let selection = route
        desk.applyRoute(peer, selection)
        if !remote.isEmpty { return }
        struct Sample: Encodable {
            let source: ScreenSample
            let side: String
            let dead, position, offset: Int
        }
        do {
            let data = try JSONEncoder().encode(Sample(source: displays[source], side: side, dead: dead, position: Int(position), offset: Int(shift)))
            let args = [desk.profile.path, desk.name, "layout", peer, String(decoding: data, as: UTF8.self)]
            result = L("ui.calculating")
            job = try PeerProcess(executable: desk.executable, arguments: args) { event in
                guard event.event == "layout", event.fingerprint == peer, route == selection else { return }
                result = caption(event)
            } finished: { status in
                if status != 0 { result = L("ui.cannot_preview_refresh_devices") }
                job = nil
            }
        } catch { result = L("ui.layout_preview_unavailable") }
    }
    private func layout(_ size: CGSize) -> LayoutPreview {
        LayoutPreview(displays.indices.contains(source) ? displays[source] : nil,
                      remote.indices.contains(target) ? remote[target] : nil, canvas: size)
    }

    private var canvas: some View {
        GeometryReader { geo in
            let layout = layout(geo.size)
            let delta = layout.delta(side, shift)
            let origin = layout.origin(delta)
            ZStack {
                tile(L("ui.local_2", "\(source + 1)"), Ink.muted, layout.local)
                tile("\(target + 1) · \(desk.label(peer))", Ink.green, layout.other)
                    .gesture(DragGesture(coordinateSpace: .global).onChanged { move in
                        let base = dragOrigin ?? delta
                        dragOrigin = base
                        let drop = CGSize(width: base.width + move.translation.width,
                                          height: base.height + move.translation.height)
                        let placement = layout.snap(drop, from: side)
                        side = placement.0
                        shift = placement.1
                    }.onEnded { _ in dragOrigin = nil })
                    .offset(delta)
                EdgeMarks(layout: layout, route: route).allowsHitTesting(false)
            }.frame(width: geo.size.width, height: geo.size.height).offset(origin)
        }.frame(height: 184).background(Ink.well, in: RoundedRectangle(cornerRadius: 10)).clipped()
    }
    private func selector(_ label: String, _ samples: [ScreenSample], _ choice: Binding<Int>) -> some View {
        HStack {
            Text(label)
            Menu {
                ForEach(samples.indices, id: \.self) { i in
                    Button("\(i+1) · " + samples[i].caption) { choice.wrappedValue = i }
                }
            } label: {
                HStack {
                    if samples.indices.contains(choice.wrappedValue) {
                        Text("\(choice.wrappedValue+1) · " + samples[choice.wrappedValue].caption)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    } else { Text(L("ui.no_displays")) }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                }.foregroundStyle(Ink.text).padding(.horizontal, 10).frame(height: 30).surface(radius: 6, fill: Ink.well)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).disabled(samples.isEmpty)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L("ui.screen_layout"), systemImage: "rectangle.connected.to.line.below").font(.headline)
                Spacer()
                if !remote.isEmpty {
                    Button(L("ui.end_exchange_and_session")) { desk.stop(.note) }.buttonStyle(ActionStyle())
                }
            }
            selector(L("ui.local"), displays, $source)
            if remote.isEmpty {
                Text(L("ui.assuming_equal_sizes_to_exchange_layouts"))
                    .font(.caption).foregroundStyle(Ink.muted)
            } else {
                selector(L("ui.peer"), remote, $target)
                Text(run?.action == .noteJoin ? L("ui.drag_the_peer_display_and_save") :
                        L("ui.drag_the_peer_display_to_preview"))
                    .font(.caption).foregroundStyle(Ink.muted)
            }
            Group {
                canvas
                HStack(spacing: 10) {
                    Text(L("ui.usable")).foregroundStyle(Ink.green)
                    Text(L("ui.dead_zone_2")).foregroundStyle(Ink.orange)
                    Text(L("ui.no_overlap")).foregroundStyle(Ink.muted)
                    Text(L("ui.entry_3")).foregroundStyle(Color.blue)
                    Spacer()
                    Button(L("ui.center")) { shift = 0 }
                    Button(L("ui.reset"), action: resetLayout)
                }.font(.caption)
                if run?.mappingPending != true && run?.mapping?.valid != true && result.isEmpty {
                    let edge = EdgePreview(layout(CGSize(width: 420, height: 184)), route)
                    Text(edge.hint).font(.caption.monospacedDigit()).foregroundStyle(edge.valid ? Ink.text : Ink.orange)
                }
                HStack {
                    Picker(L("ui.direction"), selection: $side) {
                        ForEach(Array(directions.enumerated()), id: \.offset) { i, key in
                            Text([L("ui.left_2"), L("ui.above_2"), L("ui.right_2"), L("ui.below_2")][i]).tag(key)
                        }
                    }.pickerStyle(.segmented)
                    Stepper(L("ui.dead_zone_3", "\(dead)"), value: $dead, in: 0...40)
                }
                HStack {
                    Text(L("ui.offset_2", "\(Int(shift))")).monospacedDigit()
                    Slider(value: $shift, in: -100...100, step: 1)
                    Text(L("ui.point_2", "\(Int(position))")).monospacedDigit()
                    Slider(value: $position, in: 0...100, step: 1)
                }
                HStack {
                    Button(remote.isEmpty || run?.action == .noteHost ? L("ui.save_preview") : L("ui.save_and_enable_edge")) { preview() }
                        .buttonStyle(ActionStyle(primary: true))
                    if run?.mappingPending == true {
                        Text(L("ui.checking_layout")).font(.caption).foregroundStyle(Ink.muted)
                        Button(L("ui.disable_edge")) { desk.disableRoute(peer) }
                    } else if let mapped = run?.mapping, mapped.valid == true {
                        Text(caption(mapped)).font(.caption)
                        if mapped.side != nil { Button(L("ui.disable_edge")) { desk.disableRoute(peer) } }
                    } else { Text(result).font(.caption).foregroundStyle(Ink.muted) }
                }
            }.disabled(job != nil || (!remote.isEmpty && run?.phase != "local"))
        }.padding(18).surface()
            .onAppear { refresh() }
            .onChange(of: run?.revision) { _ in refresh() }
            .onChange(of: route) { value in
                result = ""
                if value != desk.store.devices[peer]?.route { desk.disableRoute(peer) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in refresh() }
            .onDisappear { job?.stop() }
    }
    private func tile(_ name: String, _ color: Color, _ size: CGSize) -> some View {
        Text(name).font(.callout.weight(.semibold)).lineLimit(1).padding(.horizontal, 6)
            .minimumScaleFactor(0.7).frame(width: size.width, height: size.height).clipped().help(name)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(color, lineWidth: 1.5))
    }
}

private struct EdgeMarks: View {
    let layout: LayoutPreview
    let route: ScreenRoute

    var body: some View {
        let edge = EdgePreview(layout, route)
        let vertical = route.side == "left" || route.side == "right"
        let sign: Double = route.side == "left" || route.side == "top" ? -1 : 1
        let length = vertical ? layout.local.height : layout.local.width
        let normal = vertical ? layout.local.width : layout.local.height
        return Canvas { context, size in
            for remote in [false, true] {
                func point(_ t: Double) -> CGPoint {
                    let x = sign * (normal / 2 + (remote ? 8 : 0))
                    let y = (t - 0.5) * length
                    return CGPoint(x: size.width / 2 + (vertical ? x : y),
                                   y: size.height / 2 + (vertical ? y : x))
                }
                func line(_ a: Double, _ b: Double, _ color: Color) {
                    guard b > a else { return }
                    var path = Path()
                    path.move(to: point(a))
                    path.addLine(to: point(b))
                    context.stroke(path, with: .color(color), lineWidth: 4)
                }
                let from = remote ? edge.start : 0
                line(from, from + (remote ? edge.length : 1), Ink.muted)
                line(edge.lo, edge.hi, Ink.orange)
                if edge.valid { line(edge.usableLo, edge.usableHi, Ink.green) }
                if remote && edge.lands {
                    let p = point(edge.point)
                    let dot = Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
                    context.fill(dot, with: .color(.blue))
                    context.stroke(dot, with: .color(.white), lineWidth: 1.5)
                }
            }
        }
    }
}
