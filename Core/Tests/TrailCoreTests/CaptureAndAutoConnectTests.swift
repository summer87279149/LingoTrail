import ComposableArchitecture
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
@testable import TrailData
@testable import TrailDomain
@testable import TrailFeatures

@Suite("Direct Model Vision Switch, Low-Pixel Compression, Text-Only Local OCR, and Auto-Connect")
struct CaptureAndAutoConnectTests {

    private static func makeLargeEnglishPhotoData(width: Int = 3200, height: Int = 2400, text: String? = "Tap into their experience.") throws -> Data {
        #if canImport(UIKit)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let image = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            if let text, !text.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.boldSystemFont(ofSize: 120),
                    .foregroundColor: UIColor.black
                ]
                NSString(string: text).draw(at: CGPoint(x: 160, y: height / 2 - 80), withAttributes: attrs)
            }
        }
        return try #require(image.jpegData(compressionQuality: 0.95))
        #else
        throw TrailError.message("UIKit required for simulator image rendering test")
        #endif
    }

    @Test("PhotoRecognition downscales 3200x2400 photo to 1280px long side and ~100KB JPEG, skipping or running Vision on demand")
    func photoCompressionAndConditionalVision() async throws {
        let highResData = try Self.makeLargeEnglishPhotoData(width: 3200, height: 2400, text: "Tap into their experience.")
        #expect(highResData.count > 100_000)

        // 1. Direct model vision ON -> useVision == false: skips Vision OCR, caps long side at 1280px
        let directPrepared = try await PhotoRecognition.prepare(highResData, crop: nil, useVision: false)
        #expect(directPrepared.width == 1280)
        #expect(directPrepared.height == 960)
        #expect(directPrepared.blocks.isEmpty)
        #expect(directPrepared.words.isEmpty)
        #expect(directPrepared.jpeg.count < 350_000)

        // 2. Direct model vision OFF -> useVision == true: runs local Vision OCR on the 1280x960 image
        let localPrepared = try await PhotoRecognition.prepare(highResData, crop: nil, useVision: true)
        #expect(localPrepared.width == 1280)
        #expect(localPrepared.height == 960)
        let joined = localPrepared.blocks.map(\.text).joined(separator: " ")
        #expect(joined.lowercased().contains("tap into"))
    }

    @MainActor
    @Test("CaptureFeature sends photo with empty selectedText when directModelVision is ON, and sends ONLY text (nil JPEG) when OFF")
    func captureFeatureSwitchBehaviorAndEmptyOCRSafety() async throws {
        struct SubmittedCall: Sendable {
            let input: StudyInput
            let jpeg: Data?
            let question: String?
        }

        let submissions = LockIsolated<[SubmittedCall]>([])
        let prepareFlags = LockIsolated<[Bool]>([])
        let fakeJPEG = Data("compact-1280-jpeg".utf8)

        var stateOn = CaptureFeature.State()
        stateOn.$directModelVision.withLock { $0 = true }
        stateOn.question = "这句话语气正式吗？"

        let storeOn = Store(initialState: stateOn) {
            CaptureFeature()
        } withDependencies: {
            $0.uuid = .incrementing
            $0.photo = PhotoClient(prepare: { _, _, useVision in
                prepareFlags.withValue { $0.append(useVision) }
                return PreparedPhoto(jpeg: fakeJPEG, width: 1280, height: 960, blocks: [], words: [], recognitionFailed: false)
            })
            $0.study = StudyClient(
                list: { [] },
                submit: { input, jpeg, question in
                    submissions.withValue { $0.append(SubmittedCall(input: input, jpeg: jpeg, question: question)) }
                    return "ev-direct-1"
                },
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
                watchTranscript: { _ in throw TrailError.message("unused") },
                selectWatchTranscript: { _ in "" }
            )
        }

        // Case A: Switch ON -> skips local Vision (`useVision == false`), uploads JPEG, `ocrEngine == "model"`
        await storeOn.send(.load(Data([0xFF, 0xD8, 0xFF]))).finish()
        #expect(prepareFlags.value == [false])
        #expect(submissions.value.count == 1)
        #expect(submissions.value[0].jpeg == fakeJPEG)
        #expect(submissions.value[0].input.selectedText == "")
        #expect(submissions.value[0].input.contextPayload?.ocrEngine == "model")
        #expect(submissions.value[0].question == "这句话语气正式吗？")

        // Case B: Switch OFF + recognized text -> runs local Vision (`useVision == true`), `jpeg == nil` (NO photo uploaded!)
        let stateOff = CaptureFeature.State()
        stateOff.$directModelVision.withLock { $0 = false }

        let storeOff = Store(initialState: stateOff) {
            CaptureFeature()
        } withDependencies: {
            $0.uuid = .incrementing
            $0.photo = PhotoClient(prepare: { _, _, useVision in
                prepareFlags.withValue { $0.append(useVision) }
                let block = OCRBlock(id: "0", text: "We pulled off a miracle.", bbox: ImageBox(visionRect: CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.1)))
                return PreparedPhoto(jpeg: fakeJPEG, width: 1280, height: 960, blocks: [block], words: [], recognitionFailed: false)
            })
            $0.study = StudyClient(
                list: { [] },
                submit: { input, jpeg, question in
                    submissions.withValue { $0.append(SubmittedCall(input: input, jpeg: jpeg, question: question)) }
                    return "ev-local-1"
                },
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
                watchTranscript: { _ in throw TrailError.message("unused") },
                selectWatchTranscript: { _ in "" }
            )
        }

        await storeOff.send(.load(Data([0xFF, 0xD8, 0xFF]))).finish()
        #expect(prepareFlags.value == [false, true])
        #expect(submissions.value.count == 2)
        #expect(submissions.value[1].jpeg == nil)
        #expect(submissions.value[1].input.selectedText == "We pulled off a miracle.")
        #expect(submissions.value[1].input.contextPayload?.ocrEngine == "apple_vision")

        // Case C: Switch OFF + empty Vision OCR -> NEVER uploads photo behind user's back; stays on editor until user types text or toggles ON
        let stateEmpty = CaptureFeature.State()
        stateEmpty.$directModelVision.withLock { $0 = false }
        let storeEmpty = Store(initialState: stateEmpty) {
            CaptureFeature()
        } withDependencies: {
            $0.uuid = .incrementing
            $0.photo = PhotoClient(prepare: { _, _, _ in
                PreparedPhoto(jpeg: fakeJPEG, width: 1280, height: 960, blocks: [], words: [], recognitionFailed: false)
            })
            $0.study = StudyClient(
                list: { [] },
                submit: { input, jpeg, question in
                    submissions.withValue { $0.append(SubmittedCall(input: input, jpeg: jpeg, question: question)) }
                    return "ev-switched-on"
                },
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
                watchTranscript: { _ in throw TrailError.message("unused") },
                selectWatchTranscript: { _ in "" }
            )
        }

        await storeEmpty.send(.load(Data([0xFF, 0xD8, 0xFF]))).finish()
        #expect(submissions.value.count == 2) // Not submitted!
        #expect(storeEmpty.state.message?.contains("没识别到英文") == true)

        // Flipping directModelVision ON from the editor automatically re-prepares and submits the photo!
        await storeEmpty.send(.setDirectModelVision(true)).finish()
        #expect(submissions.value.count == 3)
        #expect(submissions.value[2].jpeg == fakeJPEG)
        #expect(submissions.value[2].input.contextPayload?.ocrEngine == "model")
    }

    @Test("StudyRepository stores zero photo files when jpeg is nil, and updates selectedText + deletes photo on acknowledgeDirectPhoto")
    func repositoryTextOnlyVsDirectPhotoLifecycle() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lingotrail-photo-mode-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try StudyRepository(directory: tempDir)

        // 1. Text-only local OCR (`jpeg: nil`)
        let localPhotoID = UUID().uuidString.lowercased()
        let localCtx = PhotoContext(
            photoId: localPhotoID, sceneCategory: .book, imageWidth: 1280, imageHeight: 960,
            ocrEngine: "apple_vision", ocrBlocks: [], selectedBlockIds: []
        )
        let localEventID = try await repo.submit(
            StudyInput(selectedText: "Tap into their experience.", contextText: nil, contextPayload: localCtx),
            jpeg: nil,
            question: nil
        )
        let localJPGPath = tempDir.appending(path: "Photos/\(localPhotoID).jpg")
        #expect(!FileManager.default.fileExists(atPath: localJPGPath.path))

        let cmd1 = try #require(try await repo.nextCommand())
        #expect(cmd1.eventId == localEventID)
        #expect(try await repo.photoToUpload(for: cmd1) == nil)
        let frozenBytes = try await repo.freeze(cmd1)
        #expect(!frozenBytes.isEmpty)
        try await repo.acknowledge(cmd1, with: CommandReceipt(
            commandId: cmd1.id, eventId: localEventID, resultingRevision: 1, messageId: UUID().uuidString.lowercased(), inputVersion: 1
        ))

        // 2. Direct model vision (`jpeg != nil`)
        let directPhotoID = UUID().uuidString.lowercased()
        let directCtx = PhotoContext(
            photoId: directPhotoID, sceneCategory: .game, imageWidth: 1280, imageHeight: 720,
            ocrEngine: "model", ocrBlocks: [], selectedBlockIds: []
        )
        let jpegBytes = Data("sample-direct-jpeg-bytes".utf8)
        let directEventID = try await repo.submit(
            StudyInput(selectedText: "", contextText: nil, contextPayload: directCtx),
            jpeg: jpegBytes,
            question: "为什么用 forward？"
        )
        let directJPGPath = tempDir.appending(path: "Photos/\(directPhotoID).jpg")
        #expect(FileManager.default.fileExists(atPath: directJPGPath.path))

        let cmd2 = try #require(try await repo.nextCommand())
        let upload = try #require(try await repo.photoToUpload(for: cmd2))
        #expect(upload.id == directPhotoID)
        try await repo.photoReceived(directPhotoID)

        // Defer while Mac LLM is processing -> keeps attempt == 0 and lastError == nil!
        try await repo.deferWhileProcessing(cmd2, delayMs: 0)
        let midStudies = try await repo.studies()
        let midItem = try #require(midStudies.first(where: { $0.id == directEventID }))
        #expect(midItem.commands.first?.attempt == 0)
        #expect(midItem.commands.first?.lastError == nil)

        // While `reading_photo` is actively running on Mac, `supplyOriginal` must NOT overwrite `command_id` (which would cause `409 duplicate_origin`!)
        var prematureEdit = StudyInput(selectedText: "Premature manual edit", contextText: nil, contextPayload: directCtx)
        prematureEdit.selectedText = "Premature manual edit"
        await #expect(throws: TrailError.self) {
            try await repo.supplyOriginal(directEventID, input: prematureEdit)
        }

        // Single-call completion acknowledges command, writes extracted selectedText, and cleans local JPEG!
        let cmd2Ready = try #require(try await repo.nextCommand())
        try await repo.acknowledgeDirectPhoto(
            cmd2Ready,
            selectedText: "Backward? You have to go forward!",
            contextText: nil,
            receipt: CommandReceipt(
                commandId: cmd2Ready.id,
                eventId: directEventID,
                resultingRevision: 1,
                messageId: UUID().uuidString.lowercased(),
                inputVersion: 1
            )
        )
        #expect(!FileManager.default.fileExists(atPath: directJPGPath.path))
        let finalStudies = try await repo.studies()
        let finalItem = try #require(finalStudies.first(where: { $0.id == directEventID }))
        #expect(finalItem.revision == 1)
        #expect(finalItem.displayText == "Backward? You have to go forward!")

        // 3. `recoverDuplicateCreate` recovers cleanly if `create_event` ever hits `409 duplicate_origin` after Mac already saved the event
        let dupPhotoID = UUID().uuidString.lowercased()
        let dupCtx = PhotoContext(
            photoId: dupPhotoID, sceneCategory: .sign, imageWidth: 1280, imageHeight: 720,
            ocrEngine: "none", ocrBlocks: [], selectedBlockIds: []
        )
        let dupEventID = try await repo.submit(
            StudyInput(selectedText: "Local draft", contextText: nil, contextPayload: dupCtx),
            jpeg: Data("dup-jpeg".utf8),
            question: nil
        )
        try await repo.photoReceived(dupPhotoID)
        let dupCmd = try #require(try await repo.nextCommand())
        let remoteSnap = EventSnapshot(
            event: .init(id: dupEventID, revision: 1, status: "active", masteryRating: 0, learningReason: nil, source: "photo", mode: .comprehension),
            inputs: [.init(version: 1, selectedText: "Keep clear of the doors.", contextText: nil)],
            messages: []
        )
        try await repo.recoverDuplicateCreate(dupCmd, snapshot: remoteSnap)
        let recoveredItem = try #require((try await repo.studies()).first(where: { $0.id == dupEventID }))
        #expect(recoveredItem.revision == 1)
        #expect(recoveredItem.displayText == "Keep clear of the doors.")
        #expect(!FileManager.default.fileExists(atPath: tempDir.appending(path: "Photos/\(dupPhotoID).jpg").path))
    }

    @MainActor
    @Test("LibraryFeature automatically connects and also recovers when background 401 cleared persisted connection while state.mac was non-nil; CaptureFeature.reset preserves typed question")
    func libraryFeatureAutoConnectsAndRecoversFrom401() async throws {
        let connectCalls = LockIsolated(0)
        let flushCalls = LockIsolated(0)
        let persistedConnected = LockIsolated(false)

        let store = Store(initialState: LibraryFeature.State()) {
            LibraryFeature()
        } withDependencies: {
            $0.continuousClock = ImmediateClock()
            $0.study = StudyClient(
                list: { [] },
                submit: { _, _, _ in "" },
                enqueue: { _, _, _ in },
                supplyOriginal: { _, _ in },
                flush: { _ in flushCalls.withValue { $0 += 1 } },
                refresh: { _ in },
                observe: { _, _ in },
                resolveConflict: { _, _, _, _ in },
                cancelRejected: { _ in },
                connection: {
                    persistedConnected.value ? MacConnection(address: "http://macmini.sgponte:8792") : nil
                },
                connect: {
                    connectCalls.withValue { $0 += 1 }
                    persistedConnected.setValue(true)
                    return MacConnection(address: "http://macmini.sgponte:8792")
                },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: { [] },
                watchTranscript: { _ in throw TrailError.message("unused") },
                selectWatchTranscript: { _ in "" }
            )
        }

        await store.send(.connectAutomatically).finish()
        #expect(connectCalls.value == 1)
        #expect(store.state.mac?.address == "http://macmini.sgponte:8792")
        #expect(flushCalls.value == 1)

        // Simulate a background 401 clearing `connectedKey` while `state.mac` in UI was still non-nil
        persistedConnected.setValue(false)
        await store.send(.connectAutomatically).finish()
        #expect(connectCalls.value == 2)
        #expect(flushCalls.value == 2)

        // Verify `CaptureFeature.reset` preserves user's typed question & category when returning to camera
        var capInit = CaptureFeature.State()
        capInit.question = "这句话为什么不用 ahead？"
        capInit.category = .game
        capInit.message = "没识别到英文"
        let capStore = Store(initialState: capInit) { CaptureFeature() }
        await capStore.send(.reset).finish()
        #expect(capStore.state.question == "这句话为什么不用 ahead？")
        #expect(capStore.state.category == .game)
        #expect(capStore.state.message == nil)
    }

    @MainActor
    @Test("Single-study read, smart nextRetryDelayMs, and zero idle polling in LibraryFeature.start")
    func singleStudyReadAndZeroIdlePolling() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lingotrail-smart-retry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try StudyRepository(directory: tempDir)
        #expect(try await repo.nextRetryDelayMs() == nil)

        let (eventID, _) = try await repo.submitSiri(
            original: "Cut to the chase.",
            context: nil,
            sourceTitle: nil,
            question: nil
        )
        #expect(try await repo.nextRetryDelayMs() == 0)

        let singleBefore = try #require(try await repo.study(id: eventID))
        #expect(singleBefore.displayText == "Cut to the chase.")

        let cmd = try #require(try await repo.nextCommand())
        try await repo.deferWhileProcessing(cmd, delayMs: 2_000)
        let backoffDelay = try #require(try await repo.nextRetryDelayMs())
        #expect(backoffDelay >= 250 && backoffDelay <= 2_500)

        try await repo.acknowledge(cmd, with: CommandReceipt(
            commandId: cmd.id,
            eventId: eventID,
            resultingRevision: 1,
            messageId: "msg-1",
            inputVersion: 1
        ))
        // Once acknowledged, retry timer goes completely dormant (nil)!
        #expect(try await repo.nextRetryDelayMs() == nil)

        let snap = EventSnapshot(
            event: .init(id: eventID, revision: 1, status: "active", masteryRating: 0, learningReason: nil, source: "siri", mode: .comprehension),
            inputs: [.init(version: 1, selectedText: "Cut to the chase.", contextText: nil)],
            messages: [
                StudyMessage(id: "msg-1", inputVersion: 1, messageIndex: 0, role: "assistant", generationStatus: "streaming", contentRevision: 1, contentMarkdown: "开门见山")
            ]
        )
        try await repo.saveSnapshot(snap)
        let applied = try await repo.applyCheckpoint(
            MessageCheckpoint(messageId: "msg-1", contentRevision: 2, generationStatus: "completed", contentMarkdown: "开门见山，直奔主题。"),
            eventID: eventID
        )
        #expect(applied == true)
        let singleAfter = try #require(try await repo.study(id: eventID))
        #expect(singleAfter.snapshot?.messages.first?.contentMarkdown == "开门见山，直奔主题。")
        #expect(singleAfter.snapshot?.messages.first?.generationStatus == "completed")

        // Verify LibraryFeature.start with TestClock does NOT wake or poll network after initial load when queues are idle!
        let testClock = TestClock()
        let intakeCalls = LockIsolated(0)
        let store = Store(initialState: LibraryFeature.State()) {
            LibraryFeature()
        } withDependencies: {
            $0.continuousClock = testClock
            $0.study = StudyClient(
                list: { [singleAfter] },
                getStudy: { id in id == eventID ? singleAfter : nil },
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
                    intakeCalls.withValue { $0 += 1 }
                    return []
                },
                watchTranscript: { _ in throw TrailError.message("unused") },
                selectWatchTranscript: { _ in "" },
                hasDueWatchWork: { false },
                nextRetryDelayMs: { nil }
            )
        }

        await store.send(.start).finish()
        let baselineCalls = intakeCalls.value
        #expect(baselineCalls >= 1)

        // Advance clock by 60 full seconds: zero background polling calls!
        await testClock.advance(by: .seconds(60))
        #expect(intakeCalls.value == baselineCalls)
    }
}
