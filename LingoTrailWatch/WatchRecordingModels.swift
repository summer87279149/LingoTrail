import CryptoKit
import Foundation

struct WatchSegmentRecord: Codable, Identifiable, Equatable, Sendable {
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

enum WatchRecorderPhase: Equatable, Sendable {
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
