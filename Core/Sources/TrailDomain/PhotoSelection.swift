import CoreGraphics
import Foundation
import NaturalLanguage

package struct PhotoSelection: Sendable {
    package init(photo: PreparedPhoto) {
        self.photo = photo
    }

    package let photo: PreparedPhoto
    package private(set) var wordRange: ClosedRange<Int>?

    package mutating func select(_ first: Int, through last: Int? = nil) {
        let end = last ?? first
        wordRange = min(first, end)...max(first, end)
    }

    package func word(at point: CGPoint, tolerance: CGSize) -> Int? {
        photo.words.indices.filter { index in
            photo.words[index].box.rect
                .insetBy(dx: -tolerance.width, dy: -tolerance.height).contains(point)
        }.min { lhs, rhs in
            func distance(_ index: Int) -> Double {
                let rect = photo.words[index].box.rect
                return hypot(rect.midX - point.x, rect.midY - point.y)
            }
            return distance(lhs) < distance(rhs)
        }
    }

    package var selectedText: String {
        guard let wordRange else { return "" }
        let first = photo.words[wordRange.lowerBound]
        let last = photo.words[wordRange.upperBound]
        return (first.blockIndex...last.blockIndex).compactMap { index in
            let text = photo.blocks[index].text
            let start = index == first.blockIndex ? first.range.location : 0
            let end = index == last.blockIndex ? NSMaxRange(last.range) : text.utf16.count
            return Range(NSRange(location: start, length: end - start), in: text).map { String(text[$0]) }
        }.joined(separator: " ")
    }

    package var selectedBlockIds: [String] {
        guard let wordRange else { return [] }
        let first = photo.words[wordRange.lowerBound].blockIndex
        let last = photo.words[wordRange.upperBound].blockIndex
        return photo.blocks[first...last].map(\.id)
    }

    package var nearbyText: String? {
        guard let indexes = contextIndexes() else { return nil }
        return photo.blocks[indexes].map(\.text).joined(separator: "\n").nonBlank
    }

    package mutating func selectSentence() -> String? {
        guard let wordRange, let indexes = contextIndexes() else { return nil }
        let blocks = Array(photo.blocks[indexes])
        let paragraph = blocks.map(\.text).joined(separator: " ")
        var offset = 0
        var blockOffsets = [Int: Int]()
        for index in indexes {
            blockOffsets[index] = offset
            offset += photo.blocks[index].text.utf16.count + 1
        }

        let anchor = photo.words[wordRange.lowerBound]
        guard let start = blockOffsets[anchor.blockIndex] else { return nil }
        let target = start + anchor.range.location
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = paragraph
        let sentences = tokenizer.tokens(for: paragraph.startIndex..<paragraph.endIndex)
        guard let sentence = sentences.first(where: { NSLocationInRange(target, NSRange($0, in: paragraph)) })
        else { return nil }
        let sentenceRange = NSRange(sentence, in: paragraph)
        let words = photo.words.indices.filter { index in
            let word = photo.words[index]
            guard let offset = blockOffsets[word.blockIndex] else { return false }
            return NSLocationInRange(offset + word.range.location, sentenceRange)
        }
        if let first = words.first, let last = words.last {
            select(first, through: last)
        }
        return String(paragraph[sentence]).trimmed
    }

    private func contextIndexes() -> ClosedRange<Int>? {
        guard let wordRange else { return nil }
        var first = photo.words[wordRange.lowerBound].blockIndex
        var last = photo.words[wordRange.upperBound].blockIndex
        for _ in 0..<2 {
            if first > 0, adjacent(first - 1, first) { first -= 1 }
            if last + 1 < photo.blocks.count, adjacent(last, last + 1) { last += 1 }
        }
        return first...last
    }

    private func adjacent(_ upper: Int, _ lower: Int) -> Bool {
        let a = photo.blocks[upper].bbox.rect
        let b = photo.blocks[lower].bbox.rect
        let gap = b.minY - a.maxY
        let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        return b.midY > a.midY && gap >= -min(a.height, b.height) / 2
            && gap <= max(a.height, b.height) && overlap >= min(a.width, b.width) / 3
    }
}
