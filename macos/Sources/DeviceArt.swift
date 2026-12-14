import SwiftUI

/// Both devices share a baseline so the connection stays aligned at every size.
struct DeviceArt: View {
    enum Kind { case laptop, desktop }
    let kind: Kind

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 252, size.height / 164)
            context.translateBy(x: (size.width - 252 * scale) / 2, y: size.height - 164 * scale)
            context.scaleBy(x: scale, y: scale)
            let laptop = kind == .laptop
            let foot = CGRect(x: laptop ? 17 : 77, y: 149, width: laptop ? 218 : 98, height: 3)
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: 4))
                layer.fill(Path(ellipseIn: foot.insetBy(dx: -8, dy: -2)), with: .color(.black.opacity(0.2)))
            }
            context.fill(Path(ellipseIn: foot), with: .color(.black.opacity(0.24)))
            if laptop {
                context.metal(29, 24, 194, 126, 9, [0xB3B5BD, 0xFDFDFD, 0x878991, 0x484951])
                context.metal(30, 25, 192, 123, 8, [0x141519, 0x040407])
                Self.wallpaper(in: CGRect(x: 34, y: 29, width: 184, height: 115), cool: true, context: &context)
                context.metal(113, 26, 26, 8, 3, [0x090A0C, 0x090A0C])
                context.metal(125, 29.5, 2, 2, 1, [0x263144, 0x111720])
                let base = Path { path in
                    path.move(to: CGPoint(x: 7, y: 144))
                    path.addLine(to: CGPoint(x: 245, y: 144))
                    path.addQuadCurve(to: CGPoint(x: 234, y: 151), control: CGPoint(x: 245, y: 151))
                    path.addLine(to: CGPoint(x: 18, y: 151))
                    path.addQuadCurve(to: CGPoint(x: 7, y: 144), control: CGPoint(x: 7, y: 151))
                }
                context.polish(base, [0x838791, 0xFFFFFF, 0xDFE2E7, 0xBBBCC4, 0xEEF0F3, 0xFEFEFE, 0x767986], horizontal: true)
                context.polish(base, [0xFDFDFD, 0xE2E3E7, 0x505260], opacity: 0.57)
                context.metal(107, 144, 38, 3.5, 1.7, [0x757882, 0xB4B6BE, 0x9295A1], horizontal: true)
            } else {
                context.metal(105, 108, 42, 41, 2, [0x777B87, 0x969AA6, 0xDDE1E9, 0xBEC2C7, 0xF4F6FA])
                context.metal(91, 148, 70, 3, 1.5, [0xFBFCFE, 0xACAEB5, 0x797E84])
                context.metal(26, 4, 200, 119, 7.5, [0xCFD2D9, 0xF5F7F8, 0xB7BCC4], horizontal: true)
                context.metal(27, 5, 198, 117, 7, [0x1A1C21, 0x08090C])
                Self.wallpaper(in: CGRect(x: 32, y: 10, width: 188, height: 107), cool: false, context: &context)
                context.metal(125, 6.4, 2, 2, 1, [0x373A48, 0x10141D])
            }
        }.aspectRatio(252 / 164, contentMode: .fit)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private static func wallpaper(in rect: CGRect, cool: Bool, context: inout GraphicsContext) {
        context.drawLayer { layer in
            layer.clip(to: Path(roundedRect: rect, cornerRadius: cool ? 4 : 1))
            layer.translateBy(x: rect.minX, y: rect.minY)
            layer.scaleBy(x: rect.width / 188, y: rect.height / 110)
            let box = Path(CGRect(x: 0, y: 0, width: 188, height: 110))
            layer.polish(box, cool ? [0x9EECFE, 0x41CCF6, 0x0753D0] : [0xFFF0C4, 0xFF9F71, 0xE7456C])
            if !cool {
                layer.translateBy(x: 188, y: 0)
                layer.scaleBy(x: -1, y: 1)
            }
            func fold(_ y: CGFloat, _ peak: CGFloat, _ bend: CGFloat, _ end: CGFloat, _ colors: [UInt32]) {
                var path = Path()
                path.move(to: CGPoint(x: -2, y: y))
                path.addCurve(to: CGPoint(x: 190, y: end), control1: CGPoint(x: 79, y: peak), control2: CGPoint(x: 115, y: bend))
                path.addLine(to: CGPoint(x: 190, y: 112))
                path.addLine(to: CGPoint(x: -2, y: 112))
                path.closeSubpath()
                layer.fill(path, with: .linearGradient(Gradient(colors: colors.map(Color.init(rgb:))),
                    startPoint: CGPoint(x: 36, y: y - 15), endPoint: CGPoint(x: 128, y: end + 45)))
                layer.stroke(path, with: .color(.white.opacity(0.28)), lineWidth: 0.6)
            }
            fold(20, 118, -38, 8, cool ? [0x0E74F4, 0x489FFF, 0xB4FEFF] : [0xEB4D6C, 0xFF8D76, 0xFFF7B5])
            fold(38, 163, -30, 15, cool ? [0x1031A5, 0x1E7BEC, 0x37E2EB] : [0xA02761, 0xFC4554, 0xFFB843])
            fold(70, 138, -5, 22, cool ? [0x02174F, 0x052FB0, 0x2CCAFF] : [0x441977, 0xAB195F, 0xFE6350])
            fold(95, 108, 5, 41, cool ? [0x062BA4, 0x057BE5, 0xB4FCFF] : [0x322275, 0x953497, 0xFE7E81])
            fold(108, 100, 24, 65, cool ? [0x043484, 0x1CB5E9, 0x32FBC9] : [0x30226D, 0x8240A9, 0xFCA2B3])
        }
    }
}

private extension GraphicsContext {
    func metal(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ colors: [UInt32], horizontal: Bool = false) {
        polish(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius), colors, horizontal: horizontal)
    }

    func polish(_ path: Path, _ colors: [UInt32], horizontal: Bool = false, opacity: Double = 1) {
        let rect = path.boundingRect
        let gradient = Gradient(colors: colors.map { Color(rgb: $0).opacity(opacity) })
        fill(path, with: .linearGradient(gradient, startPoint: rect.origin,
            endPoint: CGPoint(x: horizontal ? rect.maxX : rect.minX, y: horizontal ? rect.minY : rect.maxY)))
    }
}

/// Fades the grid before the controls, keeping the controls on plain backgrounds.
struct DeviceGrid: View {
    var body: some View {
        Canvas { context, size in
            var dots = Path()
            for x in stride(from: size.width / 2, to: 0, by: -16) {
                for y in stride(from: CGFloat(6), to: size.height, by: 16) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.4, height: 1.4))
                    dots.addEllipse(in: CGRect(x: size.width - x, y: y, width: 1.4, height: 1.4))
                }
            }
            context.fill(dots, with: .color(Ink.muted.opacity(0.24)))
        }
        .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .leading, endPoint: .trailing))
        .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}
