@preconcurrency import AVFoundation
import CryptoKit
import Foundation

nonisolated struct WatchSegmentRecord: Codable, Identifiable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case sealed
        case interrupted
        case transferring
        case awaitingPhoneReceipt
        case acknowledged
        case corrupted
    }

    let id: String
    let sessionId: String
    let index: Int
    let startMs: Int64
    let endMs: Int64
    let durationMs: Int64
    let sampleCount: Int64
    var byteCount: Int64
    var sha256: String
    var relativePath: String?
    var bookmarksMs: [Int64]
    var state: State
    var transferFinished: Bool
    var phoneReceiptConfirmed: Bool
    var createdAtMs: Int64
    var lastError: String?
}

nonisolated struct PartialSegmentSidecar: Codable, Sendable {
    let segmentId: String
    let sessionId: String
    let index: Int
    let startMs: Int64
    let startedAtMs: Int64
    var bookmarksMs: [Int64]
}

nonisolated struct PersistedWatchSessionState: Codable, Equatable, Sendable {
    let sessionId: String
    var sessionOffsetMs: Int64
    var nextSegmentIndex: Int
    var bookmarkCount: Int
    var skippedSilenceMs: Int64?
    var interruptedReason: String?
}

nonisolated enum WatchRecorderPhase: Equatable, Sendable {
    case idle
    case recording(sessionId: String)
    case paused(sessionId: String)
    case interrupted(sessionId: String, reason: String)
}

nonisolated func watchSHA256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

nonisolated func watchSHA256File(_ url: URL) throws -> (sha256: String, byteCount: Int64) {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    var total: Int64 = 0
    while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
        hasher.update(data: chunk)
        total += Int64(chunk.count)
    }
    let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    return (hex, total)
}

/// Atomically encodes a crash-safe 16 kHz Linear PCM `.caf` segment into a compact 24 kbps AAC `.m4a` file.
nonisolated func transcodeCAFToM4A(
    sourceURL: URL,
    destinationURL: URL,
    targetSampleRate: Double = 16_000.0,
    targetBitRate: Int = 24_000
) throws -> (frames: Int64, durationMs: Int64) {
    let fm = FileManager.default
    let reader = try AVAudioFile(forReading: sourceURL)
    let totalFrames = Int64(reader.length)
    let sourceRate = reader.fileFormat.sampleRate
    guard totalFrames > 0, sourceRate > 0 else {
        throw NSError(domain: "LingoTrailWatch", code: 1010, userInfo: [
            NSLocalizedDescriptionKey: "录音片段为空，无需编码。"
        ])
    }

    let baseName = destinationURL.deletingPathExtension().lastPathComponent
    let tempURL = destinationURL.deletingLastPathComponent().appending(path: "\(baseName).encoding.m4a")
    try? fm.removeItem(at: tempURL)

    let aacSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: targetSampleRate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: targetBitRate,
        AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
    ]

    do {
        let writer = try AVAudioFile(
            forWriting: tempURL,
            settings: aacSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let readFormat = reader.processingFormat
        guard let chunkBuffer = AVAudioPCMBuffer(pcmFormat: readFormat, frameCapacity: 65_536) else {
            writer.close()
            throw NSError(domain: "LingoTrailWatch", code: 1011, userInfo: [
                NSLocalizedDescriptionKey: "无法分配封盘编码缓冲区。"
            ])
        }

        if abs(readFormat.sampleRate - targetSampleRate) < 1.0 && readFormat.channelCount == 1 {
            while reader.framePosition < reader.length {
                try reader.read(into: chunkBuffer)
                if chunkBuffer.frameLength == 0 { break }
                try writer.write(from: chunkBuffer)
            }
        } else {
            guard let targetPCM = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: targetSampleRate,
                channels: 1,
                interleaved: false
            ), let converter = AVAudioConverter(from: readFormat, to: targetPCM) else {
                writer.close()
                throw NSError(domain: "LingoTrailWatch", code: 1012, userInfo: [
                    NSLocalizedDescriptionKey: "无法创建封盘重采样转换器。"
                ])
            }
            let ratio = targetSampleRate / max(readFormat.sampleRate, 1.0)
            let outCap = AVAudioFrameCount((Double(65_536) * ratio).rounded(.up)) + 128
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetPCM, frameCapacity: outCap) else {
                writer.close()
                throw NSError(domain: "LingoTrailWatch", code: 1013, userInfo: [
                    NSLocalizedDescriptionKey: "无法分配重采样输出缓冲区。"
                ])
            }
            while reader.framePosition < reader.length {
                try reader.read(into: chunkBuffer)
                if chunkBuffer.frameLength == 0 { break }
                outBuf.frameLength = 0
                var provided = false
                var convErr: NSError?
                let status = converter.convert(to: outBuf, error: &convErr) { _, outStatus in
                    if !provided {
                        provided = true
                        outStatus.pointee = .haveData
                        return chunkBuffer
                    }
                    outStatus.pointee = .noDataNow
                    return nil
                }
                if status == .error, let convErr {
                    throw convErr
                }
                if outBuf.frameLength > 0 {
                    try writer.write(from: outBuf)
                }
            }
        }

        writer.close()
        try? fm.removeItem(at: destinationURL)
        try fm.moveItem(at: tempURL, to: destinationURL)
    } catch {
        try? fm.removeItem(at: tempURL)
        throw error
    }

    let durationMs = max(1, Int64(((Double(totalFrames) / sourceRate) * 1000.0).rounded()))
    return (totalFrames, durationMs)
}
