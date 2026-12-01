import SwiftUI
import UIKit

enum TrailStyle {
    static let paper = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let ink = Color.primary
    static let accent = Color(uiColor: .systemTeal)
    static let forest = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.49, green: 0.83, blue: 0.77, alpha: 1)
            : UIColor(red: 0.09, green: 0.32, blue: 0.29, alpha: 1)
    })
    static let lime = Color(uiColor: .tertiarySystemFill)
}

struct TrailPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 14)
            .foregroundStyle(.white)
            .background(Color(red: 0.09, green: 0.32, blue: 0.29).opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5),
                        in: RoundedRectangle(cornerRadius: 15))
    }
}

struct TrailCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(16)
            .background(TrailStyle.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18).strokeBorder(TrailStyle.ink.opacity(0.09))
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func trailCard() -> some View { modifier(TrailCard()) }
}
