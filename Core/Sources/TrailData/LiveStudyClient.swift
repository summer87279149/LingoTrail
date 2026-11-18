import Foundation
import Network
import TrailDomain
#if canImport(UIKit) && os(iOS)
import UIKit
#endif

#if canImport(UIKit) && os(iOS)
private final class BackgroundAssertionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var id: UIBackgroundTaskIdentifier = .invalid
    private var workTask: Task<Void, Never>?

    init() {}

    func setTask(_ task: Task<Void, Never>) {
        lock.lock()
        workTask = task
        lock.unlock()
    }

    func start(_ newID: UIBackgroundTaskIdentifier) {
        lock.lock()
        id = newID
        lock.unlock()
    }

    func finishOnMain() {
        lock.lock()
        let current = id
        id = .invalid
        workTask = nil
        lock.unlock()
        guard current != .invalid else { return }
        Task { @MainActor in
            UIApplication.shared.endBackgroundTask(current)
        }
    }

    func expire() {
        lock.lock()
        let task = workTask
        let current = id
        id = .invalid
        workTask = nil
        lock.unlock()
        task?.cancel()
        guard current != .invalid else { return }
        Task { @MainActor in
            UIApplication.shared.endBackgroundTask(current)
        }
    }
}
#endif

private func withBackgroundTaskBudget<T: Sendable>(
    name: String,
    operation: @escaping @Sendable () async throws -> T
) async rethrows -> T {
    #if canImport(UIKit) && os(iOS)
    let box = BackgroundAssertionBox()
    let bgID = await MainActor.run {
        UIApplication.shared.beginBackgroundTask(withName: name) {
            box.expire()
        }
    }
    box.start(bgID)
    defer { box.finishOnMain() }
    let runner = Task { try await operation() }
    box.setTask(Task { _ = try? await runner.value })
    return try await withTaskCancellationHandler {
        try await runner.value
    } onCancel: {
        runner.cancel()
    }
    #else
    return try await operation()
    #endif
}

package enum LiveStudyClient {
    private static let service = Service()

    package static func activateWatchBridge() {
        #if canImport(WatchConnectivity) && os(iOS)
        WatchConnectivityReceiver.shared.startIfNeeded()
        #endif
    }

    static func ingestStagedWatchAudio(
        stagingURL: URL,
        sidecarURL: URL? = nil,
        fileId: String,
        expectedSha256: String,
        sessionId: String?,
        segmentStartMs: Int64,
        segmentEndMs: Int64,
        durationMs: Int64,
        recordedAtMs: Int64? = nil,
        bookmarksMs: [Int64]
    ) async {
        defer {
            if let sidecarURL {
                try? FileManager.default.removeItem(at: sidecarURL)
            }
        }
        await withBackgroundTaskBudget(name: "LingoTrail.IngestWatchAudio") {
            do {
                let repo = try await service.storage()
                let savedID = try await repo.receiveWatchAudio(
                    from: stagingURL,
                    fileId: fileId,
                    expectedSha256: expectedSha256,
                    sessionId: sessionId,
                    segmentStartMs: segmentStartMs,
                    segmentEndMs: segmentEndMs,
                    durationMs: durationMs,
                    recordedAtMs: recordedAtMs,
                    bookmarksMs: bookmarksMs
                )
                let recentAll = (try? await repo.recentAcknowledgedAudioIDs()) ?? [savedID]
                #if canImport(WatchConnectivity) && os(iOS)
                WatchConnectivityReceiver.shared.sendReceiptsToWatch(fileID: savedID, recentAllIDs: recentAll)
                #endif
                WatchEventBroadcaster.shared.notify()
                try? await service.flush(force: true)
                WatchEventBroadcaster.shared.notify()
            } catch {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }
    }

    static func watchReceiptStatus(for fileIDs: [String]) async throws -> (acknowledged: [String], missing: [String]) {
        try await service.storage().watchReceiptStatus(for: fileIDs)
    }

    static func recentAcknowledgedWatchAudioIDs() async throws -> [String] {
        try await service.storage().recentAcknowledgedAudioIDs()
    }

    package static func askSiri(original: String?, context: String?, sourceTitle: String? = nil, question: String?) async throws -> (String, String) {
        try await service.storage().submitSiri(original: original, context: context, sourceTitle: sourceTitle, question: question)
    }

    package static func siriRecentStudies(limit: Int = 50) async -> [LocalStudy] {
        guard let repo = try? await service.storage(),
              let all = try? await repo.studies() else { return [] }
        return Array(all.filter { !$0.isDiscarded }.prefix(max(1, limit)))
    }

    package static func followUp(event: String, message: String, question: String) async throws -> String {
        let repository = try await service.storage()
        var current = try await repository.study(id: event)
        if current?.snapshot == nil, let api = try? await service.ensureConnectedAPI(),
           let remote = try? await api.event(event) {
            try? await repository.saveSnapshot(remote)
            current = try await repository.study(id: event)
        }
        guard let current, let snapshot = current.snapshot, let input = snapshot.currentInput else {
            throw TrailError.message("请先打开这条学习记录。")
        }
        return try await repository.enqueue(.init(type: .ask, question: question, inputVersion: input.version,
            replyToMessageId: message), eventID: event, observedRevision: snapshot.event.revision)
    }

    package static func readSiriAnswer(event: String, message: String) async throws -> StudyMessage? {
        let api = try await service.ensureConnectedAPI()
        let snapshot = try await api.event(event)
        try await service.storage().saveSnapshot(snapshot)
        return snapshot.messages.first { $0.id == message && $0.role == "assistant" }
    }

    package static func siriAnswer(event: String, command: String) async throws -> StudyMessage? {
        let api = try await service.ensureConnectedAPI()
        guard let receipt = try await api.receipt(for: command),
              let messageID = receipt.messageId, receipt.eventId == event else { return nil }
        let snapshot = try await api.event(event)
        try await service.storage().saveSnapshot(snapshot)
        return snapshot.messages.first { $0.id == messageID }
    }

    package static func streamSiriAnswer(
        event: String,
        command: String,
        onUpdate: @escaping @Sendable (StudyMessage) async -> Void
    ) async throws -> StudyMessage? {
        let api = try await service.ensureConnectedAPI()
        let repo = try await service.storage()
        var messageID: String?
        while !Task.isCancelled && messageID == nil {
            if let receipt = try await api.receipt(for: command), receipt.eventId == event {
                messageID = receipt.messageId
                break
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        guard let targetMessageID = messageID else { return nil }

        let initialSnapshot = try await api.event(event)
        try await repo.saveSnapshot(initialSnapshot)
        if let msg = initialSnapshot.messages.first(where: { $0.id == targetMessageID }) {
            await onUpdate(msg)
            if !msg.isRunning { return msg }
        }

        while !Task.isCancelled {
            do {
                try await api.stream(event) { checkpoint in
                    _ = try await repo.applyCheckpoint(checkpoint, eventID: event)
                    guard checkpoint.messageId == targetMessageID else { return }
                    let updated = StudyMessage(
                        id: checkpoint.messageId,
                        inputVersion: initialSnapshot.currentInput?.version ?? 1,
                        messageIndex: 0,
                        role: "assistant",
                        generationStatus: checkpoint.generationStatus,
                        contentRevision: checkpoint.contentRevision,
                        contentMarkdown: checkpoint.contentMarkdown
                    )
                    await onUpdate(updated)
                    if !updated.isRunning {
                        throw CancellationError()
                    }
                }
            } catch is CancellationError {
                if let latest = try? await repo.study(id: event)?.snapshot?.messages.first(where: { $0.id == targetMessageID }),
                   !latest.isRunning {
                    return latest
                }
                if Task.isCancelled { throw CancellationError() }
            } catch {}

            let refreshed = try await api.event(event)
            try await repo.saveSnapshot(refreshed)
            if let msg = refreshed.messages.first(where: { $0.id == targetMessageID }) {
                await onUpdate(msg)
                if !msg.isRunning { return msg }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }

    package static var client: StudyClient {
        activateWatchBridge()
        return StudyClient(
            list: { try await service.storage().studies() },
            getStudy: { try await service.storage().study(id: $0) },
            submit: { try await service.storage().submit($0, jpeg: $1, question: $2) },
            enqueue: { _ = try await service.storage().enqueue($0, eventID: $1, observedRevision: $2) },
            supplyOriginal: { try await service.storage().supplyOriginal($0, input: $1) },
            flush: { force in
                try await withBackgroundTaskBudget(name: "LingoTrail.FlushOutbox") {
                    try await service.flush(force: force)
                }
            },
            refresh: { try await service.refresh($0) },
            observe: { try await service.observe($0, didUpdate: $1) },
            resolveConflict: { try await service.storage().resolveConflict($0, eventID: $1, revision: $2, retry: $3) },
            cancelRejected: { try await service.storage().cancelRejected($0) },
            connection: { await service.connection() },
            connect: { try await service.connect() },
            watchNetwork: networkChanges,
            watchAudioEvents: { WatchEventBroadcaster.shared.stream() },
            watchRecordings: { try await service.watchRecordings() },
            watchTranscript: { try await service.watchTranscript($0) },
            selectWatchTranscript: { try await service.selectWatchTranscript($0) },
            hasDueWatchWork: { (try? await service.storage().hasPendingWatchWork()) == true },
            nextRetryDelayMs: { try await service.storage().nextRetryDelayMs() },
            retryWatchTranscription: { try await service.retryWatchTranscription($0) },
            retranslateWatchTranscript: { try await service.retranslateWatchTranscript($0) },
            watchVocabulary: { try await service.watchVocabulary() },
            saveWatchVocabulary: { try await service.saveWatchVocabulary($0) },
            deleteWatchVocabulary: { try await service.deleteWatchVocabulary($0) },
            cachedModelSettings: { Self.readCachedModelSettings() },
            modelSettings: { try await service.modelSettings() },
            updateModelSettings: { try await service.updateModelSettings($0) },
            cachedKnowledgeItems: { Self.readCachedKnowledgeItems() },
            knowledgeItems: { try await service.knowledgeItems() },
            knowledgeItemDetail: { try await service.knowledgeItemDetail($0) },
            cancelQueuedCommand: { try await service.storage().cancelQueuedCommand($0) }
        )
    }

    private static let modelSettingsCacheKey = "LingoTrail.CachedModelSettings.v1"
    private static let knowledgeItemsCacheKey = "LingoTrail.CachedKnowledgeItems.v1"

    fileprivate static func readCachedModelSettings() -> RemoteModelSettings? {
        guard let data = UserDefaults.standard.data(forKey: modelSettingsCacheKey) else { return nil }
        return try? APIJSON.decode(RemoteModelSettings.self, from: data)
    }

    fileprivate static func writeCachedModelSettings(_ settings: RemoteModelSettings) {
        if let encoded = try? APIJSON.encode(settings) {
            UserDefaults.standard.set(encoded, forKey: modelSettingsCacheKey)
        }
    }

    fileprivate static func readCachedKnowledgeItems() -> [KnowledgeItemSummary] {
        guard let data = UserDefaults.standard.data(forKey: knowledgeItemsCacheKey) else { return [] }
        return (try? APIJSON.decode([KnowledgeItemSummary].self, from: data)) ?? []
    }

    fileprivate static func writeCachedKnowledgeItems(_ items: [KnowledgeItemSummary]) {
        if let encoded = try? APIJSON.encode(items) {
            UserDefaults.standard.set(encoded, forKey: knowledgeItemsCacheKey)
        }
    }

    private static func networkChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                if path.status == .satisfied { continuation.yield(()) }
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "LingoTrail.Network"))
        }
    }
}

private actor Service {
    private var repository: StudyRepository?
    private var cachedAPI: (namespace: String, client: MacAPI)?
    private var isFlushing = false
    private let address: URL = {
        #if targetEnvironment(simulator)
        if let raw = ProcessInfo.processInfo.environment["LINGOTRAIL_TEST_MAC_URL"],
           let custom = URL(string: raw) {
            return custom
        }
        #endif
        return URL(string: "http://macmini.sgponte:8792")!
    }()
    private let connectedKey = "LingoTrail.PonteConnected.v1"

    func storage() throws -> StudyRepository {
        if let repository { return repository }
        let directory = URL.applicationSupportDirectory.appending(path: "LingoTrail", directoryHint: .isDirectory)
        let opened = try StudyRepository(directory: directory)
        repository = opened
        return opened
    }

    private func sharedAPI(for namespace: String) -> MacAPI {
        if let cachedAPI, cachedAPI.namespace == namespace {
            return cachedAPI.client
        }
        let client = MacAPI(address: address, namespace: namespace)
        cachedAPI = (namespace, client)
        return client
    }

    func connection() -> MacConnection? {
        guard UserDefaults.standard.bool(forKey: connectedKey) else { return nil }
        return MacConnection(address: address.absoluteString)
    }

    func connectedAPI() throws -> MacAPI? {
        guard connection() != nil else { return nil }
        return sharedAPI(for: try storage().namespace)
    }

    func ensureConnectedAPI() async throws -> MacAPI {
        if let existing = try connectedAPI() {
            return existing
        }
        _ = try await connect()
        return sharedAPI(for: try storage().namespace)
    }

    func connect() async throws -> MacConnection {
        let store = try storage()
        let api = sharedAPI(for: store.namespace)
        let health = try await api.health()
        let id = health.serviceId.lowercased()
        try await store.checkServiceID(id)
        try await store.bindServiceID(id)
        try await store.retryAfterPairing()
        UserDefaults.standard.set(true, forKey: connectedKey)
        return MacConnection(address: address.absoluteString)
    }

    func modelSettings() async throws -> RemoteModelSettings {
        let api: MacAPI
        do {
            api = try await ensureConnectedAPI()
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
        do {
            let loaded = try await api.modelSettings()
            LiveStudyClient.writeCachedModelSettings(loaded)
            return loaded
        } catch let apiError as APIError where apiError.status == 401 {
            UserDefaults.standard.set(false, forKey: connectedKey)
            throw apiError
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
    }

    func updateModelSettings(_ update: RemoteModelSettingsUpdate) async throws -> RemoteModelSettings {
        let api: MacAPI
        do {
            api = try await ensureConnectedAPI()
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
        do {
            let updated = try await api.updateModelSettings(update)
            LiveStudyClient.writeCachedModelSettings(updated)
            return updated
        } catch let apiError as APIError where apiError.status == 401 {
            UserDefaults.standard.set(false, forKey: connectedKey)
            throw apiError
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
    }

    func watchRecordings() async throws -> [WatchRecordingItem] {
        let store = try storage()
        let localRecords = try await store.localAudioRecords()
        let localByID = Dictionary(uniqueKeysWithValues: localRecords.map { ($0.fileId, $0) })

        var remoteList: [MacAPI.RemoteIntakeStatus] = []
        if let api = try? await ensureConnectedAPI() {
            remoteList = (try? await api.audioFiles()) ?? []
        }

        let refreshedLocal = localRecords
        let refreshedLocalByID = localByID

        var merged: [WatchRecordingItem] = []
        var seen: Set<String> = []

        for remote in remoteList {
            seen.insert(remote.fileId)
            let loc = refreshedLocalByID[remote.fileId] ?? localByID[remote.fileId]
            merged.append(WatchRecordingItem(
                fileId: remote.fileId,
                sessionId: remote.sessionId ?? loc?.sessionId,
                byteCount: remote.byteCount,
                createdAtMs: remote.createdAtMs,
                segmentStartMs: remote.segmentStartMs ?? loc?.segmentStartMs ?? 0,
                segmentEndMs: remote.segmentEndMs ?? loc?.segmentEndMs ?? 0,
                bookmarksMs: remote.bookmarksMs ?? loc?.bookmarksMs ?? [],
                localPendingUpload: false,
                hasLocalFileOnMac: remote.hasLocalFile,
                macState: remote.state,
                transcriptionState: remote.transcriptionState,
                translationState: remote.translationState,
                latestTranscriptVersion: remote.latestTranscriptVersion,
                previewText: remote.previewText,
                previewEnglish: remote.previewEnglish,
                error: remote.error
            ))
        }

        for loc in refreshedLocal where !seen.contains(loc.fileId) {
            merged.append(WatchRecordingItem(
                fileId: loc.fileId,
                sessionId: loc.sessionId,
                byteCount: loc.byteCount,
                createdAtMs: loc.createdAtMs,
                segmentStartMs: loc.segmentStartMs,
                segmentEndMs: loc.segmentEndMs,
                bookmarksMs: loc.bookmarksMs,
                localPendingUpload: loc.pendingUpload,
                macState: loc.pendingUpload ? nil : "received",
                transcriptionState: nil,
                latestTranscriptVersion: nil,
                error: nil
            ))
        }

        return merged.sorted {
            if $0.createdAtMs != $1.createdAtMs { return $0.createdAtMs > $1.createdAtMs }
            return $0.fileId < $1.fileId
        }
    }

    func watchTranscript(_ fileId: String) async throws -> WatchTranscriptDocument {
        let api: MacAPI
        do {
            api = try await ensureConnectedAPI()
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
        return try await api.transcript(fileId)
    }

    func retryWatchTranscription(_ fileId: String) async throws {
        let api: MacAPI
        do {
            api = try await ensureConnectedAPI()
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
        _ = try await api.retryAudioTranscription(fileId)
    }

    func retranslateWatchTranscript(_ fileId: String) async throws {
        let api: MacAPI
        do {
            api = try await ensureConnectedAPI()
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
        _ = try await api.retranslateAudioTranscript(fileId)
    }

    func watchVocabulary() async throws -> [WatchVocabularyEntry] {
        let store = try storage()
        if let api = try? await ensureConnectedAPI(),
           let remote = try? await api.vocabulary() {
            try? await store.replaceCachedVocabulary(remote)
            return remote
        }
        return try await store.cachedVocabulary()
    }

    func saveWatchVocabulary(_ draft: WatchVocabularyUpsertDraft) async throws -> [WatchVocabularyEntry] {
        let store = try storage()
        let api: MacAPI
        do {
            api = try await ensureConnectedAPI()
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
        let updated = try await api.upsertVocabulary(draft)
        try? await store.replaceCachedVocabulary(updated)
        return updated
    }

    func deleteWatchVocabulary(_ id: String) async throws -> [WatchVocabularyEntry] {
        let store = try storage()
        let api: MacAPI
        do {
            api = try await ensureConnectedAPI()
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
        let updated = try await api.deleteVocabulary(id)
        try? await store.replaceCachedVocabulary(updated)
        return updated
    }

    func knowledgeItems() async throws -> [KnowledgeItemSummary] {
        let api: MacAPI
        do {
            api = try await ensureConnectedAPI()
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
        do {
            let remote = try await api.knowledgeItems()
            LiveStudyClient.writeCachedKnowledgeItems(remote)
            return remote
        } catch let apiError as APIError where apiError.status == 401 {
            UserDefaults.standard.set(false, forKey: connectedKey)
            throw apiError
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
    }

    func knowledgeItemDetail(_ id: String) async throws -> KnowledgeItemDetail {
        let api: MacAPI
        do {
            api = try await ensureConnectedAPI()
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
        do {
            return try await api.knowledgeItemDetail(id)
        } catch let apiError as APIError where apiError.status == 401 {
            UserDefaults.standard.set(false, forKey: connectedKey)
            throw apiError
        } catch let err as URLError {
            throw TrailError.message(Self.connectionError(err))
        }
    }

    func selectWatchTranscript(_ draft: WatchSelectionDraft) async throws -> String {
        let store = try storage()
        let candidateID = try await store.enqueueWatchSelection(draft)
        if let api = try? await ensureConnectedAPI() {
            let pendingAll = try await store.pendingWatchSelections()
            if let pending = pendingAll.first(where: { $0.candidateId == candidateID }) {
                do {
                    let receipt = try await api.selectTranscript(pending)
                    try await store.acknowledgeWatchSelection(candidateID, revision: receipt.resultingRevision)
                    if let snapshot = try? await api.event(candidateID) {
                        try await store.saveSnapshot(snapshot)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let apiError = error as? APIError
                    if apiError?.status == 401 {
                        UserDefaults.standard.set(false, forKey: connectedKey)
                    }
                    let needsAttention = [401, 409, 413, 422].contains(apiError?.status ?? 0)
                    let message = apiError?.localizedDescription
                        ?? (error as? TrailError)?.localizedDescription
                        ?? (error as? URLError).map(Self.connectionError)
                        ?? "Mac 暂时无法连接，手机已保留所选片段。"
                    try? await store.rememberWatchSelectionFailure(
                        candidateID,
                        attempt: pending.attempt,
                        message: message,
                        code: apiError?.status == 401 ? "unpaired" : apiError?.code,
                        needsAttention: needsAttention
                    )
                }
            }
        }
        return candidateID
    }

    func flush(force: Bool) async throws {
        guard !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }
        guard let api = try? await ensureConnectedAPI() else { return }
        let store = try storage()
        if force { try await store.retryWaiting() }

        // 1. Upload pending Watch audio files to Mac and clean iPhone copy only after Mac receipt
        if let audioUploads = try? await store.pendingAudioUploads() {
            for audio in audioUploads {
                try Task.checkCancellation()
                do {
                    try await api.uploadAudio(audio)
                    try await store.audioReceivedByMac(audio.id)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let apiError = error as? APIError
                    if apiError?.status == 401 {
                        UserDefaults.standard.set(false, forKey: connectedKey)
                    }
                    let needsAttention = [401, 409, 413, 422].contains(apiError?.status ?? 0)
                    let message = apiError?.localizedDescription
                        ?? (error as? TrailError)?.localizedDescription
                        ?? (error as? URLError).map(Self.connectionError)
                        ?? "Mac 暂时无法连接，录音仍安全保留在手机。"
                    try? await store.rememberAudioUploadFailure(
                        audio.id,
                        attempt: audio.attempt,
                        message: message,
                        needsAttention: needsAttention
                    )
                    if !needsAttention { return }
                }
            }
        }

        // 2. Deliver pending Watch transcript selections (reusing persisted candidate_id)
        if let selections = try? await store.pendingWatchSelections() {
            for pending in selections {
                try Task.checkCancellation()
                do {
                    let receipt = try await api.selectTranscript(pending)
                    try await store.acknowledgeWatchSelection(pending.candidateId, revision: receipt.resultingRevision)
                    if let snapshot = try? await api.event(pending.candidateId) {
                        try await store.saveSnapshot(snapshot)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let apiError = error as? APIError
                    if apiError?.status == 401 {
                        UserDefaults.standard.set(false, forKey: connectedKey)
                    }
                    let needsAttention = [401, 409, 413, 422].contains(apiError?.status ?? 0)
                    let message = apiError?.localizedDescription
                        ?? (error as? TrailError)?.localizedDescription
                        ?? (error as? URLError).map(Self.connectionError)
                        ?? "Mac 暂时无法连接，手机已保留所选片段。"
                    try? await store.rememberWatchSelectionFailure(
                        pending.candidateId,
                        attempt: pending.attempt,
                        message: message,
                        code: apiError?.status == 401 ? "unpaired" : apiError?.code,
                        needsAttention: needsAttention
                    )
                    if !needsAttention { return }
                }
            }
        }

        // 3. Deliver queued outbox commands
        while let command = try await store.nextCommand() {
            try Task.checkCancellation()
            do {
                if command.body != nil, let receipt = try await api.receipt(for: command.id) {
                    try await store.acknowledge(command, with: receipt)
                } else {
                    if let photo = try await store.photoToUpload(for: command) {
                        try await api.upload(photo)
                        try await store.photoReceived(photo.id)
                    }
                    if command.body == nil, let input = command.draft.input,
                       command.draft.type == .createEvent, input.contextPayload?.ocrEngine == "model",
                       input.selectedText.nonBlank == nil {
                        switch try await api.readPhoto(command) {
                        case .processing:
                            try await store.deferWhileProcessing(command, delayMs: 1200)
                            return
                        case let .completedDirectStudy(selectedText, contextText, receipt):
                            try await store.acknowledgeDirectPhoto(
                                command,
                                selectedText: selectedText,
                                contextText: contextText,
                                receipt: receipt
                            )
                        case let .completedTextOnly(reading):
                            let body = try await store.freeze(command, reading: reading)
                            let receipt = try await api.send(body)
                            try await store.acknowledge(command, with: receipt)
                        }
                    } else {
                        let body = try await store.freeze(command, reading: nil)
                        let receipt = try await api.send(body)
                        try await store.acknowledge(command, with: receipt)
                    }
                }
                if let snapshot = try? await api.event(command.eventId) {
                    try await store.saveSnapshot(snapshot)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                let apiError = error as? APIError
                if apiError?.status == 401 {
                    UserDefaults.standard.set(false, forKey: connectedKey)
                }
                if command.draft.type == .createEvent, apiError?.code == "duplicate_origin",
                   let snapshot = try? await api.event(command.eventId) {
                    try await store.recoverDuplicateCreate(command, snapshot: snapshot)
                    continue
                }
                let needsAttention = [401, 409, 413, 422].contains(apiError?.status ?? 0)
                let message = apiError?.localizedDescription ?? (error as? TrailError)?.localizedDescription
                    ?? (error as? URLError).map(Self.connectionError)
                    ?? "Mac 暂时无法连接，手机已保留内容。"
                try await store.rememberFailure(command, message: message,
                                                code: apiError?.status == 401 ? "unpaired" : apiError?.code,
                                                needsAttention: needsAttention)
                if apiError?.code == "revision_conflict", let snapshot = try? await api.event(command.eventId) {
                    try await store.saveSnapshot(snapshot)
                }
                if !needsAttention { return }
            }
        }
    }

    func refresh(_ id: String) async throws {
        let api = try await ensureConnectedAPI()
        let store = try storage()
        do {
            let snapshot = try await api.event(id)
            try await store.saveSnapshot(snapshot)
        } catch let apiError as APIError where apiError.status == 401 {
            UserDefaults.standard.set(false, forKey: connectedKey)
            throw apiError
        }
    }

    func observe(_ id: String) async throws {
        try await observe(id) {}
    }

    func observe(_ id: String, didUpdate: @escaping @Sendable () async -> Void) async throws {
        let api = try await ensureConnectedAPI()
        let store = try storage()
        do {
            try await store.saveSnapshot(api.event(id))
            await didUpdate()
            try await api.stream(id) { checkpoint in
                if !["pending", "streaming"].contains(checkpoint.generationStatus),
                   let snapshot = try? await api.event(id) {
                    try await store.saveSnapshot(snapshot)
                    await didUpdate()
                } else if try await store.applyCheckpoint(checkpoint, eventID: id) {
                    await didUpdate()
                }
            }
            if !Task.isCancelled, let snapshot = try? await api.event(id) {
                try await store.saveSnapshot(snapshot)
                await didUpdate()
            }
        } catch let apiError as APIError where apiError.status == 401 {
            UserDefaults.standard.set(false, forKey: connectedKey)
            throw apiError
        }
    }

    private static func connectionError(_: URLError) -> String {
        "Ponte 暂时连不上 Mac。手机已保留内容。"
    }
}
