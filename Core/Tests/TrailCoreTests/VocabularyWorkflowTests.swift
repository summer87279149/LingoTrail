import ComposableArchitecture
import Foundation
import Testing
@testable import TrailData
@testable import TrailDomain
@testable import TrailFeatures

@Suite("Way B Manual Vocabulary Curation, Optimistic Outbox Pills, and Vocabulary Library")
struct VocabularyWorkflowTests {
    @Test("APIJSON decodes V3 snapshots cleanly and decodes V4 candidates, occurrences, and vocabulary details")
    func decodesV3AndV4Payloads() throws {
        let legacyV3 = """
        {
          "event": {"id": "evt-legacy", "revision": 2, "status": "active", "mastery_rating": 0},
          "inputs": [{"version": 1, "selected_text": "Take a rain check.", "context_text": null}],
          "messages": [{
            "id": "msg-legacy",
            "input_version": 1,
            "message_index": 2,
            "role": "assistant",
            "generation_status": "completed",
            "content_revision": 1,
            "content_markdown": "这次先改天再约。",
            "favorited_at_ms": null,
            "error_code": null
          }]
        }
        """.data(using: .utf8)!
        let decodedLegacy = try APIJSON.decode(EventSnapshot.self, from: legacyV3)
        #expect(decodedLegacy.occurrences.isEmpty)
        #expect(decodedLegacy.messages.first?.candidates.isEmpty == true)

        let v4 = """
        {
          "event": {"id": "evt-v4", "revision": 4, "status": "active", "mastery_rating": 3},
          "inputs": [{"version": 1, "selected_text": "She called it a day after wrapping up.", "context_text": null}],
          "messages": [{
            "id": "msg-v4",
            "input_version": 1,
            "message_index": 2,
            "role": "assistant",
            "generation_status": "completed",
            "content_revision": 2,
            "content_markdown": "她忙完后决定今天就到这里。",
            "favorited_at_ms": null,
            "error_code": null,
            "candidates": [{
              "index": 1,
              "surface_text": "called it a day",
              "canonical_expression": "call it a day",
              "kind": "phrase",
              "short_gloss": "到此为止；收工",
              "origin_kind": "source_text",
              "anchor_field": "selected_text"
            }]
          }],
          "occurrences": [{
            "id": "occ-1",
            "input_version": 1,
            "item_id": "item-1",
            "canonical_expression": "call it a day",
            "kind": "phrase",
            "sense_id": "sense-1",
            "sense_summary": "到此为止；收工",
            "source_message_id": "msg-v4",
            "origin_kind": "source_text",
            "anchor_field": "selected_text",
            "surface_text": "called it a day",
            "start_utf16": 4,
            "end_utf16": 19,
            "contextual_meaning": "到此为止；收工",
            "managed_by": "user",
            "status": "active"
          }]
        }
        """.data(using: .utf8)!
        let decodedV4 = try APIJSON.decode(EventSnapshot.self, from: v4)
        #expect(decodedV4.messages.first?.candidates.count == 1)
        #expect(decodedV4.messages.first?.candidates.first?.canonicalExpression == "call it a day")
        #expect(decodedV4.occurrences.count == 1)
        #expect(decodedV4.occurrences.first?.senseSummary == "到此为止；收工")

        let itemListData = """
        {
          "items": [{
            "id": "item-1",
            "language_tag": "en",
            "kind": "phrase",
            "canonical_expression": "call it a day",
            "normalized_key": "call it a day",
            "created_at_ms": 1000,
            "updated_at_ms": 2000,
            "related_event_count": 2,
            "encounter_count": 2,
            "sense_count": 1,
            "sense_summary": "到此为止；收工"
          }]
        }
        """.data(using: .utf8)!
        struct ItemsBox: Decodable { let items: [KnowledgeItemSummary] }
        let itemsBox = try APIJSON.decode(ItemsBox.self, from: itemListData)
        #expect(itemsBox.items.first?.kindTitle == "短语")
        #expect(itemsBox.items.first?.senseSummary == "到此为止；收工")
    }

    @Test("LocalStudy.activeOccurrences reflects optimistic add/dismiss and candidate matching while ignoring failed/cancelled commands")
    func activeOccurrencesAndCandidateMatching() {
        let input = StudyInput(selectedText: "She called it a day and wrapped up early.", contextText: nil)
        let candidate = MessageCandidate(
            index: 1,
            surfaceText: "called it a day",
            canonicalExpression: "call it a day",
            kind: "phrase",
            shortGloss: "收工；到此为止",
            originKind: "source_text",
            anchorField: "selected_text"
        )
        let confirmed = StudyOccurrence(
            id: "occ-confirmed",
            inputVersion: 1,
            itemId: "item-1",
            canonicalExpression: "wrap up",
            kind: "phrase",
            senseSummary: "收尾；完成",
            originKind: "source_text",
            anchorField: "selected_text",
            surfaceText: "wrapped up",
            status: "active"
        )
        let snapshot = EventSnapshot(
            event: .init(id: "evt-1", revision: 3, status: "active", masteryRating: 0),
            inputs: [.init(version: 1, selectedText: input.selectedText, contextText: nil)],
            messages: [
                StudyMessage(
                    id: "msg-1",
                    inputVersion: 1,
                    messageIndex: 2,
                    role: "assistant",
                    generationStatus: "completed",
                    contentRevision: 1,
                    contentMarkdown: "她提前收工结束了工作。",
                    candidates: [candidate]
                )
            ],
            occurrences: [confirmed]
        )

        var study = LocalStudy(
            id: "evt-1",
            input: input,
            question: nil,
            createdAtMs: 1000,
            revision: 3,
            snapshot: snapshot
        )

        #expect(study.activeOccurrences.map(\.id) == ["occ-confirmed"])
        #expect(study.matchingActiveOccurrence(for: candidate) == nil)

        // Optimistic add from candidate pill
        let pendingAdd = QueuedCommand(
            id: "cmd-add",
            eventId: "evt-1",
            sequence: 1,
            draft: CommandDraft(
                type: .addOccurrence,
                inputVersion: 1,
                messageId: "msg-1",
                originKind: "source_text",
                anchorField: "selected_text",
                surfaceText: "called it a day",
                canonicalExpression: "call it a day",
                occurrenceKind: "phrase",
                senseSummary: "收工；到此为止"
            ),
            initialRevision: 3,
            body: nil,
            state: "queued",
            attempt: 0,
            nextAttemptAtMs: 0,
            lastError: nil,
            errorCode: nil
        )
        study.commands = [pendingAdd]
        #expect(study.activeOccurrences.count == 2)
        let matched = study.matchingActiveOccurrence(for: candidate)
        #expect(matched?.id == "pending:cmd-add")
        #expect(matched?.senseSummary == "收工；到此为止")

        // Cancelled or needs_attention commands do not show ghost pending pills or hide confirmed items
        var cancelledDismiss = QueuedCommand(
            id: "cmd-dismiss-cancelled",
            eventId: "evt-1",
            sequence: 2,
            draft: CommandDraft(
                type: .editOccurrence,
                occurrenceId: "occ-confirmed",
                occurrenceStatus: "dismissed"
            ),
            initialRevision: 3,
            body: nil,
            state: "cancelled",
            attempt: 0,
            nextAttemptAtMs: 0,
            lastError: nil,
            errorCode: nil
        )
        study.commands = [pendingAdd, cancelledDismiss]
        #expect(study.activeOccurrences.contains(where: { $0.id == "occ-confirmed" }))

        cancelledDismiss.state = "queued"
        study.commands = [pendingAdd, cancelledDismiss]
        #expect(!study.activeOccurrences.contains(where: { $0.id == "occ-confirmed" }))
        #expect(study.activeOccurrences.map(\.id) == ["pending:cmd-add"])
    }

    @Test("StudyRepository cancels only unfrozen non-create outbox commands and inserts remote snapshot on saveSnapshot")
    func repositoryCancelQueuedAndSaveRemoteSnapshot() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lingotrail-vocab-repo-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = try StudyRepository(directory: dir)

        let (studyID, createCmdID) = try await repo.submitSiri(
            original: "Let's touch base tomorrow.",
            context: nil,
            question: nil
        )
        // Queue an add_occurrence (cannot freeze create_event without flushing, so sequence=2 has request_body == nil)
        let addCmdID = try await repo.enqueue(
            CommandDraft(
                type: .addOccurrence,
                inputVersion: 1,
                originKind: "source_text",
                anchorField: "selected_text",
                surfaceText: "touch base"
            ),
            eventID: studyID,
            observedRevision: nil
        )

        // Attempt to cancel the create_event command must be ignored; cancelling add_occurrence succeeds
        try await repo.cancelQueuedCommand(createCmdID)
        try await repo.cancelQueuedCommand(addCmdID)

        let afterCancel = try #require(await repo.study(id: studyID))
        #expect(afterCancel.commands.first(where: { $0.id == createCmdID })?.state == "queued")
        #expect(afterCancel.commands.contains(where: { $0.id == addCmdID }) == false)
        #expect(afterCancel.activeOccurrences.isEmpty)

        // Remote-only snapshot fetched from Mac is inserted into local_studies so VocabularyLibrary can jump to it
        let remoteID = "remote-workbench-event"
        let remoteSnap = EventSnapshot(
            event: .init(id: remoteID, revision: 1, status: "active", masteryRating: 0, source: "photo", mode: .comprehension),
            inputs: [.init(version: 1, selectedText: "Out of the blue", contextText: "He called out of the blue.")],
            messages: []
        )
        try await repo.saveSnapshot(remoteSnap)
        let inserted = try await repo.study(id: remoteID)
        #expect(inserted?.displayText == "Out of the blue")
        #expect(inserted?.revision == 1)

        // Freezing a command prevents cancelQueuedCommand from cancelling an already in-flight payload
        let frozenCmdID = try await repo.enqueue(
            CommandDraft(
                type: .addOccurrence,
                inputVersion: 1,
                originKind: "source_text",
                anchorField: "selected_text",
                surfaceText: "out of the blue"
            ),
            eventID: remoteID,
            observedRevision: 1
        )
        let afterFrozenEnqueue = try #require(await repo.study(id: remoteID))
        let frozenCmd = try #require(afterFrozenEnqueue.commands.first(where: { $0.id == frozenCmdID }))
        _ = try await repo.freeze(frozenCmd)
        try await repo.cancelQueuedCommand(frozenCmdID)
        let afterFrozenCancelAttempt = try #require(await repo.study(id: remoteID))
        #expect(afterFrozenCancelAttempt.commands.first(where: { $0.id == frozenCmdID })?.state == "sending")
    }

    @MainActor
    @Test("VocabularyLibraryFeature filters items, loads detail, and jumps to both local and remote-only studies in LibraryFeature")
    func vocabularyLibraryAndNavigation() async {
        let items = [
            KnowledgeItemSummary(
                id: "item-call-it-a-day",
                kind: "phrase",
                canonicalExpression: "call it a day",
                normalizedKey: "call it a day",
                createdAtMs: 1000,
                updatedAtMs: 2000,
                relatedEventCount: 1,
                encounterCount: 1,
                senseCount: 1,
                senseSummary: "到此为止；收工"
            ),
            KnowledgeItemSummary(
                id: "item-wrap-up",
                kind: "word",
                canonicalExpression: "resilient",
                normalizedKey: "resilient",
                createdAtMs: 900,
                updatedAtMs: 1500,
                relatedEventCount: 1,
                encounterCount: 1,
                senseCount: 1,
                senseSummary: "有韧性的"
            ),
        ]
        let remoteDetail = KnowledgeItemDetail(
            item: .init(
                id: "item-call-it-a-day",
                kind: "phrase",
                canonicalExpression: "call it a day",
                normalizedKey: "call it a day",
                createdAtMs: 1000,
                updatedAtMs: 2000,
                relatedEventCount: 1,
                encounterCount: 1
            ),
            senses: [.init(id: "sense-1", senseSummary: "到此为止；收工", createdAtMs: 1000, updatedAtMs: 2000)],
            occurrences: [
                .init(
                    id: "occ-remote",
                    eventId: "remote-study-id",
                    inputVersion: 1,
                    senseId: "sense-1",
                    senseSummary: "到此为止；收工",
                    originKind: "source_text",
                    surfaceText: "called it a day",
                    source: "photo",
                    selectedText: "We called it a day at six."
                )
            ]
        )

        let existingStudy = LocalStudy(
            id: "local-study-id",
            input: StudyInput(selectedText: "Stay resilient.", contextText: nil),
            question: nil,
            createdAtMs: 1000,
            revision: 1,
            snapshot: nil
        )
        let fetchedRemoteStudy = LocalStudy(
            id: "remote-study-id",
            input: StudyInput(selectedText: "We called it a day at six.", contextText: nil),
            question: nil,
            createdAtMs: 2000,
            revision: 2,
            snapshot: nil
        )

        let storedStudies = LockIsolated<[LocalStudy]>([existingStudy])
        let cancelledIDs = LockIsolated<[String]>([])

        let store = Store(initialState: LibraryFeature.State(studies: [existingStudy], isLoading: false)) {
            LibraryFeature()
        } withDependencies: {
            $0.continuousClock = ImmediateClock()
            $0.study = StudyClient(
                list: { storedStudies.value },
                getStudy: { id in storedStudies.value.first(where: { $0.id == id }) },
                submit: { _, _, _ in "" },
                enqueue: { _, _, _ in },
                supplyOriginal: { _, _ in },
                flush: { _ in },
                refresh: { id in
                    if id == "remote-study-id" {
                        storedStudies.withValue { list in
                            if !list.contains(where: { $0.id == id }) {
                                list.insert(fetchedRemoteStudy, at: 0)
                            }
                        }
                    }
                },
                observe: { _, _ in },
                resolveConflict: { _, _, _, _ in },
                cancelRejected: { _ in },
                connection: { MacConnection(address: "http://macmini.sgponte:8792") },
                connect: { MacConnection(address: "http://macmini.sgponte:8792") },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: { [] },
                watchTranscript: { _ in fatalError() },
                selectWatchTranscript: { _ in "" },
                knowledgeItems: { items },
                knowledgeItemDetail: { _ in remoteDetail },
                cancelQueuedCommand: { id in cancelledIDs.withValue { $0.append(id) } }
            )
        }

        // Open Vocabulary Library sheet, filter, expand detail, and jump to a remote-only study.
        // Do not `.finish()` `.openVocabularyLibrary` before dismissing because TCA PresentationReducer
        // keeps a long-lived observation effect alive until the sheet becomes nil.
        let openRemoteTask = store.send(.openVocabularyLibrary)
        #expect(store.state.vocabularyLibrary != nil)

        await store.send(.vocabularyLibrary(.presented(.start))).finish()
        #expect(store.state.vocabularyLibrary?.items.count == 2)
        #expect(store.state.vocabularyLibrary?.filteredItems.count == 2)

        await store.send(.vocabularyLibrary(.presented(.set(\.selectedKind, "phrase")))).finish()
        #expect(store.state.vocabularyLibrary?.filteredItems.map(\.id) == ["item-call-it-a-day"])

        await store.send(.vocabularyLibrary(.presented(.set(\.selectedKind, "all")))).finish()
        await store.send(.vocabularyLibrary(.presented(.set(\.searchQuery, "韧性")))).finish()
        #expect(store.state.vocabularyLibrary?.filteredItems.map(\.id) == ["item-wrap-up"])

        await store.send(.vocabularyLibrary(.presented(.selectItem("item-call-it-a-day")))).finish()
        #expect(store.state.vocabularyLibrary?.selectedDetail?.occurrences.first?.eventId == "remote-study-id")

        await store.send(.vocabularyLibrary(.presented(.openOccurrenceStudy("remote-study-id")))).finish()
        await openRemoteTask.finish()
        #expect(store.state.vocabularyLibrary == nil)
        #expect(store.state.navigation == ["remote-study-id"])

        // Opening an already-cached local study jumps immediately
        let openLocalTask = store.send(.openVocabularyLibrary)
        await store.send(.vocabularyLibrary(.presented(.openOccurrenceStudy("local-study-id")))).finish()
        await openLocalTask.finish()
        #expect(store.state.vocabularyLibrary == nil)
        #expect(store.state.navigation == ["local-study-id"])

        // Cancelling a pending queued occurrence delegates to StudyClient.cancelQueuedCommand
        await store.send(.cancelQueuedOccurrence("pending-cmd-123")).finish()
        #expect(cancelledIDs.value == ["pending-cmd-123"])
    }

    @Test("VocabularyLibraryFeature seeds offline cache, tracks offlineHint without false empty state, and clears it on reload")
    @MainActor
    func vocabularyLibraryOfflineCacheAndEmptyBehavior() async throws {
        let cached = [
            KnowledgeItemSummary(
                id: "item-cached",
                kind: "word",
                canonicalExpression: "resilient",
                normalizedKey: "resilient",
                createdAtMs: 1_763_400_000_000,
                updatedAtMs: 1_763_400_100_000,
                relatedEventCount: 1,
                encounterCount: 1,
                senseCount: 1,
                senseSummary: "有韧性的"
            )
        ]
        let isOnline = LockIsolated(false)
        let remoteItems = [
            KnowledgeItemSummary(
                id: "item-fresh",
                kind: "phrase",
                canonicalExpression: "hang in there",
                normalizedKey: "hang in there",
                createdAtMs: 1_763_400_200_000,
                updatedAtMs: 1_763_400_300_000,
                relatedEventCount: 1,
                encounterCount: 1,
                senseCount: 1,
                senseSummary: "坚持住"
            )
        ]

        let cachedStore = TestStore(initialState: VocabularyLibraryFeature.State()) {
            VocabularyLibraryFeature()
        } withDependencies: {
            $0.study = StudyClient(
                list: { [] },
                submit: { _, _, _ in "" },
                enqueue: { _, _, _ in },
                supplyOriginal: { _, _ in },
                flush: { _ in },
                refresh: { _ in },
                observe: { _, _ in },
                resolveConflict: { _, _, _, _ in },
                cancelRejected: { _ in },
                connection: { nil },
                connect: { MacConnection(address: "http://macmini.sgponte:8792") },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: { [] },
                watchTranscript: { _ in fatalError() },
                selectWatchTranscript: { _ in "" },
                cachedKnowledgeItems: { cached },
                knowledgeItems: {
                    if !isOnline.value {
                        throw TrailError.message("离线了")
                    }
                    return remoteItems
                }
            )
        }

        await cachedStore.send(.start) {
            $0.items = cached
            $0.isLoading = false
        }
        await cachedStore.receive(.loadFailed("离线了")) {
            $0.offlineHint = "离线了"
        }

        // Coming back online and reloading replaces items and clears offlineHint
        isOnline.setValue(true)
        await cachedStore.send(.reload) {
            $0.offlineHint = nil
        }
        await cachedStore.receive(.loadedItems(remoteItems)) {
            $0.items = remoteItems
        }

        // 2. Offline with NO cached items preserves items == [] and offlineHint != nil (never shows "词库目前为空")
        let emptyOfflineStore = TestStore(initialState: VocabularyLibraryFeature.State()) {
            VocabularyLibraryFeature()
        } withDependencies: {
            $0.study = StudyClient(
                list: { [] },
                submit: { _, _, _ in "" },
                enqueue: { _, _, _ in },
                supplyOriginal: { _, _ in },
                flush: { _ in },
                refresh: { _ in },
                observe: { _, _ in },
                resolveConflict: { _, _, _, _ in },
                cancelRejected: { _ in },
                connection: { nil },
                connect: { MacConnection(address: "http://macmini.sgponte:8792") },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: { [] },
                watchTranscript: { _ in fatalError() },
                selectWatchTranscript: { _ in "" },
                cachedKnowledgeItems: { [] },
                knowledgeItems: { throw TrailError.message("尚未连接 Mac") }
            )
        }

        await emptyOfflineStore.send(.start)
        await emptyOfflineStore.receive(.loadFailed("尚未连接 Mac")) {
            $0.isLoading = false
            $0.offlineHint = "尚未连接 Mac"
        }
    }

    @Test("StudyRepository distinguishes unfrozen queued add_occurrence (cancellable) from frozen command (protected)")
    func frozenVsUnfrozenOccurrenceCommand() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lingotrail-frozen-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try StudyRepository(directory: dir)
        let studyID = UUID().uuidString.lowercased()
        let msgID = UUID().uuidString.lowercased()
        let snapshot = EventSnapshot(
            event: .init(id: studyID, revision: 1, status: "active", masteryRating: 0),
            inputs: [.init(version: 1, selectedText: "I tapped into their notes.", contextText: nil)],
            messages: [
                .init(
                    id: msgID,
                    inputVersion: 1,
                    messageIndex: 1,
                    role: "assistant",
                    generationStatus: "completed",
                    contentRevision: 1,
                    contentMarkdown: "说明",
                    favoritedAtMs: nil,
                    errorCode: nil,
                    candidates: []
                )
            ],
            occurrences: []
        )
        try await repo.saveSnapshot(snapshot)

        // Enqueue 1 unfrozen occurrence + 1 frozen occurrence
        try await repo.enqueue(
            CommandDraft(
                type: .addOccurrence,
                inputVersion: 1,
                messageId: msgID,
                originKind: "source_text",
                anchorField: "selected_text",
                surfaceText: "tapped into"
            ),
            eventID: studyID,
            observedRevision: 1
        )
        try await repo.enqueue(
            CommandDraft(
                type: .addOccurrence,
                inputVersion: 1,
                messageId: msgID,
                originKind: "source_text",
                anchorField: "selected_text",
                surfaceText: "notes"
            ),
            eventID: studyID,
            observedRevision: 1
        )

        let studyBefore = try #require(await repo.study(id: studyID))
        let unfrozen = try #require(studyBefore.commands.first(where: { $0.draft.surfaceText == "tapped into" }))
        let frozenTarget = try #require(studyBefore.commands.first(where: { $0.draft.surfaceText == "notes" }))
        #expect(unfrozen.state == "queued" && unfrozen.body == nil)

        // Freeze the second command cleanly
        _ = try await repo.freeze(frozenTarget)
        let afterFreeze = try #require(await repo.study(id: studyID))
        let frozen = try #require(afterFreeze.commands.first(where: { $0.id == frozenTarget.id }))
        #expect(frozen.body != nil)

        // Attempting to cancel frozen command must preserve it; cancelling unfrozen removes only the unfrozen one
        try await repo.cancelQueuedCommand(frozen.id)
        try await repo.cancelQueuedCommand(unfrozen.id)
        let afterCancel = try #require(await repo.study(id: studyID))
        #expect(afterCancel.commands.contains(where: { $0.id == frozen.id }))
        #expect(!afterCancel.commands.contains(where: { $0.id == unfrozen.id }))
    }
}
