import Foundation
import TrailDomain
#if canImport(WatchConnectivity) && os(iOS)
@preconcurrency import WatchConnectivity
#endif

final class WatchEventBroadcaster: Sendable {
    static let shared = WatchEventBroadcaster()

    private let lock = NSLock()
    private nonisolated(unsafe) var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]

    func stream() -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            self.lock.lock()
            self.continuations[id] = continuation
            self.lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations.removeValue(forKey: id)
                self.lock.unlock()
            }
        }
    }

    func notify() {
        lock.lock()
        let active = Array(continuations.values)
        lock.unlock()
        for c in active {
            c.yield(())
        }
    }
}

#if canImport(WatchConnectivity) && os(iOS)
final class WatchConnectivityReceiver: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchConnectivityReceiver()

    private let activationLock = NSLock()
    private var activated = false
    private let stagingDirectory: URL

    private override init() {
        let dir = URL.applicationSupportDirectory
            .appending(path: "LingoTrail/AudioStaging", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.stagingDirectory = dir
        super.init()
        #if targetEnvironment(simulator)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                WatchConnectivityReceiver.shared.ingestSimulatorDropIfPresent()
            },
            "com.lingotrail.iphone.sim.ingest_watch_drop" as CFString,
            nil,
            .deliverImmediately
        )
        #endif
    }

    func startIfNeeded() {
        activationLock.lock()
        let already = activated
        activated = true
        activationLock.unlock()
        guard !already, WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func sendReceiptsToWatch(fileID: String, recentAllIDs: [String]) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let payloadAll: [String: Any] = [
            "acknowledged_file_ids": recentAllIDs,
            "updated_at_ms": nowInMilliseconds()
        ]
        try? WCSession.default.updateApplicationContext(payloadAll)
        WCSession.default.transferUserInfo(["acknowledged_file_ids": [fileID]])
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(["acknowledged_file_ids": [fileID]], replyHandler: nil, errorHandler: nil)
        }
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        guard activationState == .activated else { return }
        Task {
            if let allAcked = try? await LiveStudyClient.recentAcknowledgedWatchAudioIDs(), !allAcked.isEmpty {
                try? WCSession.default.updateApplicationContext([
                    "acknowledged_file_ids": allAcked,
                    "updated_at_ms": nowInMilliseconds()
                ])
            }
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // Move/copy temporary WCSession file to persistent app directory BEFORE callback returns!
        let meta = file.metadata ?? [:]
        guard let fileID = (meta["file_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let sha = (meta["sha256"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !fileID.isEmpty, !sha.isEmpty else {
            return
        }
        let sessionID = meta["session_id"] as? String
        let segStart = Self.readInt64(meta["segment_start_ms"]) ?? 0
        let segEnd = Self.readInt64(meta["segment_end_ms"]) ?? 0
        let durationMs = Self.readInt64(meta["duration_ms"]) ?? max(1, segEnd - segStart)
        let recordedAtMs = Self.readInt64(meta["recorded_at_ms"])
        let bookmarks: [Int64] = (meta["bookmarks_ms"] as? [NSNumber])?.map(\.int64Value)
            ?? (meta["bookmarks_ms"] as? [Int64])
            ?? []

        let stagedURL = stagingDirectory.appending(path: "\(UUID().uuidString.lowercased()).m4a")
        do {
            if FileManager.default.fileExists(atPath: stagedURL.path) {
                try FileManager.default.removeItem(at: stagedURL)
            }
            try FileManager.default.copyItem(at: file.fileURL, to: stagedURL)
        } catch {
            return
        }

        Task {
            await LiveStudyClient.ingestStagedWatchAudio(
                stagingURL: stagedURL,
                fileId: fileID,
                expectedSha256: sha,
                sessionId: sessionID,
                segmentStartMs: segStart,
                segmentEndMs: segEnd,
                durationMs: durationMs,
                recordedAtMs: recordedAtMs,
                bookmarksMs: bookmarks
            )
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let checkIDs = (message["check_file_ids"] as? [String]) ?? []
        guard !checkIDs.isEmpty else {
            replyHandler([:])
            return
        }
        nonisolated(unsafe) let reply = replyHandler
        Task {
            let (acked, missing) = (try? await LiveStudyClient.watchReceiptStatus(for: checkIDs)) ?? ([], [])
            reply([
                "acknowledged_file_ids": acked,
                "missing_file_ids": missing
            ])
        }
    }

    private static func readInt64(_ raw: Any?) -> Int64? {
        if let v = raw as? Int64 { return v }
        if let v = raw as? Int { return Int64(v) }
        if let n = raw as? NSNumber { return n.int64Value }
        return nil
    }

    #if targetEnvironment(simulator)
    fileprivate func ingestSimulatorDropIfPresent() {
        let dropManifest = URL.applicationSupportDirectory.appending(path: "LingoTrail/sim-watch-drop.json")
        guard let jsonData = try? Data(contentsOf: dropManifest),
              let obj = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any],
              let audioPath = obj["audio_path"] as? String,
              let fileID = obj["file_id"] as? String,
              let sha = obj["sha256"] as? String else {
            return
        }
        try? FileManager.default.removeItem(at: dropManifest)
        let sessionID = obj["session_id"] as? String
        let segStart = Self.readInt64(obj["segment_start_ms"]) ?? 0
        let segEnd = Self.readInt64(obj["segment_end_ms"]) ?? 0
        let durationMs = Self.readInt64(obj["duration_ms"]) ?? max(1, segEnd - segStart)
        let recordedAtMs = Self.readInt64(obj["recorded_at_ms"])
        let bookmarks = (obj["bookmarks_ms"] as? [NSNumber])?.map(\.int64Value) ?? []
        let stagedURL = stagingDirectory.appending(path: "\(UUID().uuidString.lowercased()).m4a")
        do {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: audioPath), to: stagedURL)
        } catch {
            return
        }
        Task {
            await LiveStudyClient.ingestStagedWatchAudio(
                stagingURL: stagedURL,
                fileId: fileID,
                expectedSha256: sha,
                sessionId: sessionID,
                segmentStartMs: segStart,
                segmentEndMs: segEnd,
                durationMs: durationMs,
                recordedAtMs: recordedAtMs,
                bookmarksMs: bookmarks
            )
        }
    }
    #endif
}
#endif
