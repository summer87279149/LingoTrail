import SwiftUI
import UIKit

enum TrailStyle {
    static let paper = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.09, green: 0.12, blue: 0.11, alpha: 1)
            : UIColor(red: 0.98, green: 0.97, blue: 0.93, alpha: 1)
    })
    static let surface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.15, green: 0.19, blue: 0.17, alpha: 1)
            : UIColor(red: 1, green: 0.995, blue: 0.975, alpha: 1)
    })
    static let ink = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.90, green: 0.96, blue: 0.92, alpha: 1)
            : UIColor(red: 0.09, green: 0.19, blue: 0.15, alpha: 1)
    })
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.62, green: 0.84, blue: 0.72, alpha: 1)
            : UIColor(red: 0.13, green: 0.35, blue: 0.26, alpha: 1)
    })
    static let forest = Color(red: 0.10, green: 0.26, blue: 0.20)
    static let lime = Color(red: 0.88, green: 0.92, blue: 0.64)
}

struct TrailPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 14)
            .foregroundStyle(.white)
            .background(TrailStyle.forest.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5),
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
