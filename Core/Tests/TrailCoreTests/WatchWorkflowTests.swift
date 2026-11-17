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
    @Test("WatchRecordingsFeature prioritizes bookmarked unit, merges contiguous segments, and submits chosen study mode")
    func featureBookmarkPriorityMergeAndSubmit() async throws {
        let doc = WatchTranscriptDocument(
            fileId: "11111111-2222-4333-8444-555555555555",
            transcriptVersion: 1,
            recordingSessionId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
            segmentStartMs: 0,
            segmentEndMs: 12_000,
            bookmarksMs: [3_500],
            asrEngine: "whisper.cpp",
            asrVersion: "ggml-model-whisper-turbo.bin",
            units: [
                WatchTranscriptUnit(unitId: "v1-u0", index: 0, startMs: 0, endMs: 2200, text: "Hey, how is the new project going?", speakerLabel: nil, engineScore: nil, nearBookmark: false),
                WatchTranscriptUnit(unitId: "v1-u1", index: 1, startMs: 2400, endMs: 5600, text: "We can tap into their experience right away.", speakerLabel: nil, engineScore: nil, nearBookmark: true),
                WatchTranscriptUnit(unitId: "v1-u2", index: 2, startMs: 5800, endMs: 8400, text: "That will save us two weeks.", speakerLabel: nil, engineScore: nil, nearBookmark: false),
                WatchTranscriptUnit(unitId: "v1-u3", index: 3, startMs: 8600, endMs: 11000, text: "Sounds like a solid plan.", speakerLabel: nil, engineScore: nil, nearBookmark: false),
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
        // Auto-selects the bookmarked unit (index 1) first!
        #expect(store.withState { $0.bookmarkedUnits.map(\.unitId) } == ["v1-u1"])
        #expect(store.withState(\.selectedStartIndex) == 1)
        #expect(store.withState(\.selectedEndIndex) == 1)
        #expect(store.withState(\.mode) == StudyMode.comprehension)

        // Merge next adjacent unit (index 2)
        await store.send(.mergeNext).finish()
        #expect(store.withState(\.selectedStartIndex) == 1)
        #expect(store.withState(\.selectedEndIndex) == 2)
        #expect(store.withState(\.mergedSelectedText) == "We can tap into their experience right away. That will save us two weeks.")
        // Context automatically includes 1 unit before (u0) and 1 unit after (u3)
        #expect(store.withState { $0.surroundingContextText?.contains("Hey, how is the new project going?") } == true)
        #expect(store.withState { $0.surroundingContextText?.contains("Sounds like a solid plan.") } == true)

        // Switch mode to correction and submit
        await store.send(.selectMode(.correction)).finish()
        await store.send(.submitSelection).finish()

        let sent = captured.value
        #expect(sent?.firstUnitId == "v1-u1")
        #expect(sent?.lastUnitId == "v1-u2")
        #expect(sent?.mode == .correction)
    }
}
