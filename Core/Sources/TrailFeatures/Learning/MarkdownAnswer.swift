import SwiftStreamingMarkdown
import SwiftUI
import UIKit

struct MarkdownAnswer: View {
    let markdown: String

    var body: some View {
        MarkdownView(text: markdown, config: Self.sharedConfig, listener: nil)
            .tint(TrailStyle.accent)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let sharedConfig: MarkdownRenderConfig = {
        let body = streamingTextFonts(size: 16, weight: .regular)
        let heading = streamingTextFonts(size: 22, weight: .semibold)
        let ink = TrailStyle.ink
        return MarkdownRenderConfig(
            shouldAnimateText: false,
            blockQuoteStyle: .init(textFonts: body, textColor: .secondary),
            headingStyle: .init(
                h1Font: streamingTextFonts(size: 28, weight: .semibold),
                h2Font: streamingTextFonts(size: 23, weight: .semibold),
                h3Font: heading, h4Font: heading, h5Font: body, h6Font: body, textColor: ink
            ),
            orderedListStyle: .init(textFonts: body, textColor: ink),
            paragraphStyle: .init(textFonts: body, textColor: ink),
            tableStyle: .init(
                textFonts: streamingTextFonts(size: 12, weight: .regular),
                headerTextColor: ink, regularTextColor: ink,
                headerBackgroundColor: TrailStyle.surface,
                borderColor: .secondary.opacity(0.35), actionButtonColor: TrailStyle.accent
            ),
            inlineStyle: .init(
                boldTextColor: ink, linkTextFont: uiFont(size: 16, weight: .regular),
                linkTextColor: TrailStyle.accent,
                codeTextFont: .monospacedSystemFont(ofSize: 14, weight: .regular),
                codeTextColor: ink, codeBackgroundColor: TrailStyle.surface,
                codeUnderlineColor: .secondary.opacity(0.35)
            ),
            citationConfig: .init(isEnabled: false, font: uiFont(size: 12, weight: .medium),
                                  textColor: TrailStyle.accent, backgroundColor: .clear)
        )
    }()

    private static func streamingTextFonts(size: CGFloat, weight: UIFont.Weight) -> TextFonts {
        TextFonts(
            normal: uiFont(size: size, weight: weight),
            italic: italicFont(size: size, weight: weight),
            bold: uiFont(size: size, weight: .semibold),
            boldItalic: italicFont(size: size, weight: .semibold),
            preferredLetterSpacing: nil,
            preferredLineHeight: size * 1.45
        )
    }

    private static func uiFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let baseFont = UIFont.systemFont(ofSize: size, weight: weight)
        let roundedDescriptor = baseFont.fontDescriptor.withDesign(.rounded)
            ?? baseFont.fontDescriptor
        return UIFont(descriptor: roundedDescriptor, size: size)
    }

    private static func italicFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let baseFont = uiFont(size: size, weight: weight)
        guard let descriptor = baseFont.fontDescriptor.withSymbolicTraits(.traitItalic) else {
            return baseFont
        }
        return UIFont(descriptor: descriptor, size: size)
    }
}
