import Foundation
import SwiftUI

struct MarkdownAnswer: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                Text(block.attributed)
                    .font(block.font)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var blocks: [Block] {
        var output: [Block] = []
        var code: [String]? = nil
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("```") {
                if let lines = code {
                    output.append(Block(text: lines.joined(separator: "\n"), font: .system(.body, design: .monospaced), parse: false))
                    code = nil
                } else {
                    code = []
                }
            } else if code != nil {
                code?.append(line)
            } else if !line.isEmpty {
                let heading = line.prefix(while: { $0 == "#" }).count
                if heading > 0 && line.dropFirst(heading).first == " " {
                    output.append(Block(text: String(line.dropFirst(heading + 1)), font: heading == 1 ? .title3.weight(.semibold) : .headline))
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    output.append(Block(text: "• " + line.dropFirst(2), font: .body))
                } else if line.hasPrefix("> ") {
                    output.append(Block(text: String(line.dropFirst(2)), font: .body.italic()))
                } else {
                    output.append(Block(text: line, font: .body))
                }
            }
        }
        if let code, !code.isEmpty {
            output.append(Block(text: code.joined(separator: "\n"), font: .system(.body, design: .monospaced), parse: false))
        }
        return output
    }

    private struct Block {
        let text: String
        let font: Font
        var parse = true

        var attributed: AttributedString {
            guard parse, let formatted = try? AttributedString(markdown: text,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(text) }
            return formatted
        }
    }
}
