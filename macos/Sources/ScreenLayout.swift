import AppKit
import SwiftUI

private struct LocalScreen: Identifiable, Encodable {
    let id: UInt32
    let name: String
    let width, height: Int
    let scale: Double
    let mm_w, mm_h: Double?
    let rotation: Int

    init?(_ screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        id = number.uint32Value
        name = screen.localizedName
        width = Int(screen.frame.width)
        height = Int(screen.frame.height)
        scale = screen.backingScaleFactor
        rotation = Int(CGDisplayRotation(id)) % 360
        let mm = CGDisplayScreenSize(id)
        mm_w = mm.width > 10 && mm.height > 10 ? mm.width : nil
        mm_h = mm.width > 10 && mm.height > 10 ? mm.height : nil
    }
    var description: String {
        let size = mm_w.flatMap { w in mm_h.map { " · \(Int(w)) × \(Int($0)) mm" } } ?? ""
        return "\(name) · \(width) × \(height) pt · \(scale)× · \(rotation)°" + size
    }
}

struct ScreenLayout: View {
    @ObservedObject var desk: Workspace
    let peer: String
    @State private var displays: [LocalScreen] = []
    @State private var selected: UInt32 = 0
    @State private var side = "right"
    @State private var dead = 8
    @State private var position = 50.0
    @State private var result = ""
    @State private var job: PeerProcess?
    @State private var offset = CGSize.zero
    private let directions = ["left", "top", "right", "bottom"]
    private var delta: CGSize {
        switch side {
        case "left": return CGSize(width: -128, height: 0)
        case "top": return CGSize(width: 0, height: -62)
        case "bottom": return CGSize(width: 0, height: 62)
        default: return CGSize(width: 128, height: 0)
        }
    }
    private func refresh() {
        displays = NSScreen.screens.compactMap(LocalScreen.init)
        if !displays.contains(where: { $0.id == selected }) { selected = displays.first?.id ?? 0 }
        result = ""
    }
    private func preview() {
        guard let source = displays.first(where: { $0.id == selected }), job == nil else { return }
        struct Sample: Encodable {
            let source: LocalScreen
            let side: String
            let dead, position: Int
        }
        do {
            let data = try JSONEncoder().encode(Sample(source: source, side: side, dead: dead, position: Int(position)))
            let args = [desk.profile.path, desk.name, "layout", peer, String(decoding: data, as: UTF8.self)]
            desk.savePlacement(peer, side: side, dead: dead)
            result = "正在计算…"
            job = try PeerProcess(executable: desk.executable, arguments: args) { event in
                guard event.event == "layout", event.fingerprint == peer else { return }
                if let xy = event.entry, xy.count == 2 { result = "预计落点 (\(xy[0]), \(xy[1]))" }
                else { result = "死区内，不交接" }
            } finished: { status in
                if status != 0 { result = "无法预览，请刷新设备" }
                job = nil
            }
        } catch { result = "无法预览此布局" }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("屏幕布局预览", systemImage: "rectangle.connected.to.line.below").font(.headline)
            Picker("本机显示器", selection: $selected) {
                ForEach(displays) { screen in Text(screen.description).tag(screen.id) }
            }
            Text("拖动对方屏幕，按同尺寸估算交接位置。仅预览，不控制系统指针。").font(.caption).foregroundStyle(Ink.muted)
            ZStack {
                tile("本机", Ink.muted)
                tile(desk.label(peer), Ink.green)
                    .offset(delta).offset(offset)
                    .gesture(DragGesture(coordinateSpace: .global).onChanged { offset = $0.translation }.onEnded { move in
                        let x = delta.width + move.translation.width
                        let y = delta.height + move.translation.height
                        side = abs(x) > abs(y) ? (x < 0 ? "left" : "right") : (y < 0 ? "top" : "bottom")
                        offset = .zero
                    })
            }.frame(maxWidth: .infinity).frame(height: 190).background(Ink.well, in: RoundedRectangle(cornerRadius: 10)).clipped()
            Group {
                HStack {
                    Picker("方向", selection: $side) {
                        ForEach(Array(directions.enumerated()), id: \.offset) { i, key in
                            Text(["左", "上", "右", "下"][i]).tag(key)
                        }
                    }.pickerStyle(.segmented)
                    Stepper("两端死区 \(dead)%", value: $dead, in: 0...40)
                }
                HStack {
                    Text("边缘 \(Int(position))%").monospacedDigit()
                    Slider(value: $position, in: 0...100, step: 1)
                    Button("保存并预览") { preview() }.buttonStyle(ActionStyle(primary: true))
                    Text(result).font(.caption).foregroundStyle(Ink.muted)
                }
            }.disabled(job != nil)
        }.padding(18).surface()
            .onAppear {
                refresh()
                let saved = desk.store.devices[peer]
                side = saved?.edge ?? "right"
                dead = saved?.deadZone ?? 8
            }
            .onChange(of: side) { _ in result = "" }
            .onChange(of: selected) { _ in result = "" }
            .onChange(of: position) { _ in result = "" }
            .onChange(of: dead) { _ in result = "" }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in refresh() }
            .onDisappear { job?.stop() }
    }
    private func tile(_ name: String, _ color: Color) -> some View {
        Text(name).font(.callout.weight(.semibold)).lineLimit(1).padding(.horizontal, 6)
            .frame(width: 116, height: 52).background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(color, lineWidth: 1.5))
    }
}
