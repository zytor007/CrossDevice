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
    @State private var drag = CGSize.zero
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
        side = saved?.edge ?? "right"
        dead = saved?.deadZone ?? 8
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
    private func caption(_ event: PeerEvent) -> String {
        guard let edge = event.usable, edge.count == 2 else {
            return "重叠不足，边缘未启用。请减小偏移再保存。"
        }
        let range = String(format: "可交接 %.1f%%–%.1f%%", edge[0], edge[1])
        if let xy = event.entry, xy.count == 2 {
            return "\(range) · 落点 (\(xy[0]), \(xy[1]))" + (event.estimated == true ? " · 估算" : "")
        }
        return "\(range) · 试算点在范围外"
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
            result = "正在计算…"
            job = try PeerProcess(executable: desk.executable, arguments: args) { event in
                guard event.event == "layout", event.fingerprint == peer, route == selection else { return }
                result = caption(event)
            } finished: { status in
                if status != 0 { result = "无法预览，请刷新设备" }
                job = nil
            }
        } catch { result = "无法预览此布局" }
    }
    private var canvas: some View {
        GeometryReader { geo in
            let layout = LayoutPreview(displays.indices.contains(source) ? displays[source] : nil,
                                       remote.indices.contains(target) ? remote[target] : nil, canvas: geo.size)
            let delta = layout.delta(side, shift)
            let origin = layout.origin(delta)
            ZStack {
                tile("本机 \(source + 1)", Ink.muted, layout.local)
                tile("\(desk.label(peer)) · \(target + 1)", Ink.green, layout.other)
                    .offset(drag)
                    .gesture(DragGesture(coordinateSpace: .global).onChanged { drag = $0.translation }.onEnded { move in
                        let drop = CGSize(width: delta.width + move.translation.width,
                                          height: delta.height + move.translation.height)
                        let placement = layout.snap(drop, from: side)
                        side = placement.0
                        shift = placement.1
                        drag = .zero
                    })
                    .offset(delta)
            }.frame(width: geo.size.width, height: geo.size.height).offset(origin)
        }.frame(height: 206).background(Ink.well, in: RoundedRectangle(cornerRadius: 10)).clipped()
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
                    } else { Text("暂无显示器") }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                }.foregroundStyle(Ink.text).padding(.horizontal, 10).frame(height: 30).surface(radius: 6, fill: Ink.well)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).disabled(samples.isEmpty)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("屏幕布局", systemImage: "rectangle.connected.to.line.below").font(.headline)
                Spacer()
                if !remote.isEmpty {
                    Button("停止交换并结束会话") { desk.stop(.note) }.buttonStyle(ActionStyle())
                }
            }
            selector("本机", displays, $source)
            if remote.isEmpty {
                Text("未交换布局或对方版本较旧，按同尺寸估算。双方可在协作便笺中勾选本次交换。")
                    .font(.caption).foregroundStyle(Ink.muted)
            } else {
                selector("对端", remote, $target)
                Text(run?.action == .noteJoin ? "拖动对端屏幕并保存。在输入面板移到彩色边缘申请交接，Esc 收回。" :
                        "拖动对端屏幕预览。由加入方设置输入面板边缘，交接仍需你逐次批准。")
                    .font(.caption).foregroundStyle(Ink.muted)
            }
            Group {
                canvas
                HStack {
                    Picker("方向", selection: $side) {
                        ForEach(Array(directions.enumerated()), id: \.offset) { i, key in
                            Text(["左", "上", "右", "下"][i]).tag(key)
                        }
                    }.pickerStyle(.segmented)
                    Stepper("两端死区 \(dead)%", value: $dead, in: 0...40)
                }
                HStack {
                    Text("偏移 \(Int(shift))%").monospacedDigit()
                    Slider(value: $shift, in: -100...100, step: 1)
                    Text("边缘 \(Int(position))%").monospacedDigit()
                    Slider(value: $position, in: 0...100, step: 1)
                }
                HStack {
                    Button(remote.isEmpty || run?.action == .noteHost ? "保存并预览" : "保存并启用边缘") { preview() }
                        .buttonStyle(ActionStyle(primary: true))
                    if run?.mappingPending == true {
                        Text("正在确认布局…").font(.caption).foregroundStyle(Ink.muted)
                        Button("停用边缘") { desk.disableRoute(peer) }
                    } else if let mapped = run?.mapping, mapped.valid == true {
                        Text(caption(mapped)).font(.caption)
                        if mapped.side != nil { Button("停用边缘") { desk.disableRoute(peer) } }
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
