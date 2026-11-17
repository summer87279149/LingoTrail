import AVFoundation
import Foundation

final class WatchSegmentStore {
    static let maxWatchTempBytes: Int64 = 500 * 1024 * 1024
    static let minAvailableDiskBytes: Int64 = 200 * 1024 * 1024
    static let maxSingleSegmentBytes: Int64 = 16 * 1024 * 1024

    let directory: URL
    private let manifestURL: URL
    private(set) var segments: [WatchSegmentRecord] = []

    init(directory: URL? = nil) throws {
        let base = directory ?? URL.applicationSupportDirectory.appending(path: "WatchRecordings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.directory = base
        self.manifestURL = base.appending(path: "manifest.json")
        if FileManager.default.fileExists(atPath: manifestURL.path),
           let data = try? Data(contentsOf: manifestURL),
           let decoded = try? JSONDecoder().decode([WatchSegmentRecord].self, from: data) {
            self.segments = decoded
        }
        try recoverPartialFilesOnLaunch()
        purgeAcknowledgedFiles()
    }

    var pendingDeliverySegments: [WatchSegmentRecord] {
        segments.filter {
            $0.relativePath != nil
                && [.sealed, .interrupted, .transferring, .awaitingPhoneReceipt].contains($0.state)
                && !$0.phoneReceiptConfirmed
        }
    }

    var awaitingReceiptSegmentIDs: [String] {
        segments
            .filter { $0.relativePath != nil && $0.transferFinished && !$0.phoneReceiptConfirmed }
            .map(\.id)
    }

    var corruptedSegments: [WatchSegmentRecord] {
        segments.filter { $0.state == .corrupted && $0.relativePath != nil }
    }

    var totalStoredBytes: Int64 {
        segments.reduce(0) { sum, seg in
            seg.relativePath != nil ? (sum + seg.byteCount) : sum
        }
    }

    func ensureCapacityForRecording(estimatedBytes: Int64 = 2 * 1024 * 1024) throws {
        purgeAcknowledgedFiles()
        if totalStoredBytes + estimatedBytes > Self.maxWatchTempBytes {
            throw NSError(domain: "LingoTrailWatch", code: 1001, userInfo: [
                NSLocalizedDescriptionKey: "手表待传录音已达 500 MB 上限，请先靠近手机完成传输。"
            ])
        }
        let values = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        if let free = values.volumeAvailableCapacity.map(Int64.init),
           free - estimatedBytes < Self.minAvailableDiskBytes {
            throw NSError(domain: "LingoTrailWatch", code: 1002, userInfo: [
                NSLocalizedDescriptionKey: "手表剩余空间不足 200 MB，已停止新录音以保护已有内容。"
            ])
        }
    }

    func fileURL(for relativePath: String) -> URL {
        directory.appending(path: relativePath)
    }

    func partialURL(for segmentId: String) -> URL {
        directory.appending(path: "\(segmentId).partial.m4a")
    }

    func sidecarURL(for segmentId: String) -> URL {
        directory.appending(path: "\(segmentId).partial.meta.json")
    }

    func addSealedSegment(_ record: WatchSegmentRecord) throws {
        guard record.byteCount <= Self.maxSingleSegmentBytes else {
            if let rel = record.relativePath {
                try? FileManager.default.removeItem(at: directory.appending(path: rel))
            }
            throw NSError(domain: "LingoTrailWatch", code: 1003, userInfo: [
                NSLocalizedDescriptionKey: "单段录音超过 16 MB 上限。"
            ])
        }
        segments.removeAll { $0.id == record.id }
        segments.append(record)
        pruneOldAcknowledgedRecords()
        try saveManifest()
    }

    func markTransferStarted(id: String) {
        guard let idx = segments.firstIndex(where: { $0.id == id }) else { return }
        if segments[idx].state == .sealed || segments[idx].state == .interrupted {
            segments[idx].state = .transferring
            try? saveManifest()
        }
    }

    func markSystemTransferFinished(id: String, error: String?) {
        guard let idx = segments.firstIndex(where: { $0.id == id }) else { return }
        if let error {
            segments[idx].transferFinished = false
            segments[idx].state = .sealed
            segments[idx].lastError = error
        } else {
            segments[idx].transferFinished = true
            segments[idx].lastError = nil
            if segments[idx].phoneReceiptConfirmed {
                cleanLocalCopy(at: idx)
            } else {
                segments[idx].state = .awaitingPhoneReceipt
            }
        }
        try? saveManifest()
    }

    func applyPhoneReceipts(_ acknowledgedIDs: [String]) {
        let idSet = Set(acknowledgedIDs.map { $0.lowercased() })
        guard !idSet.isEmpty else { return }
        var changed = false
        for idx in segments.indices where idSet.contains(segments[idx].id.lowercased()) {
            segments[idx].phoneReceiptConfirmed = true
            changed = true
            if segments[idx].transferFinished {
                cleanLocalCopy(at: idx)
            }
        }
        if changed {
            try? saveManifest()
        }
    }

    func requeueMissingOnPhone(_ missingIDs: [String]) {
        let idSet = Set(missingIDs.map { $0.lowercased() })
        guard !idSet.isEmpty else { return }
        var changed = false
        for idx in segments.indices where idSet.contains(segments[idx].id.lowercased()) {
            if segments[idx].relativePath != nil && !segments[idx].phoneReceiptConfirmed && segments[idx].transferFinished {
                segments[idx].transferFinished = false
                segments[idx].state = .sealed
                changed = true
            }
        }
        if changed {
            try? saveManifest()
        }
    }

    func discardCorruptedSegment(id: String) {
        guard let idx = segments.firstIndex(where: { $0.id == id && $0.state == .corrupted }) else { return }
        if let rel = segments[idx].relativePath {
            try? FileManager.default.removeItem(at: directory.appending(path: rel))
        }
        try? FileManager.default.removeItem(at: sidecarURL(for: id))
        segments.remove(at: idx)
        try? saveManifest()
    }

    func reconcileActiveTransfers(_ activeTransferIDs: Set<String>) {
        var changed = false
        for idx in segments.indices where segments[idx].phoneReceiptConfirmed
            && !segments[idx].transferFinished
            && !activeTransferIDs.contains(segments[idx].id) {
            segments[idx].transferFinished = true
            cleanLocalCopy(at: idx)
            changed = true
        }
        if changed {
            pruneOldAcknowledgedRecords()
            try? saveManifest()
        }
    }

    func purgeAcknowledgedFiles() {
        var changed = false
        for idx in segments.indices where segments[idx].transferFinished && segments[idx].phoneReceiptConfirmed && segments[idx].relativePath != nil {
            cleanLocalCopy(at: idx)
            changed = true
        }
        if pruneOldAcknowledgedRecords() {
            changed = true
        }
        if changed {
            try? saveManifest()
        }
    }

    @discardableResult
    private func pruneOldAcknowledgedRecords(maxRetained: Int = 300) -> Bool {
        let ackedIndices = segments.indices.filter { segments[$0].state == .acknowledged && segments[$0].relativePath == nil }
        guard ackedIndices.count > maxRetained else { return false }
        let dropCount = ackedIndices.count - maxRetained
        let toRemove = Set(ackedIndices.prefix(dropCount))
        segments = segments.enumerated().compactMap { toRemove.contains($0.offset) ? nil : $0.element }
        return true
    }

    private func cleanLocalCopy(at idx: Int) {
        if let rel = segments[idx].relativePath {
            try? FileManager.default.removeItem(at: directory.appending(path: rel))
        }
        segments[idx].relativePath = nil
        segments[idx].state = .acknowledged
    }

    private func recoverPartialFilesOnLaunch() throws {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var modified = false
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())

        for url in files {
            let name = url.lastPathComponent
            let segID: String
            if name.hasSuffix(".partial.m4a") {
                segID = String(name.dropLast(".partial.m4a".count))
            } else if url.pathExtension == "partial" {
                segID = url.deletingPathExtension().lastPathComponent
            } else {
                continue
            }

            if let durationAndFrames = Self.probeDecodableAudio(at: url), durationAndFrames.frames > 0 {
                let sidecar = (try? Data(contentsOf: sidecarURL(for: segID)))
                    .flatMap { try? JSONDecoder().decode(PartialSegmentSidecar.self, from: $0) }
                let m4aName = "\(segID).m4a"
                let dest = directory.appending(path: m4aName)
                try? fm.removeItem(at: dest)
                try fm.moveItem(at: url, to: dest)
                try? fm.removeItem(at: sidecarURL(for: segID))
                let (sha, bytes) = try watchSHA256File(dest)
                let startMs = sidecar?.startMs ?? 0
                let durMs = max(1, durationAndFrames.durationMs)
                let endMs = startMs + durMs
                let segBookmarks = (sidecar?.bookmarksMs ?? []).filter { $0 >= (startMs - 15_000) && $0 <= (endMs + 15_000) }
                let rec = WatchSegmentRecord(
                    id: segID,
                    sessionId: sidecar?.sessionId ?? segID,
                    index: sidecar?.index ?? 0,
                    startMs: startMs,
                    endMs: endMs,
                    durationMs: durMs,
                    sampleCount: durationAndFrames.frames,
                    byteCount: bytes,
                    sha256: sha,
                    relativePath: m4aName,
                    bookmarksMs: segBookmarks,
                    state: .interrupted,
                    transferFinished: false,
                    phoneReceiptConfirmed: false,
                    createdAtMs: sidecar?.startedAtMs ?? nowMs,
                    lastError: "上次异常中断后已自动封盘恢复"
                )
                segments.removeAll { $0.id == segID }
                segments.append(rec)
                modified = true
            } else {
                let sidecar = (try? Data(contentsOf: sidecarURL(for: segID)))
                    .flatMap { try? JSONDecoder().decode(PartialSegmentSidecar.self, from: $0) }
                let byteCount = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                if !segments.contains(where: { $0.id == segID }) {
                    segments.append(WatchSegmentRecord(
                        id: segID,
                        sessionId: sidecar?.sessionId ?? segID,
                        index: sidecar?.index ?? 0,
                        startMs: sidecar?.startMs ?? 0,
                        endMs: sidecar?.startMs ?? 0,
                        durationMs: 0,
                        sampleCount: 0,
                        byteCount: byteCount,
                        sha256: "",
                        relativePath: name,
                        bookmarksMs: sidecar?.bookmarksMs ?? [],
                        state: .corrupted,
                        transferFinished: false,
                        phoneReceiptConfirmed: false,
                        createdAtMs: sidecar?.startedAtMs ?? nowMs,
                        lastError: "异常中断留下的无法解码碎片"
                    ))
                    modified = true
                }
            }
        }
        // Clean any orphan `.partial.meta.json` whose `.partial.m4a` no longer exists.
        for url in files where url.lastPathComponent.hasSuffix(".partial.meta.json") {
            let segID = String(url.lastPathComponent.dropLast(".partial.meta.json".count))
            if !fm.fileExists(atPath: partialURL(for: segID).path) {
                try? fm.removeItem(at: url)
            }
        }
        if modified {
            try saveManifest()
        }
    }

    private static func probeDecodableAudio(at url: URL) -> (frames: Int64, durationMs: Int64)? {
        guard let audioFile = try? AVAudioFile(forReading: url),
              audioFile.length > 0,
              audioFile.fileFormat.sampleRate > 0 else {
            return nil
        }
        let frames = Int64(audioFile.length)
        let ms = Int64(((Double(frames) / audioFile.fileFormat.sampleRate) * 1000.0).rounded())
        return (frames, max(1, ms))
    }

    private func saveManifest() throws {
        let data = try JSONEncoder().encode(segments)
        try data.write(to: manifestURL, options: .atomic)
    }
}
