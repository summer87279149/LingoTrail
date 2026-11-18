import Foundation
import WatchConnectivity

final class WatchTransferCoordinator: NSObject, WCSessionDelegate {
    private let onReceipts: ([String]) -> Void
    private let onMissingOnPhone: ([String]) -> Void
    private let onTransferDone: (String, String?) -> Void
    private let onReadyToSync: () -> Void

    init(
        onReceipts: @escaping ([String]) -> Void,
        onMissingOnPhone: @escaping ([String]) -> Void,
        onTransferDone: @escaping (String, String?) -> Void,
        onReadyToSync: @escaping () -> Void
    ) {
        self.onReceipts = onReceipts
        self.onMissingOnPhone = onMissingOnPhone
        self.onTransferDone = onTransferDone
        self.onReadyToSync = onReadyToSync
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    var isDeliveringIncomingContent: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        if session.activationState != .activated {
            session.activate()
            return true
        }
        return session.hasContentPending
    }

    func reconcileOnly(store: WatchSegmentStore) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let activeTransfers = Set(
            WCSession.default.outstandingFileTransfers.compactMap { $0.file.metadata?["file_id"] as? String }
        )
        store.reconcileActiveTransfers(activeTransfers)
    }

    func enqueuePending(_ segments: [WatchSegmentRecord], store: WatchSegmentStore) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let activeTransfers = Set(
            WCSession.default.outstandingFileTransfers.compactMap { $0.file.metadata?["file_id"] as? String }
        )
        store.reconcileActiveTransfers(activeTransfers)
        for segment in store.pendingDeliverySegments {
            guard !segment.transferFinished,
                  !activeTransfers.contains(segment.id),
                  let rel = segment.relativePath else { continue }
            let url = store.fileURL(for: rel)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let metadata: [String: Any] = [
                "file_id": segment.id,
                "session_id": segment.sessionId,
                "sha256": segment.sha256,
                "byte_count": segment.byteCount,
                "segment_start_ms": segment.startMs,
                "segment_end_ms": segment.endMs,
                "duration_ms": segment.durationMs,
                "recorded_at_ms": segment.createdAtMs,
                "sample_count": segment.sampleCount,
                "bookmarks_ms": segment.bookmarksMs
            ]
            store.markTransferStarted(id: segment.id)
            WCSession.default.transferFile(url, metadata: metadata)
        }
    }

    func syncAwaitingReceipts(_ awaitingIDs: [String]) {
        guard !awaitingIDs.isEmpty,
              WCSession.isSupported(),
              WCSession.default.activationState == .activated,
              WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["check_file_ids": awaitingIDs]) { [weak self] reply in
            let acked = (reply["acknowledged_file_ids"] as? [String]) ?? []
            let missing = (reply["missing_file_ids"] as? [String]) ?? []
            Task { @MainActor [weak self] in
                if !acked.isEmpty { self?.onReceipts(acked) }
                if !missing.isEmpty { self?.onMissingOnPhone(missing) }
            }
        } errorHandler: { _ in }
    }

    // MARK: - WCSessionDelegate

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        let contextAck = (session.receivedApplicationContext["acknowledged_file_ids"] as? [String]) ?? []
        Task { @MainActor in
            if !contextAck.isEmpty {
                self.onReceipts(contextAck)
            }
            if activationState == .activated {
                self.onReadyToSync()
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable {
            Task { @MainActor in
                self.onReadyToSync()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: (any Error)?) {
        guard let fileID = fileTransfer.file.metadata?["file_id"] as? String else { return }
        let errText = error?.localizedDescription
        Task { @MainActor in
            self.onTransferDone(fileID, errText)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let ids = message["acknowledged_file_ids"] as? [String], !ids.isEmpty {
            Task { @MainActor in
                self.onReceipts(ids)
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if let ids = userInfo["acknowledged_file_ids"] as? [String], !ids.isEmpty {
            Task { @MainActor in
                self.onReceipts(ids)
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        if let ids = applicationContext["acknowledged_file_ids"] as? [String], !ids.isEmpty {
            Task { @MainActor in
                self.onReceipts(ids)
            }
        }
    }
}
