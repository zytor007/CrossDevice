import AppKit
import SwiftUI

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}
enum Ink {
    static let canvas = adaptive(0xF3F1E8, 0x141A1B)
    static let panel = adaptive(0xFCFBF6, 0x202829)
    static let side = adaptive(0x172426, 0x151D1F)
    static let sideSurface = adaptive(0x243234, 0x202B2D)
    static let sideSelected = adaptive(0x2D4142, 0x2A3F40)
    static let sideLine = adaptive(0x354547, 0x2F4142)
    static let sideText = adaptive(0xF2F7F3, 0xF2F7F3)
    static let sideMuted = adaptive(0xAAB9AE, 0xA5B8B0)
    static let sideAccent = adaptive(0xD6F16A, 0xC8EE5D)
    static let heroStart = adaptive(0x142326, 0x152326)
    static let heroMid = adaptive(0x1A3132, 0x1B393D)
    static let heroEnd = adaptive(0x28504D, 0x25585D)
    static let well = adaptive(0xEAEEE6, 0x273234)
    static let text = adaptive(0x202B2B, 0xF0F5F2)
    static let muted = adaptive(0x697674, 0xA8B6B2)
    static let line = adaptive(0xD9DED5, 0x394544)
    static let accent = adaptive(0x1C706B, 0x8AD8B0)
    static let solidAccent = adaptive(0x175B58, 0x175B58)
    static let tint = adaptive(0xE7F0E3, 0x263B3A)
    static let green = adaptive(0x207C57, 0x6CD9A3)
    static let greenTint = adaptive(0xE1F2E6, 0x233D33)
    static let orange = adaptive(0xB95C2E, 0xF5A879)
    static let orangeTint = adaptive(0xFBE9DD, 0x433126)
    static let danger = adaptive(0xB6394A, 0xFF9CA7)
    static let dangerTint = adaptive(0xFFF0F2, 0x49282E)

    private static func adaptive(_ day: UInt32, _ night: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

extension View {
    func surface(radius: CGFloat = 8, fill: Color = Ink.panel, border: Color = Ink.line) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(fill)).overlay(shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false))
    }
}

struct Hairline: View {
    @Environment(\.displayScale) private var scale
    var color: Color = Ink.line
    var body: some View { Rectangle().fill(color).frame(height: 1 / scale) }
}

struct ActionStyle: ButtonStyle {
    var primary = false
    var large = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: large ? 8 : 7, style: .continuous)
        let fill = primary ? Ink.solidAccent : Ink.panel
        return configuration.label
            .font(.system(size: large ? 14 : 13, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, large ? 18 : 13)
            .frame(minHeight: large ? 38 : 32)
            .foregroundStyle(primary ? .white : Ink.text)
            .background {
                shape.fill(fill)
                    .overlay(shape.fill(.linearGradient(colors: [.white.opacity(primary ? 0.105 : 0.025), .clear, .black.opacity(0.025)], startPoint: .top, endPoint: .bottom)))
                    .overlay(shape.strokeBorder(primary ? .black.opacity(0.07) : Ink.line))
                    .shadow(color: primary ? fill.opacity(0.17) : .black.opacity(0.055), radius: 2, y: 1)
            }
            .contentShape(shape)
            .brightness(configuration.isPressed ? -0.065 : 0)
            .opacity(enabled ? 1 : 0.45)
    }
}

struct IconButton: View {
    let icon: String
    let name: String
    var color: Color = Ink.muted
    var size: CGFloat = 15
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium))
                .frame(width: 29, height: 29)
                .foregroundStyle(hovering && enabled ? Ink.accent : color)
                .background(hovering && enabled ? Ink.tint : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }.help(name).accessibilityLabel(name)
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
            .background(RoundedRectangle(cornerRadius: 8).fill(fill))
            .accessibilityHidden(true)
    }
}

struct LinkMark: View {
    var body: some View {
        Image(systemName: "point.3.connected.trianglepath.dotted")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Ink.sideAccent)
            .frame(width: 30, height: 30)
            .accessibilityHidden(true)
    }
}

struct CopyButton: View {
    var value: String
    var label = L("ui.copy_address")
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(value, forType: .string)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Label(copied ? L("ui.copied") : label, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(ActionStyle()).disabled(value.isEmpty)
    }
}

struct EmptyRow: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        HStack(spacing: 13) {
            SymbolTile(symbol: icon, color: Ink.muted, fill: Ink.well, size: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
        }.padding(15)
    }
}

extension Flow {
    var color: Color {
        switch self {
        case .inbox: Ink.green
        case .note: Ink.orange
        default: Ink.accent
        }
    }

    var fill: Color {
        switch self {
        case .inbox: Ink.greenTint
        case .note: Ink.orangeTint
        default: Ink.tint
        }
    }
}

struct StatusDot: View {
    var text: String
    var color = Ink.green
    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
                .background(Circle().fill(color.opacity(0.13)).padding(-4))
            Text(text).font(.system(size: 11, weight: .medium))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }.foregroundStyle(color).accessibilityElement(children: .combine)
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }
}
