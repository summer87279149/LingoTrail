import CoreGraphics
import Foundation
import ImageIO
import NaturalLanguage
import UniformTypeIdentifiers
import Vision

import TrailDomain

package enum PhotoRecognition {
    package static let maxLongSide = 1280
    private static let maxCropSourceSide = 2560
    package static let primaryJPEGQuality = 0.7

    @concurrent
    package static func prepare(_ data: Data, crop: CGRect? = nil, useVision: Bool = true) async throws -> PreparedPhoto {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              var image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: crop == nil ? maxLongSide : maxCropSourceSide
              ] as CFDictionary) else {
            throw TrailError.message("这张照片打不开，请换一张。")
        }

        if let crop {
            let rect = CGRect(x: crop.minX * Double(image.width), y: crop.minY * Double(image.height),
                              width: crop.width * Double(image.width), height: crop.height * Double(image.height))
            guard let cropped = image.cropping(to: rect.integral), min(cropped.width, cropped.height) >= 16 else {
                throw TrailError.message("裁剪范围太小，请重新选择。")
            }
            image = cropped
        }

        var jpeg: Data?
        while min(image.width, image.height) >= 1 {
            try Task.checkCancellation()
            let longSide = max(image.width, image.height)
            if longSide <= maxLongSide {
                for quality in [primaryJPEGQuality, 0.56, 0.42] {
                    let output = NSMutableData()
                    guard let writer = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
                    else { break }
                    CGImageDestinationAddImage(writer, image, [
                        kCGImageDestinationLossyCompressionQuality: quality
                    ] as CFDictionary)
                    if CGImageDestinationFinalize(writer), output.length <= 8 * 1024 * 1024 {
                        jpeg = output as Data
                        break
                    }
                }
                if jpeg != nil { break }
            }
            let scale = min(Double(maxLongSide) / Double(longSide), 0.8)
            let width = max(1, Int(Double(image.width) * scale))
            let height = max(1, Int(Double(image.height) * scale))
            guard width < image.width || height < image.height,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { break }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let resized = context.makeImage() else { break }
            image = resized
        }
        guard let jpeg else { throw TrailError.message("图片无法压缩，请裁剪后再试。") }

        guard useVision else {
            return PreparedPhoto(jpeg: jpeg, width: image.width, height: image.height,
                                 blocks: [], words: [], recognitionFailed: false)
        }

        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = [Locale.Language(identifier: "en-US")]
        do {
            let results = try await request.perform(on: jpeg)
            try Task.checkCancellation()
            var blocks = [OCRBlock]()
            var words = [PhotoWord]()
            // Vision groups text in reading order. Keep the unedited candidate for each block.
            for result in results {
                guard let candidate = result.topCandidates(1).first else { continue }
                let text = candidate.string
                let blockBox = ImageBox(visionRect: result.boundingBox.cgRect)
                let index = blocks.count
                blocks.append(OCRBlock(id: String(index), text: text, bbox: blockBox))

                let tokenizer = NLTokenizer(unit: .word)
                tokenizer.string = text
                tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                    let box = candidate.boundingBox(for: range).map { ImageBox(visionRect: $0.boundingBox.cgRect) }
                    words.append(PhotoWord(blockIndex: index, range: NSRange(range, in: text), box: box ?? blockBox))
                    return true
                }
            }
            return PreparedPhoto(jpeg: jpeg, width: image.width, height: image.height,
                                 blocks: blocks, words: words, recognitionFailed: false)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return PreparedPhoto(jpeg: jpeg, width: image.width, height: image.height,
                                 blocks: [], words: [], recognitionFailed: true)
        }
    }
}
