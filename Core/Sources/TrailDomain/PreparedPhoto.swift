import Foundation

package struct PhotoWord: Sendable {
    package let blockIndex: Int
    package let range: NSRange
    package let box: ImageBox

    package init(blockIndex: Int, range: NSRange, box: ImageBox) {
        self.blockIndex = blockIndex
        self.range = range
        self.box = box
    }
}

package struct PreparedPhoto: Sendable {
    package let jpeg: Data
    package let width: Int
    package let height: Int
    package let blocks: [OCRBlock]
    package let words: [PhotoWord]
    package let recognitionFailed: Bool

    package init(jpeg: Data, width: Int, height: Int, blocks: [OCRBlock], words: [PhotoWord], recognitionFailed: Bool) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
        self.blocks = blocks
        self.words = words
        self.recognitionFailed = recognitionFailed
    }
}
