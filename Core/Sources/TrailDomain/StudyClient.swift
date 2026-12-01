import Foundation

package struct StudyClient: Sendable {
    package var list: @Sendable () async throws -> [LocalStudy]
    package var getStudy: @Sendable (String) async throws -> LocalStudy?
    package var submit: @Sendable (StudyInput, Data?, String?) async throws -> String
    package var enqueue: @Sendable (CommandDraft, String, Int?) async throws -> Void
    package var supplyOriginal: @Sendable (String, StudyInput) async throws -> Void
    package var flush: @Sendable (Bool) async throws -> Void
    package var refresh: @Sendable (String) async throws -> Void
    package var observe: @Sendable (String, @escaping @Sendable () async -> Void) async throws -> Void
    package var resolveConflict: @Sendable (String, String, Int, Bool) async throws -> Void
    package var cancelRejected: @Sendable (String) async throws -> Void
    package var connection: @Sendable () async throws -> MacConnection?
    package var connect: @Sendable () async throws -> MacConnection
    package var watchNetwork: @Sendable () -> AsyncStream<Void>
    package var watchAudioEvents: @Sendable () -> AsyncStream<Void>
    package var cachedWatchRecordings: @Sendable () async throws -> [WatchRecordingItem]
    package var cachedWatchTranscript: @Sendable (String) async throws -> WatchTranscriptDocument?
    package var watchRecordings: @Sendable () async throws -> [WatchRecordingItem]
    package var watchTranscript: @Sendable (String) async throws -> WatchTranscriptDocument
    package var selectWatchTranscript: @Sendable (WatchSelectionDraft) async throws -> String
    package var hasDueWatchWork: @Sendable () async throws -> Bool
    package var nextRetryDelayMs: @Sendable () async throws -> Int64?
    package var retryWatchTranscription: @Sendable (String) async throws -> Void
    package var retranslateWatchTranscript: @Sendable (String) async throws -> Void
    package var watchVocabulary: @Sendable () async throws -> [WatchVocabularyEntry]
    package var saveWatchVocabulary: @Sendable (WatchVocabularyUpsertDraft) async throws -> [WatchVocabularyEntry]
    package var deleteWatchVocabulary: @Sendable (String) async throws -> [WatchVocabularyEntry]
    package var cachedModelSettings: @Sendable () -> RemoteModelSettings?
    package var modelSettings: @Sendable () async throws -> RemoteModelSettings
    package var updateModelSettings: @Sendable (RemoteModelSettingsUpdate) async throws -> RemoteModelSettings
    package var cachedKnowledgeItems: @Sendable () -> [KnowledgeItemSummary]
    package var knowledgeItems: @Sendable () async throws -> [KnowledgeItemSummary]
    package var knowledgeItemDetail: @Sendable (String) async throws -> KnowledgeItemDetail
    package var cancelQueuedCommand: @Sendable (String) async throws -> Void

    package init(
        list: @escaping @Sendable () async throws -> [LocalStudy],
        getStudy: @escaping @Sendable (String) async throws -> LocalStudy? = { _ in nil },
        submit: @escaping @Sendable (StudyInput, Data?, String?) async throws -> String,
        enqueue: @escaping @Sendable (CommandDraft, String, Int?) async throws -> Void,
        supplyOriginal: @escaping @Sendable (String, StudyInput) async throws -> Void,
        flush: @escaping @Sendable (Bool) async throws -> Void,
        refresh: @escaping @Sendable (String) async throws -> Void,
        observe: @escaping @Sendable (String, @escaping @Sendable () async -> Void) async throws -> Void,
        resolveConflict: @escaping @Sendable (String, String, Int, Bool) async throws -> Void,
        cancelRejected: @escaping @Sendable (String) async throws -> Void,
        connection: @escaping @Sendable () async throws -> MacConnection?,
        connect: @escaping @Sendable () async throws -> MacConnection,
        watchNetwork: @escaping @Sendable () -> AsyncStream<Void>,
        watchAudioEvents: @escaping @Sendable () -> AsyncStream<Void>,
        cachedWatchRecordings: @escaping @Sendable () async throws -> [WatchRecordingItem] = { [] },
        cachedWatchTranscript: @escaping @Sendable (String) async throws -> WatchTranscriptDocument? = { _ in nil },
        watchRecordings: @escaping @Sendable () async throws -> [WatchRecordingItem],
        watchTranscript: @escaping @Sendable (String) async throws -> WatchTranscriptDocument,
        selectWatchTranscript: @escaping @Sendable (WatchSelectionDraft) async throws -> String,
        hasDueWatchWork: @escaping @Sendable () async throws -> Bool = { false },
        nextRetryDelayMs: @escaping @Sendable () async throws -> Int64? = { nil },
        retryWatchTranscription: @escaping @Sendable (String) async throws -> Void = { _ in },
        retranslateWatchTranscript: @escaping @Sendable (String) async throws -> Void = { _ in },
        watchVocabulary: @escaping @Sendable () async throws -> [WatchVocabularyEntry] = { [] },
        saveWatchVocabulary: @escaping @Sendable (WatchVocabularyUpsertDraft) async throws -> [WatchVocabularyEntry] = { _ in [] },
        deleteWatchVocabulary: @escaping @Sendable (String) async throws -> [WatchVocabularyEntry] = { _ in [] },
        cachedModelSettings: @escaping @Sendable () -> RemoteModelSettings? = { nil },
        modelSettings: @escaping @Sendable () async throws -> RemoteModelSettings = {
            RemoteModelSettings(english: "chatgpt-web", siri: "chatgpt-web", siriFollowsEnglish: true, options: [])
        },
        updateModelSettings: @escaping @Sendable (RemoteModelSettingsUpdate) async throws -> RemoteModelSettings = { update in
            RemoteModelSettings(
                english: update.english ?? "chatgpt-web",
                siri: update.siri ?? update.english ?? "chatgpt-web",
                siriFollowsEnglish: update.siri == "",
                options: []
            )
        },
        cachedKnowledgeItems: @escaping @Sendable () -> [KnowledgeItemSummary] = { [] },
        knowledgeItems: @escaping @Sendable () async throws -> [KnowledgeItemSummary] = { [] },
        knowledgeItemDetail: @escaping @Sendable (String) async throws -> KnowledgeItemDetail = { id in
            KnowledgeItemDetail(
                item: .init(
                    id: id,
                    kind: "phrase",
                    canonicalExpression: "",
                    normalizedKey: "",
                    createdAtMs: 0,
                    updatedAtMs: 0,
                    relatedEventCount: 0,
                    encounterCount: 0
                ),
                senses: [],
                occurrences: []
            )
        },
        cancelQueuedCommand: @escaping @Sendable (String) async throws -> Void = { _ in }
    ) {
        self.list = list
        self.getStudy = getStudy
        self.submit = submit
        self.enqueue = enqueue
        self.supplyOriginal = supplyOriginal
        self.flush = flush
        self.refresh = refresh
        self.observe = observe
        self.resolveConflict = resolveConflict
        self.cancelRejected = cancelRejected
        self.connection = connection
        self.connect = connect
        self.watchNetwork = watchNetwork
        self.watchAudioEvents = watchAudioEvents
        self.cachedWatchRecordings = cachedWatchRecordings
        self.cachedWatchTranscript = cachedWatchTranscript
        self.watchRecordings = watchRecordings
        self.watchTranscript = watchTranscript
        self.selectWatchTranscript = selectWatchTranscript
        self.hasDueWatchWork = hasDueWatchWork
        self.nextRetryDelayMs = nextRetryDelayMs
        self.retryWatchTranscription = retryWatchTranscription
        self.retranslateWatchTranscript = retranslateWatchTranscript
        self.watchVocabulary = watchVocabulary
        self.saveWatchVocabulary = saveWatchVocabulary
        self.deleteWatchVocabulary = deleteWatchVocabulary
        self.cachedModelSettings = cachedModelSettings
        self.modelSettings = modelSettings
        self.updateModelSettings = updateModelSettings
        self.cachedKnowledgeItems = cachedKnowledgeItems
        self.knowledgeItems = knowledgeItems
        self.knowledgeItemDetail = knowledgeItemDetail
        self.cancelQueuedCommand = cancelQueuedCommand
    }
}

package struct MacConnection: Sendable {
    package let address: String

    package init(address: String) { self.address = address }
}
