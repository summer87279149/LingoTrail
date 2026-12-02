import ComposableArchitecture
import CryptoKit
import Foundation
import Testing
@testable import TrailData
@testable import TrailDomain
@testable import TrailFeatures

@Suite("Watch Audio Reception, Upload Cleanup, and Transcript Selection")
struct WatchWorkflowTests {

    @Test("StudyRepository verifies SHA-256, handles duplicate Watch transfers idempotently, rejects conflicts, and deletes local copy only after Mac receipt")
    func repositoryAudioLifecycleAndSelectionIdempotency() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lingotrail-watch-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try StudyRepository(directory: tempDir)
        let audioBytes = Data("fake-m4a-payload-for-sqlite-queue-test".utf8)
        let digest = SHA256.hash(data: audioBytes).map { String(format: "%02x", $0) }.joined()
        let fileID = UUID().uuidString.lowercased()
        let sessionID = UUID().uuidString.lowercased()

        // 1. Bad SHA-256 is rejected and leaves nothing persisted
        let badStage = tempDir.appending(path: "bad-stage.m4a")
        try audioBytes.write(to: badStage)
        await #expect(throws: TrailError.self) {
            _ = try await repo.receiveWatchAudio(
                from: badStage,
                fileId: fileID,
                expectedSha256: String(repeating: "0", count: 64),
                sessionId: sessionID,
                segmentStartMs: 0,
                segmentEndMs: 4200,
                durationMs: 4200,
                bookmarksMs: [2100]
            )
        }
        let statusBefore = try await repo.watchReceiptStatus(for: [fileID])
        #expect(statusBefore.acknowledged.isEmpty)
        #expect(statusBefore.missing == [fileID])

        // 2. Valid Watch audio persists file + metadata and reports acknowledged
        let stage1 = tempDir.appending(path: "stage1.m4a")
        try audioBytes.write(to: stage1)
        let savedID = try await repo.receiveWatchAudio(
            from: stage1,
            fileId: fileID,
            expectedSha256: digest,
            sessionId: sessionID,
            segmentStartMs: 0,
            segmentEndMs: 4200,
            durationMs: 4200,
            bookmarksMs: [2100]
        )
        #expect(savedID == fileID)

        // 3. Duplicate transfer with identical SHA-256 succeeds idempotently
        let stage2 = tempDir.appending(path: "stage2.m4a")
        try audioBytes.write(to: stage2)
        let dupID = try await repo.receiveWatchAudio(
            from: stage2,
            fileId: fileID,
            expectedSha256: digest,
            sessionId: sessionID,
            segmentStartMs: 0,
            segmentEndMs: 4200,
            durationMs: 4200,
            bookmarksMs: [2100]
        )
        #expect(dupID == fileID)

        // 4. Same file_id with different SHA-256 is rejected without overwriting
        let stageConflict = tempDir.appending(path: "stage-conflict.m4a")
        let otherBytes = Data("different-audio-bytes".utf8)
        let otherDigest = SHA256.hash(data: otherBytes).map { String(format: "%02x", $0) }.joined()
        try otherBytes.write(to: stageConflict)
        await #expect(throws: TrailError.self) {
            _ = try await repo.receiveWatchAudio(
                from: stageConflict,
                fileId: fileID,
                expectedSha256: otherDigest,
                sessionId: sessionID,
                segmentStartMs: 0,
                segmentEndMs: 4200,
                durationMs: 4200,
                bookmarksMs: []
            )
        }

        // 5. Pending upload exists on disk until Mac confirms receipt
        let pendingUploads = try await repo.pendingAudioUploads()
        #expect(pendingUploads.count == 1)
        #expect(pendingUploads[0].bookmarksMs == [2100])
        let localAudioFile = tempDir.appending(path: "Audio/\(fileID).m4a")
        #expect(FileManager.default.fileExists(atPath: localAudioFile.path))

        try await repo.audioReceivedByMac(fileID)
        #expect(!FileManager.default.fileExists(atPath: localAudioFile.path))
        #expect(try await repo.pendingAudioUploads().isEmpty)
        // Even after cleaning local .m4a copy, Watch receipt check still remembers file_id!
        let statusAfterMac = try await repo.watchReceiptStatus(for: [fileID])
        #expect(statusAfterMac.acknowledged == [fileID])

        // 6. Transcript selection persists candidate UUID before network send & reuses UUID on duplicate draft
        let draft = WatchSelectionDraft(
            fileId: fileID,
            transcriptVersion: 1,
            firstUnitId: "v1-u1",
            lastUnitId: "v1-u2",
            mode: .expression,
            selectedText: "We can tap into their experience. Let's try right away.",
            contextText: "Hey, how is the project going?",
            question: "这句话在职场里自然吗？"
        )
        let candidate1 = try await repo.enqueueWatchSelection(draft)
        let candidate2 = try await repo.enqueueWatchSelection(draft)
        #expect(candidate1 == candidate2)

        let studies = try await repo.studies()
        #expect(studies.count == 1)
        #expect(studies[0].id == candidate1)
        #expect(studies[0].resolvedSource == "watch")
        #expect(studies[0].resolvedMode == .expression)
        #expect(studies[0].revision == nil)

        try await repo.acknowledgeWatchSelection(candidate1, revision: 1)
        #expect(try await repo.pendingWatchSelections().isEmpty)
        let ackedStudies = try await repo.studies()
        #expect(ackedStudies[0].revision == 1)
    }

    @MainActor
    @Test("Opening a transcript selects nothing; tapping toggles or extends adjacent sentences for study")
    func featureBookmarkPriorityMergeAndSubmit() async throws {
        let doc = WatchTranscriptDocument(
            fileId: "11111111-2222-4333-8444-555555555555",
            transcriptVersion: 1,
            recordingSessionId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
            segmentStartMs: 0,
            segmentEndMs: 13_000,
            bookmarksMs: [3_500],
            asrEngine: "whisper.cpp",
            asrVersion: "ggml-model-whisper-turbo.bin",
            units: [
                WatchTranscriptUnit(unitId: "v1-u0", index: 0, startMs: 0, endMs: 2200, text: "Hey, how is the new project going?", speakerLabel: nil, engineScore: nil, nearBookmark: false),
                WatchTranscriptUnit(unitId: "v1-u1", index: 1, startMs: 2400, endMs: 5600, text: "We can tap into their experience right away.", speakerLabel: nil, engineScore: nil, nearBookmark: true),
                WatchTranscriptUnit(unitId: "v1-u2", index: 2, startMs: 5800, endMs: 8400, text: "That will save us two weeks.", speakerLabel: nil, engineScore: nil, nearBookmark: false),
                WatchTranscriptUnit(unitId: "v1-u3", index: 3, startMs: 8600, endMs: 11000, text: "Sounds like a solid plan.", speakerLabel: nil, engineScore: nil, nearBookmark: false),
                WatchTranscriptUnit(unitId: "v1-u4", index: 4, startMs: 11200, endMs: 13000, text: "Let's get started.", speakerLabel: nil, engineScore: nil, nearBookmark: false),
            ]
        )

        let captured = LockIsolated<WatchSelectionDraft?>(nil)
        let expectedEventID = "99999999-8888-4777-8666-555555555555"

        var initial = WatchRecordingsFeature.State()
        initial.isLoading = false

        let store = Store(initialState: initial) {
            WatchRecordingsFeature()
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
                connection: { MacConnection(address: "http://macmini.sgponte:8792") },
                connect: { MacConnection(address: "http://macmini.sgponte:8792") },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: { [] },
                watchTranscript: { _ in doc },
                selectWatchTranscript: { draft in
                    captured.setValue(draft)
                    return expectedEventID
                }
            )
        }

        await store.send(.selectRecording(doc.fileId)).finish()
        // Bookmarks mark a location. Only a tap selects a sentence.
        #expect(store.state.bookmarkedUnits.map(\.unitId) == ["v1-u1"])
        #expect(store.state.selectedStartIndex == nil)
        await store.send(.tapUnit(1)).finish()
        await store.send(.tapUnit(1)).finish()
        #expect(store.state.selectedStartIndex == nil)
        await store.send(.tapUnit(1)).finish()
        #expect(store.state.selectedStartIndex == 1)
        #expect(store.state.selectedEndIndex == 1)
        #expect(store.state.mode == StudyMode.comprehension)

        // Merge next adjacent unit (index 2)
        await store.send(.tapUnit(2)).finish()
        #expect(store.state.selectedStartIndex == 1)
        #expect(store.state.selectedEndIndex == 2)
        #expect(store.state.mergedSelectedText == "We can tap into their experience right away. That will save us two weeks.")
        // Context includes nearby sentences.
        #expect(store.state.surroundingContextText?.contains("Hey, how is the new project going?") == true)
        #expect(store.state.surroundingContextText?.contains("Sounds like a solid plan.") == true)

        let question = "tap into 还能怎么用？"
        await store.send(.set(\.question, question)).finish()
        await store.send(.tapUnit(4)).finish()
        #expect(store.state.replacementIndex == 4)
        #expect(store.state.selectedStartIndex == 1)
        #expect(store.state.selectedEndIndex == 2)
        #expect(store.state.question == question)
        await store.send(.cancelReplacement).finish()
        #expect(store.state.replacementIndex == nil)
        #expect(store.state.question == question)

        await store.send(.submitOptions(mode: .correction, question: question)).finish()

        let sent = captured.value
        #expect(sent?.firstUnitId == "v1-u1")
        #expect(sent?.lastUnitId == "v1-u2")
        #expect(sent?.mode == .correction)
        #expect(sent?.question == question)
        #expect(store.state.savedStudyID == expectedEventID)
        #expect(store.state.activeTranscript?.fileId == doc.fileId)
        #expect(store.state.selectedStartIndex == nil)
        await store.send(.closeTranscript).finish()
        await store.send(.loadedTranscript(doc, preserveSelection: true)).finish()
        #expect(store.state.activeTranscript == nil)
    }

    @Test("Watch audio uploads and transcript selections apply exponential backoff, stop on 409/422 needs_attention, and order discard after pending Watch creation")
    func backoffNeedsAttentionAndDiscardOrdering() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lingotrail-watch-backoff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try StudyRepository(directory: tempDir)
        let audioBytes = Data("backoff-test-m4a-payload".utf8)
        let digest = SHA256.hash(data: audioBytes).map { String(format: "%02x", $0) }.joined()
        let fileID = UUID().uuidString.lowercased()
        let stage = tempDir.appending(path: "stage.m4a")
        try audioBytes.write(to: stage)

        _ = try await repo.receiveWatchAudio(
            from: stage,
            fileId: fileID,
            expectedSha256: digest,
            sessionId: nil,
            segmentStartMs: 0,
            segmentEndMs: 5_000,
            durationMs: 5_000,
            recordedAtMs: 1_794_900_000_000,
            bookmarksMs: []
        )
        #expect(try await repo.hasPendingWatchWork() == true)

        // Transient failure schedules exponential backoff — not due immediately
        try await repo.rememberAudioUploadFailure(fileID, attempt: 0, message: "Ponte 暂时不可用", needsAttention: false)
        #expect(try await repo.hasPendingWatchWork() == false)
        #expect(try await repo.pendingAudioUploads().isEmpty)

        // Manual / network-recovery force flush resets backoff immediately
        try await repo.retryWaiting()
        #expect(try await repo.hasPendingWatchWork() == true)
        #expect(try await repo.pendingAudioUploads().count == 1)

        // Permanent 409/422 marks needs_attention and stops automatic retries even after retryWaiting()
        try await repo.rememberAudioUploadFailure(fileID, attempt: 1, message: "冲突", needsAttention: true)
        try await repo.retryWaiting()
        #expect(try await repo.hasPendingWatchWork() == false)
        #expect(try await repo.pendingAudioUploads().isEmpty)

        // Mark audio received, then enqueue a Watch selection while Mac is unreachable
        try await repo.audioReceivedByMac(fileID)
        let candidateID = try await repo.enqueueWatchSelection(WatchSelectionDraft(
            fileId: fileID,
            transcriptVersion: 1,
            firstUnitId: "v1-u0",
            lastUnitId: "v1-u0",
            mode: .comprehension,
            selectedText: "Let's wrap this up before noon.",
            contextText: nil,
            question: nil
        ))
        #expect(try await repo.hasPendingWatchWork() == true)

        // User taps "移到已放弃" (discard) BEFORE Mac acknowledges the Watch selection!
        _ = try await repo.enqueue(CommandDraft(type: .discard), eventID: candidateID, observedRevision: nil)
        let studiesWhileOffline = try await repo.studies()
        #expect(studiesWhileOffline.first?.isDiscarded == true)
        // Outbox MUST wait for watch_selections creation to receive revision 1 first!
        #expect(try await repo.nextCommand() == nil)

        // Selection transient failure backs off without wedging discard
        try await repo.rememberWatchSelectionFailure(
            candidateID, attempt: 0, message: "连接超时", code: nil, needsAttention: false
        )
        #expect(try await repo.hasPendingWatchWork() == false)
        let studiesWithError = try await repo.studies()
        #expect(studiesWithError.first?.commands.first?.lastError == "连接超时")

        // Once Watch selection receives revision 1 from Mac, discard becomes immediately ready with expected_revision = 1!
        try await repo.acknowledgeWatchSelection(candidateID, revision: 1)
        let nextCmd = try #require(try await repo.nextCommand())
        #expect(nextCmd.draft.type == .discard)
        let body = try await repo.freeze(nextCmd)
        let obj = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect((obj["expected_revision"] as? Int) == 1)
    }

    @MainActor
    @Test("WatchRecordingsFeature retries failed transcription and refreshes recording list")
    func featureRetriesFailedTranscription() async throws {
        let failedFileID = "22222222-3333-4444-8555-666666666666"
        let retriedID = LockIsolated<String?>(nil)
        var initial = WatchRecordingsFeature.State()
        initial.isLoading = false
        initial.recordings = [
            WatchRecordingItem(
                fileId: failedFileID,
                sessionId: nil,
                byteCount: 8192,
                createdAtMs: 1_794_900_000_000,
                segmentStartMs: 0,
                segmentEndMs: 5_000,
                bookmarksMs: [],
                localPendingUpload: false,
                macState: "failed",
                transcriptionState: "failed",
                latestTranscriptVersion: nil,
                error: "service_restarted"
            )
        ]

        let store = Store(initialState: initial) {
            WatchRecordingsFeature()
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
                connection: { MacConnection(address: "http://macmini.sgponte:8792") },
                connect: { MacConnection(address: "http://macmini.sgponte:8792") },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: {
                    [
                        WatchRecordingItem(
                            fileId: failedFileID,
                            sessionId: nil,
                            byteCount: 8192,
                            createdAtMs: 1_794_900_000_000,
                            segmentStartMs: 0,
                            segmentEndMs: 5_000,
                            bookmarksMs: [],
                            localPendingUpload: false,
                            macState: "processing",
                            transcriptionState: "running",
                            latestTranscriptVersion: nil,
                            error: nil
                        )
                    ]
                },
                watchTranscript: { _ in throw TrailError.message("not ready") },
                selectWatchTranscript: { _ in "" },
                retryWatchTranscription: { id in
                    retriedID.setValue(id)
                }
            )
        }

        await store.send(.retryTranscription(failedFileID)).finish()
        #expect(retriedID.value == failedFileID)
        #expect(store.state.recordings.first?.transcriptionState == "running")
    }

    @MainActor
    @Test("WatchRecordingsFeature manages daily vocabulary, polls running contextual translation, and submits two-line Chinese + idiomatic English dialogue")
    func bilingualFamilyDialogueVocabularyAndRetranslation() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lingotrail-vocab-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let repo = try StudyRepository(directory: tempDir)
        let cachedSample = [
            WatchVocabularyEntry(id: "v-1", term: "兜兜", note: "宝宝小名，英文写 Doudou", createdAtMs: 1000, updatedAtMs: 2000)
        ]
        try await repo.replaceCachedVocabulary(cachedSample)
        let loadedFromCache = try await repo.cachedVocabulary()
        #expect(loadedFromCache == cachedSample)

        let fileID = "33333333-4444-4555-8666-777777777777"
        let runningDoc = WatchTranscriptDocument(
            fileId: fileID,
            transcriptVersion: 1,
            recordingSessionId: "bbbbbbbb-cccc-4ddd-8eee-ffffffffffff",
            segmentStartMs: 0,
            segmentEndMs: 10_000,
            bookmarksMs: [],
            asrEngine: "whisper.cpp",
            asrVersion: "ggml-model-whisper-turbo.bin",
            translationState: "running",
            units: [
                WatchTranscriptUnit(
                    unitId: "v1-u0",
                    index: 0,
                    startMs: 0,
                    endMs: 3000,
                    text: "豆豆怎么又哭了？刚不是喂过了吗？",
                    speakerLabel: nil,
                    engineScore: nil,
                    nearBookmark: false
                ),
                WatchTranscriptUnit(
                    unitId: "v1-u1",
                    index: 1,
                    startMs: 3200,
                    endMs: 6800,
                    text: "可能还没拍出来，那你轻点，别把他弄吐了。",
                    speakerLabel: nil,
                    engineScore: nil,
                    nearBookmark: false
                ),
            ]
        )
        let translatedDoc = WatchTranscriptDocument(
            fileId: fileID,
            transcriptVersion: 1,
            recordingSessionId: "bbbbbbbb-cccc-4ddd-8eee-ffffffffffff",
            segmentStartMs: 0,
            segmentEndMs: 10_000,
            bookmarksMs: [],
            asrEngine: "whisper.cpp",
            asrVersion: "ggml-model-whisper-turbo.bin",
            translationState: "completed",
            translationModel: "chatgpt-web",
            units: [
                WatchTranscriptUnit(
                    unitId: "v1-u0",
                    index: 0,
                    startMs: 0,
                    endMs: 3000,
                    text: "兜兜怎么又哭了？刚不是喂过了吗？",
                    rawAsrText: "豆豆怎么又哭了？刚不是喂过了吗？",
                    idiomaticEnglish: "Why's Doudou crying again? Didn't we just feed him?",
                    speakerLabel: nil,
                    engineScore: nil,
                    nearBookmark: false
                ),
                WatchTranscriptUnit(
                    unitId: "v1-u1",
                    index: 1,
                    startMs: 3200,
                    endMs: 6800,
                    text: "可能还没拍出来，那你轻点，别把他弄吐了。",
                    rawAsrText: nil,
                    idiomaticEnglish: "He probably still has a burp stuck. Easy though—don't make him spit up.",
                    speakerLabel: nil,
                    engineScore: nil,
                    nearBookmark: false
                ),
            ]
        )

        let docPhase = LockIsolated<Int>(0)
        let savedVocabDrafts = LockIsolated<[WatchVocabularyUpsertDraft]>([])
        let retranslatedFileID = LockIsolated<String?>(nil)
        let submittedDraft = LockIsolated<WatchSelectionDraft?>(nil)

        var initial = WatchRecordingsFeature.State()
        initial.isLoading = false

        let store = Store(initialState: initial) {
            WatchRecordingsFeature()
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
                connection: { MacConnection(address: "http://macmini.sgponte:8792") },
                connect: { MacConnection(address: "http://macmini.sgponte:8792") },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: { [] },
                watchTranscript: { _ in
                    docPhase.value == 0 ? runningDoc : translatedDoc
                },
                selectWatchTranscript: { draft in
                    submittedDraft.setValue(draft)
                    return "evt-family-1"
                },
                retranslateWatchTranscript: { id in
                    retranslatedFileID.setValue(id)
                    docPhase.setValue(1)
                },
                watchVocabulary: { cachedSample },
                saveWatchVocabulary: { draft in
                    savedVocabDrafts.withValue { $0.append(draft) }
                    return cachedSample + [
                        WatchVocabularyEntry(id: "v-2", term: "拍嗝", note: "给宝宝拍嗝", createdAtMs: 3000, updatedAtMs: 3000)
                    ]
                },
                deleteWatchVocabulary: { _ in cachedSample }
            )
        }

        // 1. Open recording while translation is still running -> open in reading mode.
        await store.send(.selectRecording(fileID)).finish()
        #expect(store.state.isTranslationRunning == true)
        #expect(store.state.selectedStartIndex == nil)

        // Select unit 1 before contextual translation finishes
        await store.send(.tapUnit(1)).finish()
        #expect(store.state.selectedStartIndex == 1)

        // 2. Upload vocabulary from imported `.txt` file content
        await store.send(.openVocabulary).finish()
        #expect(store.state.vocabulary.count == 1)
        await store.send(.importVocabularyFileText("拍嗝：给宝宝拍嗝\n安抚奶嘴")).finish()
        #expect(store.state.vocabulary.count == 2)
        #expect(savedVocabDrafts.value.count == 1)
        await store.send(.closeVocabulary).finish()

        // 3. Trigger retranslation -> preserves unit 1 selection and populates two-line idiomatic English!
        await store.send(.retranslateCurrentTranscript).finish()
        #expect(retranslatedFileID.value == fileID)
        #expect(store.state.isTranslationRunning == false)
        #expect(store.state.selectedStartIndex == 1)
        #expect(store.state.mergedIdiomaticEnglish == "He probably still has a burp stuck. Easy though—don't make him spit up.")

        // 4. Submit selection -> sends BOTH Chinese source AND idiomatic spoken English into main library!
        await store.send(.submitSelection).finish()
        let sent = try #require(submittedDraft.value)
        #expect(sent.mode == .expression)
        #expect(sent.selectedText.contains("可能还没拍出来"))
        #expect(sent.selectedText.contains("He probably still has a burp stuck."))
        #expect(sent.contextText?.contains("Why's Doudou crying again?") == true)
    }
    @Test("Recording previews and recent transcripts survive a cold launch; older reading copies are evicted")
    func offlineReadingCache() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = try StudyRepository(directory: folder)
        let row = WatchRecordingItem(
            fileId: "12", sessionId: "session", byteCount: 128, createdAtMs: 1,
            segmentStartMs: 0, segmentEndMs: 2_000, bookmarksMs: [], localPendingUpload: false,
            macState: "processed", transcriptionState: "completed", translationState: "completed",
            latestTranscriptVersion: 1, previewText: "早上好", previewEnglish: "Good morning.", error: nil
        )
        try await repo.cacheRecordingList([row])
        for i in 0...12 {
            let doc = WatchTranscriptDocument(
                fileId: String(i), transcriptVersion: 1, recordingSessionId: "session",
                segmentStartMs: 0, segmentEndMs: 2_000, bookmarksMs: [], asrEngine: "test",
                asrVersion: "1", translationState: "completed", units: []
            )
            try await repo.cacheTranscript(doc)
        }
        let reopened = try StudyRepository(directory: folder)
        #expect(try await reopened.cachedRecordingList() == [row])
        #expect(try await reopened.cachedTranscript("0") == nil)
        #expect(try await reopened.cachedTranscript("1") != nil)
        #expect(try await reopened.cachedTranscript("12")?.recordingSessionId == "session")
    }

    @Test("LibraryFeature switches across three tabs, filters studies, and keeps watch transcript open when jumping to study")
    @MainActor
    func threeTabNavigationAndWatchReadingContinuity() async throws {
        let photoStudy = LocalStudy(
            id: "photo-1",
            input: StudyInput(selectedText: "tap into the reservoir", contextText: "water pipe analogy", sourceTitle: "Book"),
            question: "why tap into?",
            createdAtMs: 1000,
            revision: 1,
            snapshot: nil,
            source: "photo",
            mode: .comprehension
        )
        let watchStudy = LocalStudy(
            id: "watch-1",
            input: StudyInput(selectedText: "这个是正方形\nIt's a square.", contextText: nil),
            question: nil,
            createdAtMs: 2000,
            revision: 1,
            snapshot: nil,
            source: "watch",
            mode: .expression
        )
        let doc = WatchTranscriptDocument(
            fileId: "rec-1",
            transcriptVersion: 1,
            recordingSessionId: "s-1",
            segmentStartMs: 0,
            segmentEndMs: 30_000,
            bookmarksMs: [],
            asrEngine: "whisper",
            asrVersion: "1",
            translationState: "completed",
            units: [
                WatchTranscriptUnit(unitId: "u0", index: 0, startMs: 0, endMs: 2000, text: "这是什么呀？", idiomaticEnglish: "What's this?", speakerLabel: nil, engineScore: nil, nearBookmark: false),
                WatchTranscriptUnit(unitId: "u1", index: 1, startMs: 3000, endMs: 5000, text: "这个是正方形", idiomaticEnglish: "It's a square.", speakerLabel: nil, engineScore: nil, nearBookmark: false),
            ]
        )
        let recItem = WatchRecordingItem(
            fileId: "rec-1", sessionId: "s-1", byteCount: 1000, createdAtMs: 2000,
            segmentStartMs: 0, segmentEndMs: 30_000, bookmarksMs: [], localPendingUpload: false,
            macState: "completed", transcriptionState: "completed", translationState: "completed",
            latestTranscriptVersion: 1, previewText: "这个是正方形", previewEnglish: "It's a square.", error: nil
        )
        let store = Store(initialState: LibraryFeature.State(studies: [watchStudy, photoStudy], isLoading: false)) {
            LibraryFeature()
        } withDependencies: {
            $0.continuousClock = ImmediateClock()
            $0.study = StudyClient(
                list: { [watchStudy, photoStudy] },
                getStudy: { id in [watchStudy, photoStudy].first(where: { $0.id == id }) },
                submit: { _, _, _ in "" },
                enqueue: { _, _, _ in },
                supplyOriginal: { _, _ in },
                flush: { _ in },
                refresh: { _ in },
                observe: { _, _ in },
                resolveConflict: { _, _, _, _ in },
                cancelRejected: { _ in },
                connection: { MacConnection(address: "http://macmini.sgponte:8792") },
                connect: { MacConnection(address: "http://macmini.sgponte:8792") },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: { [recItem] },
                watchTranscript: { _ in doc },
                selectWatchTranscript: { _ in "watch-1" }
            )
        }

        // Source filter & search on studies tab
        await store.send(.set(\.sourceFilter, .photo)).finish()
        #expect(store.state.filteredStudies.map(\.id) == ["photo-1"])
        await store.send(.set(\.sourceFilter, .all)).finish()
        await store.send(.set(\.searchQuery, "square")).finish()
        #expect(store.state.filteredStudies.map(\.id) == ["watch-1"])
        await store.send(.set(\.searchQuery, "")).finish()

        // Open watch recording in Recordings tab
        await store.send(.openWatchRecording("rec-1")).finish()
        #expect(store.state.selectedTab == .recordings)
        #expect(store.state.watchTab.openedFileID == "rec-1")
        #expect(store.state.watchTab.activeTranscript?.units.count == 2)

        // Tap unit, submit, then open saved study — switches to Studies tab while preserving watch reading state
        await store.send(.watchTab(.tapUnit(1))).finish()
        await store.send(.watchTab(.submitSelection)).finish()
        #expect(store.state.watchTab.savedStudyID == "watch-1")
        await store.send(.watchTab(.openSavedStudy)).finish()
        #expect(store.state.selectedTab == .studies)
        #expect(store.state.selectedStudyID == "watch-1")
        #expect(store.state.watchTab.openedFileID == "rec-1")
        #expect(store.state.watchTab.activeTranscript?.fileId == "rec-1")
    }

}
