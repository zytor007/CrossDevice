import AppKit
import SwiftUI

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}
enum Ink {
    static let canvas = adaptive(0xFBFCFE, 0x17191F)
    static let panel = adaptive(0xFFFFFF, 0x22252D)
    static let text = adaptive(0x20243A, 0xF4F5FF)
    static let muted = adaptive(0x636B81, 0xB1BBCC)
    static let line = adaptive(0xE2E5EE, 0x383C47)
    static let accent = adaptive(0x4855C5, 0xAEB7FF)
    static let tint = adaptive(0xE9ECFF, 0x323857)
    static let green = adaptive(0x187362, 0x7DDDC1)
    static let greenTint = adaptive(0xE2F4ED, 0x22463D)
    static let orange = adaptive(0x96522B, 0xFFC293)
    static let orangeTint = adaptive(0xFFF0DF, 0x4E382E)
    static let danger = adaptive(0xA83A48, 0xFFABB1)
    static let side = adaptive(0xF0F2F8, 0x1C1F27)
    static let dangerTint = adaptive(0xFFF0F1, 0x4F2C37)

    private static func adaptive(_ day: UInt32, _ night: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

struct Surface: ViewModifier {
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 15).fill(Ink.panel))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Ink.line, lineWidth: 1))
    }
}
extension View { func surface() -> some View { modifier(Surface()) } }

struct ActionStyle: ButtonStyle {
    var primary = false
    var onBlue = false
    var ghost = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 15).frame(minHeight: 35)
            .foregroundStyle(onBlue ? Color(rgb: 0x3946B2) : (primary || ghost ? .white : Ink.text))
            .background(RoundedRectangle(cornerRadius: 9).fill(onBlue ? Color.white : (ghost ? Color.white.opacity(0.11) : (primary ? Color(rgb: 0x505FD6) : Ink.panel))))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(ghost ? Color.white.opacity(0.35) : (primary || onBlue ? Color.clear : Ink.line)))
            .contentShape(RoundedRectangle(cornerRadius: 9))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct SymbolTile: View {
    let symbol: String
    var color = Ink.accent
    var fill = Ink.tint
    var size: CGFloat = 38
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(color).frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.29).fill(fill))
            .accessibilityHidden(true)
    }
}

struct LinkMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9).fill(LinearGradient(colors: [Color(rgb: 0x969FFF), Color(rgb: 0x596DE9)],
                                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "link").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
        }.frame(width: 34, height: 34).accessibilityHidden(true)
    }
}

struct CopyButton: View {
    var value: String
    var label = "复制"
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(value, forType: .string)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
        } label: {
            Label(copied ? "已复制" : label, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(ActionStyle()).disabled(value.isEmpty)
    }
}

struct EmptyRow: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        HStack(spacing: 14) {
            SymbolTile(symbol: icon, color: Ink.muted, fill: Ink.canvas, size: 42)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Ink.muted)
            }
            Spacer(minLength: 0)
        }.padding(20)
    }
}


extension Flow {
    var color: Color {
        switch self {
        case .inbox: return Ink.green
        case .note: return Ink.orange
        default: return Ink.accent
        }
    }
    var fill: Color {
        switch self {
        case .inbox: return Ink.greenTint
        case .note: return Ink.orangeTint
        default: return Ink.tint
        }
    }
}
struct StatusDot: View {
    var text: String
    var color = Ink.green
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 7, height: 7)
                .background(Circle().fill(color.opacity(0.12)).padding(-4))
            Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1)
        }.foregroundStyle(color).accessibilityElement(children: .combine)
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }
}

/// A vector illustration that scales with the window, including Retina displays.
struct ConnectionArt: View {
    let paired: Bool
    var body: some View {
        Canvas { context, size in
            let f = min(size.width / 344, size.height / 190)
            context.translateBy(x: (size.width - 344 * f) / 2, y: (size.height - 190 * f) / 2)
            context.scaleBy(x: f, y: f)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            func fill(_ path: Path, _ colors: [UInt32]) {
                let box = path.boundingRect
                context.fill(path, with: .linearGradient(Gradient(colors: colors.map(Color.init(rgb:))),
                    startPoint: p(box.minX, box.minY), endPoint: p(box.maxX, box.maxY)))
            }
            func panel(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ colors: [UInt32]) {
                fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r), colors)
            }
            func stroke(_ path: Path, width: CGFloat = 1, opacity: Double = 1, dash: [CGFloat] = []) {
                context.stroke(path, with: .color(.white.opacity(opacity)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash))
            }
            func screen(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, far: Bool) {
                panel(x, y + 2, w, h, 8, [0xC2CEFD, 0x899DF0])
                panel(x, y, w, h, 8, [0xFFFFFF, 0xD6DEFF])
                let area = Path(roundedRect: CGRect(x: x + 4, y: y + 4, width: w - 8, height: h - 8), cornerRadius: 5)
                fill(area, far ? [0x9897FC, 0xC1CDFF, 0xF9E1FF] : [0x7DD6FC, 0x89A2FE, 0xC3AAFF])
                context.drawLayer { layer in
                    layer.clip(to: area)
                    for n in 0...2 {
                        let i = CGFloat(n)
                        var wave = Path()
                        wave.move(to: p(x - 5, y + h * 0.48 + i * 13))
                        wave.addCurve(to: p(x + w + 4, y + 13 + i * 20),
                                      control1: p(x + w * 0.49, y + h * 1.08 + i * 5),
                                      control2: p(x + w * 0.58, y - 9 + i * 25))
                        wave.addLine(to: p(x + w + 4, y + h + 5))
                        wave.addLine(to: p(x - 5, y + h + 5))
                        wave.closeSubpath()
                        let palette: [UInt32] = far ? [0x938DFF, 0x747AF4, 0x585AD6] : [0x66BBF6, 0x677DF0, 0x5352D6]
                        layer.fill(wave, with: .color(Color(rgb: palette[n])))
                        layer.stroke(wave, with: .color(.white.opacity(0.28)), lineWidth: 1.1)
                    }
                }
            }
            var route = Path()
            route.move(to: p(59, 104))
            route.addCurve(to: p(257, 86), control1: p(29, -13), control2: p(181, 4))
            stroke(route, width: 1.7, opacity: 0.78, dash: [3, 6])
            context.addFilter(.shadow(color: Color(rgb: 0x222086).opacity(0.24), radius: 7, x: 0, y: 8))
            panel(227, 108, 29, 27, 3, [0x8D97E5, 0xDBE5FF])
            panel(209, 130, 65, 5, 3, [0xE2EDFF, 0xC4D0FD])
            screen(163, 34, 155, 83, far: true)
            panel(163, 106, 155, 12, 5, [0xEDF2FF, 0xB8C6F6])
            screen(38, 76, 130, 80, far: false)
            panel(23, 151, 160, 7, 4, [0xFFFFFF, 0xB8C7FE])
            panel(87, 151, 32, 3, 1.5, [0xACBAF4, 0x96A6F2])
            let disc = Path(ellipseIn: CGRect(x: 143, y: 74, width: 54, height: 54))
            fill(disc, [0x5E64EE, 0x443FBA])
            stroke(disc, width: 2, opacity: 0.95)
            var mark = Path()
            if paired {
                mark.addLines([p(155, 99), p(184, 88), p(174, 115), p(168, 105), p(155, 99)])
                stroke(mark, width: 2.5)
                stroke(Path { $0.addLines([p(168, 105), p(184, 88)]) }, width: 2.5)
            } else {
                mark.addLines([p(157, 96), p(182, 96), p(176, 90)])
                mark.move(to: p(182, 106))
                mark.addLine(to: p(157, 106))
                mark.addLine(to: p(163, 112))
                stroke(mark, width: 2.8)
            }
            for (x,y,r) in [(27,56,6), (288,150,5), (143,27,4), (312,24,3)] {
                let a = CGFloat(x), b = CGFloat(y), s = CGFloat(r)
                var star = Path()
                star.addLines([p(a - s, b), p(a + s, b)])
                star.move(to: p(a, b - s))
                star.addLine(to: p(a, b + s))
                stroke(star, width: 2.2, opacity: 0.88)
            }
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct BannerBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(rgb: 0x424CB3), Color(rgb: 0x5966DA), Color(rgb: 0x8886EE)],
                       startPoint: .leading, endPoint: .trailing)
            .overlay {
                Canvas { context, size in
                    let end = size.width
                    for i in 0..<13 {
                        let off = CGFloat(i) * 9
                        var path = Path()
                        path.move(to: CGPoint(x: end * 0.20 + off, y: size.height + 4))
                        path.addCurve(to: CGPoint(x: end + 12, y: 25 - off * 0.7),
                                      control1: CGPoint(x: end * 0.55, y: size.height + 24 - off),
                                      control2: CGPoint(x: end * 0.8 - off * 0.6, y: -30 + off * 2))
                        context.stroke(path, with: .color(.white.opacity(0.09)), lineWidth: 1)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 19))
    }
}

