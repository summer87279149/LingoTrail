import SwiftStreamingMarkdown
import SwiftUI
import UIKit

struct MarkdownAnswer: View {
    let markdown: String
    var onAddSelection: ((String) -> Void)? = nil
    var onAskFollowUp: ((String) -> Void)? = nil
    @State private var selectionBridge = MarkdownSelectionBridge()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let _ = selectionBridge.update(
            onAddSelection: onAddSelection,
            onAskFollowUp: onAskFollowUp
        )
        MarkdownView(text: markdown, config: config, listener: selectionBridge)
            .textSelection(.enabled)
            .tint(TrailStyle.accent)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var config: MarkdownRenderConfig {
        var items: [TextContextMenuItem] = []
        if onAddSelection != nil {
            items.append(TextContextMenuItem(id: "add-to-learning", title: "加入学习"))
        }
        if onAskFollowUp != nil {
            items.append(TextContextMenuItem(id: "ask-followup", title: "追问这词"))
        }
        return Self.makeConfig(menuItems: items, dynamicTypeSize: dynamicTypeSize)
    }

    private static func makeConfig(
        menuItems: [TextContextMenuItem],
        dynamicTypeSize: DynamicTypeSize
    ) -> MarkdownRenderConfig {
        let traitCollection = UITraitCollection(
            preferredContentSizeCategory: uiContentSizeCategory(from: dynamicTypeSize)
        )
        let body = streamingTextFonts(textStyle: .body, baseSize: 17, weight: .regular, traitCollection: traitCollection)
        let heading = streamingTextFonts(textStyle: .title3, baseSize: 20, weight: .semibold, traitCollection: traitCollection)
        let h1Font = streamingTextFonts(textStyle: .title1, baseSize: 26, weight: .semibold, traitCollection: traitCollection)
        let h2Font = streamingTextFonts(textStyle: .title2, baseSize: 22, weight: .semibold, traitCollection: traitCollection)
        let tableFont = streamingTextFonts(textStyle: .footnote, baseSize: 13, weight: .regular, traitCollection: traitCollection)
        let codeFont = scaledMonospacedFont(textStyle: .callout, baseSize: 15, traitCollection: traitCollection)
        let citationFont = uiFont(textStyle: .caption1, baseSize: 12, weight: .medium, traitCollection: traitCollection)
        let linkFont = uiFont(textStyle: .body, baseSize: 17, weight: .regular, traitCollection: traitCollection)

        let ink = TrailStyle.ink
        let menu: TextContextMenu? = menuItems.isEmpty
            ? nil
            : TextContextMenu(
                menuGroups: [
                    TextContextMenuGroup(
                        title: nil,
                        image: nil,
                        displayInline: true,
                        items: menuItems
                    )
                ]
            )
        return MarkdownRenderConfig(
            shouldAnimateText: false,
            blockQuoteStyle: .init(textFonts: body, textColor: .secondary),
            headingStyle: .init(
                h1Font: h1Font,
                h2Font: h2Font,
                h3Font: heading, h4Font: heading, h5Font: body, h6Font: body, textColor: ink
            ),
            orderedListStyle: .init(textFonts: body, textColor: ink),
            paragraphStyle: .init(textFonts: body, textColor: ink),
            tableStyle: .init(
                textFonts: tableFont,
                headerTextColor: ink, regularTextColor: ink,
                headerBackgroundColor: TrailStyle.surface,
                borderColor: .secondary.opacity(0.35), actionButtonColor: TrailStyle.accent
            ),
            inlineStyle: .init(
                boldTextColor: ink, linkTextFont: linkFont,
                linkTextColor: TrailStyle.accent,
                codeTextFont: codeFont,
                codeTextColor: ink, codeBackgroundColor: TrailStyle.surface,
                codeUnderlineColor: .secondary.opacity(0.35)
            ),
            textContextMenu: menu,
            citationConfig: .init(
                isEnabled: false,
                font: citationFont,
                textColor: TrailStyle.accent,
                backgroundColor: .clear
            )
        )
    }

    private static func streamingTextFonts(
        textStyle: UIFont.TextStyle,
        baseSize: CGFloat,
        weight: UIFont.Weight,
        traitCollection: UITraitCollection
    ) -> TextFonts {
        let normalFont = uiFont(textStyle: textStyle, baseSize: baseSize, weight: weight, traitCollection: traitCollection)
        let boldFont = uiFont(textStyle: textStyle, baseSize: baseSize, weight: .semibold, traitCollection: traitCollection)
        let italic = italicFont(from: normalFont)
        let boldItalic = italicFont(from: boldFont)
        return TextFonts(
            normal: normalFont,
            italic: italic,
            bold: boldFont,
            boldItalic: boldItalic,
            preferredLetterSpacing: nil,
            preferredLineHeight: normalFont.pointSize * 1.48
        )
    }

    private static func uiFont(
        textStyle: UIFont.TextStyle,
        baseSize: CGFloat,
        weight: UIFont.Weight,
        traitCollection: UITraitCollection
    ) -> UIFont {
        let baseFont = UIFont.systemFont(ofSize: baseSize, weight: weight)
        let roundedDescriptor = baseFont.fontDescriptor.withDesign(.rounded) ?? baseFont.fontDescriptor
        let rounded = UIFont(descriptor: roundedDescriptor, size: baseSize)
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: rounded, compatibleWith: traitCollection)
    }

    private static func scaledMonospacedFont(
        textStyle: UIFont.TextStyle,
        baseSize: CGFloat,
        traitCollection: UITraitCollection
    ) -> UIFont {
        let mono = UIFont.monospacedSystemFont(ofSize: baseSize, weight: .regular)
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: mono, compatibleWith: traitCollection)
    }

    private static func italicFont(from baseFont: UIFont) -> UIFont {
        guard let descriptor = baseFont.fontDescriptor.withSymbolicTraits(.traitItalic) else {
            return baseFont
        }
        return UIFont(descriptor: descriptor, size: baseFont.pointSize)
    }

    private static func uiContentSizeCategory(from dynamicTypeSize: DynamicTypeSize) -> UIContentSizeCategory {
        switch dynamicTypeSize {
        case .xSmall: .extraSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .extraLarge
        case .xxLarge: .extraExtraLarge
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility1: .accessibilityMedium
        case .accessibility2: .accessibilityLarge
        case .accessibility3: .accessibilityExtraLarge
        case .accessibility4: .accessibilityExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        @unknown default: .large
        }
    }
}

private final class MarkdownSelectionBridge: MarkdownListener, @unchecked Sendable {
    private let lock = NSLock()
    private var onAddSelection: ((String) -> Void)?
    private var onAskFollowUp: ((String) -> Void)?

    func update(
        onAddSelection: ((String) -> Void)?,
        onAskFollowUp: ((String) -> Void)?
    ) {
        lock.withLock {
            self.onAddSelection = onAddSelection
            self.onAskFollowUp = onAskFollowUp
        }
    }

    func onRender(markdown: RenderableDocument) async {}
    func onTableCopyTap(content: String) async {}
    func onTableDownloadTap(content: String) async {}
    func onContextMenuAppear(id: String, selectedContent: String) async {}

    func onContextMenuTap(id: String, selectedContent: String) async {
        let trimmed = selectedContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await invokeAction(id: id, selectedContent: trimmed)
    }

    @MainActor
    private func invokeAction(id: String, selectedContent: String) {
        let (addHandler, askHandler) = lock.withLock {
            (onAddSelection, onAskFollowUp)
        }
        switch id {
        case "add-to-learning":
            addHandler?(selectedContent)
        case "ask-followup":
            askHandler?(selectedContent)
        default:
            break
        }
    }
}

struct SelectableSourceTextView: UIViewRepresentable {
    enum Style {
        case headline
        case context
    }

    let text: String
    var style: Style = .headline
    var onAddSelection: ((String) -> Void)?
    var onAskFollowUp: ((String) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onAddSelection: onAddSelection, onAskFollowUp: onAskFollowUp)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = true
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.required, for: .vertical)
        textView.delegate = context.coordinator
        configure(textView)
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.onAddSelection = onAddSelection
        context.coordinator.onAskFollowUp = onAskFollowUp
        if uiView.text != text {
            configure(uiView)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize {
        let rawWidth = proposal.width
        let targetWidth: CGFloat
        if let rawWidth, rawWidth > 0, rawWidth.isFinite {
            targetWidth = rawWidth
        } else {
            let boundsWidth = uiView.bounds.width
            targetWidth = boundsWidth > 0 ? boundsWidth : 320
        }
        let fitted = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: targetWidth, height: ceil(fitted.height))
    }

    private func configure(_ textView: UITextView) {
        textView.text = text
        switch style {
        case .headline:
            let base = UIFont.preferredFont(forTextStyle: .title2)
            let serifDesc = base.fontDescriptor.withDesign(.serif)?.withSymbolicTraits(.traitBold)
                ?? base.fontDescriptor
            textView.font = UIFont(descriptor: serifDesc, size: 0)
            textView.textColor = UIColor(TrailStyle.ink)
            textView.accessibilityTraits = [.header, .staticText]
        case .context:
            textView.font = UIFont.preferredFont(forTextStyle: .subheadline)
            textView.textColor = UIColor.secondaryLabel
            textView.accessibilityTraits = [.staticText]
        }
        textView.accessibilityLabel = text
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onAddSelection: ((String) -> Void)?
        var onAskFollowUp: ((String) -> Void)?

        init(onAddSelection: ((String) -> Void)?, onAskFollowUp: ((String) -> Void)?) {
            self.onAddSelection = onAddSelection
            self.onAskFollowUp = onAskFollowUp
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard range.length > 0,
                  let fullText = textView.text,
                  let swiftRange = Range(range, in: fullText) else {
                return UIMenu(children: suggestedActions)
            }
            let selected = String(fullText[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selected.isEmpty else {
                return UIMenu(children: suggestedActions)
            }

            var customItems: [UIMenuElement] = []
            if let onAddSelection {
                customItems.append(UIAction(
                    title: "加入学习",
                    image: UIImage(systemName: "plus.circle")
                ) { _ in
                    textView.selectedRange = NSRange(location: 0, length: 0)
                    onAddSelection(selected)
                })
            }
            if let onAskFollowUp {
                customItems.append(UIAction(
                    title: "追问这词",
                    image: UIImage(systemName: "bubble.left.and.text.bubble.right")
                ) { _ in
                    textView.selectedRange = NSRange(location: 0, length: 0)
                    onAskFollowUp(selected)
                })
            }
            guard !customItems.isEmpty else {
                return UIMenu(children: suggestedActions)
            }
            let group = UIMenu(title: "", options: .displayInline, children: customItems)
            return UIMenu(children: [group] + suggestedActions)
        }
    }
}

struct TrailFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.init(width: maxWidth, height: nil))
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, min(maxWidth, currentX + size.width))
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? usedWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.init(width: bounds.width, height: nil))
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: .init(width: min(size.width, bounds.width), height: size.height)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
