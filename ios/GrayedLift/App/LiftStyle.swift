import SwiftUI

/// The content palette adapts to system appearance. Navigation and control materials stay native.
enum LiftStyle {
    static let canvas = pair(0xF6F5F1, 0x111112)
    static let paper = pair(0xFFFFFC, 0x1D1D1F)
    static let ink = pair(0x232324, 0xF7F5F1)
    static let muted = pair(0x66635F, 0xB4B1AC)
    static let tint = pair(0x29292B, 0xF2EFE8)
    static let onTint = pair(0xFFFFFF, 0x1B1B1D)
    static let accent = pair(0xAD4624, 0xFFA37D)
    static let accentWash = pair(0xFAE9DF, 0x452D25)
    static let complete = pair(0x32654D, 0x8AC8A4)
    static let field = pair(0xF1F0EC, 0x2C2C2F)
    static let edge = pair(0xE3E1DA, 0x353537)

    private static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

extension View {
    func liftCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        return background(LiftStyle.paper, in: shape)
            .overlay(shape.strokeBorder(LiftStyle.edge, lineWidth: 1).allowsHitTesting(false))
    }

    func liftForm() -> some View {
        scrollContentBackground(.hidden)
            .background(LiftStyle.canvas)
            .tint(LiftStyle.tint)
    }

    func liftCaption() -> some View {
        font(.caption.weight(.bold)).tracking(1.5).textCase(.uppercase)
    }
}

struct LiftHeading: View {
    let title: String
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 40

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: size, weight: .medium, design: .serif))
            .tracking(-1.1)
            .foregroundStyle(LiftStyle.ink)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LiftIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.title3.weight(.medium))
            .foregroundStyle(LiftStyle.tint)
            .frame(width: 44, height: 44)
            .background(LiftStyle.field, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityHidden(true)
    }
}
