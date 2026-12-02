import SwiftUI
import UIKit

enum TrailStyle {
    static let paper = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let ink = Color.primary
    static let accent = Color(uiColor: .systemTeal)

    static let forest = Color(uiColor: UIColor { traits in
        let isHighContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return isHighContrast
                ? UIColor(red: 0.62, green: 0.94, blue: 0.88, alpha: 1)
                : UIColor(red: 0.49, green: 0.86, blue: 0.80, alpha: 1)
        }
        return isHighContrast
            ? UIColor(red: 0.04, green: 0.24, blue: 0.22, alpha: 1)
            : UIColor(red: 0.07, green: 0.34, blue: 0.31, alpha: 1)
    })

    static let lime = Color(uiColor: UIColor { traits in
        let isHighContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.14, green: 0.36, blue: 0.34, alpha: isHighContrast ? 0.95 : 0.78)
        }
        return UIColor(red: 0.78, green: 0.93, blue: 0.89, alpha: isHighContrast ? 1.0 : 0.92)
    })

    static let accentSoft = Color(uiColor: UIColor { traits in
        let isHighContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.11, green: 0.27, blue: 0.26, alpha: isHighContrast ? 0.85 : 0.62)
        }
        return UIColor(red: 0.86, green: 0.96, blue: 0.94, alpha: isHighContrast ? 0.95 : 0.78)
    })

    static let selectionFill = Color(uiColor: UIColor { traits in
        let isHighContrast = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.12, green: 0.31, blue: 0.29, alpha: isHighContrast ? 0.75 : 0.50)
        }
        return UIColor(red: 0.84, green: 0.95, blue: 0.93, alpha: isHighContrast ? 0.90 : 0.68)
    })

    static let primaryActionFill = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.08, green: 0.44, blue: 0.42, alpha: 1)
        }
        return UIColor(red: 0.06, green: 0.43, blue: 0.41, alpha: 1)
    })
}

struct TrailPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 14)
            .foregroundStyle(.white)
            .background(
                TrailStyle.primaryActionFill
                    .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.45),
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
    }
}

struct TrailCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(TrailStyle.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

struct FloatingCameraButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "camera.fill")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .contentShape(Circle())
                .glassEffect(.regular.tint(TrailStyle.primaryActionFill).interactive(), in: Circle())
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 5)
        .accessibilityLabel("拍照")
        .accessibilityIdentifier("open-capture")
    }
}

extension View {
    func trailCard() -> some View { modifier(TrailCard()) }
}
