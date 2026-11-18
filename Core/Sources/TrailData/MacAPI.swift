import Foundation
import TrailDomain

struct APIError: LocalizedError {
    let status: Int
    let code: String?

    var errorDescription: String? {
        switch (status, code) {
        case (401, _): "Mac 还没开启 Ponte 直连。"
        case (409, "revision_conflict"): "另一台设备改过这条学习记录。请选择要保留的内容。"
        case (409, "transcript_not_ready"): "Mac 正在转写这段录音，请稍候刷新。"
        case (409, _): "Mac 上的记录状态已变。请核对后再操作。"
        case (_, "photo_text_unavailable"): "这台 Mac 暂时不支持模型读图。可以手动补一句原文。"
        case (_, "photo_text_failed"): "模型没能读出可保存的原文。可以手动补一句原文再试。"
        case (_, "vocabulary_limit_exceeded"): "日常词汇最多保存 500 条，请先清理部分旧词。"
        case (_, "vocabulary_term_too_long"): "单个日常词汇不能超过 128 字节。"
        case (_, "vocabulary_note_too_long"): "单条词表说明不能超过 512 字节。"
        case (_, "unknown_model"): "Mac 上还没有配置这个模型，请刷新列表后再选。"
        case (_, "gateway_unavailable"): "Mac 的模型网关暂时没有响应，请稍后再试。"
        case (404, "item_not_found"): "这个词条已不在词库中。"
        case (404, "occurrence_not_found"): "这条词库关联已移除。"
        case (413, _): "内容超过 Mac 接受的大小。"
        case (422, _): "Mac 无法接受这次修改。"
        default: "Mac 暂时无法处理请求。"
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

final class MacAPI: Sendable {
    private let session: URLSession
    private let address: URL
    private let namespace: String

    init(address: URL, namespace: String) {
        self.address = address
        self.namespace = namespace
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    private func request(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: address.appending(path: path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(namespace, forHTTPHeaderField: "X-LingoTrail-Library")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private struct Failure: Decodable { let code: String }

    private func result<T: Decodable>(_ type: T.Type, for request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(response.statusCode) else {
            throw APIError(status: response.statusCode, code: (try? APIJSON.decode(Failure.self, from: data))?.code)
        }
        return try APIJSON.decode(type, from: data)
    }

    struct Health: Decodable {
        let protocolVersion: Int
        let serviceId: String
        let writable: Bool
        let ponteDirect: Bool?
    }

    func health() async throws -> Health {
        let health = try await result(Health.self, for: request("v1/health"))
        guard health.protocolVersion == 1, health.ponteDirect == true, UUID(uuidString: health.serviceId) != nil else {
            throw TrailError.message("这台 Mac 还没开启 LingoTrail 的 Ponte 直连。")
        }
        guard health.writable else { throw TrailError.message("Mac 暂时无法写入学习记录。") }
        return health
    }

    func modelSettings() async throws -> RemoteModelSettings {
        try await result(RemoteModelSettings.self, for: request("v1/model-settings"))
    }

    func updateModelSettings(_ update: RemoteModelSettingsUpdate) async throws -> RemoteModelSettings {
        let body = try APIJSON.encode(update)
        return try await result(RemoteModelSettings.self, for: request("v1/model-settings", method: "PUT", body: body))
    }

    func upload(_ photo: StudyRepository.PhotoUpload) async throws {
        struct Response: Decodable {
            let fileId: String
            let sha256: String
            let byteCount: Int
            let state: String
        }
        var upload = request("v1/intake/" + photo.id, method: "PUT")
        upload.httpBody = photo.data
        upload.setValue(String(photo.data.count), forHTTPHeaderField: "Content-Length")
        upload.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        upload.setValue("photo", forHTTPHeaderField: "X-File-Kind")
        upload.setValue(photo.digest, forHTTPHeaderField: "X-Content-SHA256")
        let response = try await result(Response.self, for: upload)
        guard response.fileId == photo.id, response.sha256 == photo.digest, response.byteCount == photo.data.count else {
            throw TrailError.message("照片回执校验失败，文件仍保存在手机上。")
        }
        guard ["received", "processing", "processed"].contains(response.state) else {
            throw APIError(status: 409, code: "photo_unavailable")
        }
    }

    struct RemoteIntakeStatus: Decodable, Sendable {
        let fileId: String
        let kind: String
        let sha256: String
        let byteCount: Int
        let state: String
        let hasLocalFile: Bool
        let sessionId: String?
        let segmentStartMs: Int64?
        let segmentEndMs: Int64?
        let bookmarksMs: [Int64]?
        let latestTranscriptVersion: Int?
        let transcriptionState: String?
        let translationState: String?
        let previewText: String?
        let previewEnglish: String?
        let createdAtMs: Int64
        let processedAtMs: Int64?
        let error: String?
    }

    struct SelectionReceipt: Decodable, Sendable {
        let candidateId: String
        let eventId: String
        let commandId: String
        let resultingRevision: Int
        let messageId: String?
        let state: String
    }

    func uploadAudio(_ audio: StudyRepository.AudioUpload) async throws {
        struct Response: Decodable {
            let fileId: String
            let sha256: String
            let byteCount: Int
            let state: String
        }
        var upload = request("v1/intake/" + audio.id, method: "PUT")
        upload.httpBody = audio.data
        upload.setValue(String(audio.data.count), forHTTPHeaderField: "Content-Length")
        upload.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
        upload.setValue("audio", forHTTPHeaderField: "X-File-Kind")
        upload.setValue(audio.digest, forHTTPHeaderField: "X-Content-SHA256")
        upload.setValue(audio.sessionId, forHTTPHeaderField: "X-Session-ID")
        upload.setValue(String(audio.segmentStartMs), forHTTPHeaderField: "X-Segment-Start-Ms")
        upload.setValue(String(audio.segmentEndMs), forHTTPHeaderField: "X-Segment-End-Ms")
        if let recordedAtMs = audio.recordedAtMs, recordedAtMs >= 1_000_000_000_000 {
            upload.setValue(String(recordedAtMs), forHTTPHeaderField: "X-Recorded-At-Ms")
        }
        if !audio.bookmarksMs.isEmpty {
            upload.setValue(audio.bookmarksMs.map(String.init).joined(separator: ","), forHTTPHeaderField: "X-Audio-Bookmarks")
        }
        let response = try await result(Response.self, for: upload)
        guard response.fileId == audio.id, response.sha256 == audio.digest, response.byteCount == audio.data.count else {
            throw TrailError.message("录音回执校验失败，原文件仍保存在手机上。")
        }
        guard ["received", "processing", "processed", "purged"].contains(response.state) else {
            throw APIError(status: 409, code: "audio_unavailable")
        }
    }

    func audioFiles() async throws -> [RemoteIntakeStatus] {
        try await result([RemoteIntakeStatus].self, for: request("v1/intake"))
    }

    func transcript(_ fileId: String) async throws -> WatchTranscriptDocument {
        try await result(WatchTranscriptDocument.self, for: request("v1/intake/" + fileId + "/transcript"))
    }

    func retryAudioTranscription(_ fileId: String) async throws -> RemoteIntakeStatus {
        try await result(RemoteIntakeStatus.self, for: request("v1/intake/" + fileId + "/retry", method: "POST", body: Data("{}".utf8)))
    }

    func retranslateAudioTranscript(_ fileId: String) async throws -> RemoteIntakeStatus {
        try await result(RemoteIntakeStatus.self, for: request("v1/intake/" + fileId + "/retranslate", method: "POST", body: Data("{}".utf8)))
    }

    private struct VocabularyEnvelope: Decodable {
        let entries: [WatchVocabularyEntry]
    }

    func vocabulary() async throws -> [WatchVocabularyEntry] {
        try await result(VocabularyEnvelope.self, for: request("v1/vocabulary")).entries
    }

    func upsertVocabulary(_ draft: WatchVocabularyUpsertDraft) async throws -> [WatchVocabularyEntry] {
        struct DraftItem: Encodable {
            let term: String
            let note: String?
        }
        struct RequestBody: Encodable {
            let entries: [DraftItem]?
            let rawText: String?
            let replaceAll: Bool
        }
        let items: [DraftItem]? = draft.term?.nonBlank.map { [DraftItem(term: $0, note: draft.note)] }
        let body = try APIJSON.encode(RequestBody(
            entries: items,
            rawText: draft.rawText?.nonBlank,
            replaceAll: draft.replaceAll
        ))
        return try await result(
            VocabularyEnvelope.self,
            for: request("v1/vocabulary", method: "POST", body: body)
        ).entries
    }

    func deleteVocabulary(_ id: String) async throws -> [WatchVocabularyEntry] {
        try await result(VocabularyEnvelope.self, for: request("v1/vocabulary/" + id, method: "DELETE")).entries
    }

    private struct KnowledgeItemsEnvelope: Decodable {
        let items: [KnowledgeItemSummary]
    }

    func knowledgeItems() async throws -> [KnowledgeItemSummary] {
        try await result(KnowledgeItemsEnvelope.self, for: request("v1/items")).items
    }

    func knowledgeItemDetail(_ id: String) async throws -> KnowledgeItemDetail {
        try await result(KnowledgeItemDetail.self, for: request("v1/items/" + id))
    }

    func selectTranscript(_ pending: StudyRepository.PendingWatchSelection) async throws -> SelectionReceipt {
        struct RequestBody: Encodable {
            let candidateId: String
            let transcriptVersion: Int
            let firstUnitId: String
            let lastUnitId: String
            let mode: String
            let question: String?
        }
        let body = try APIJSON.encode(RequestBody(
            candidateId: pending.candidateId,
            transcriptVersion: pending.transcriptVersion,
            firstUnitId: pending.firstUnitId,
            lastUnitId: pending.lastUnitId,
            mode: pending.mode,
            question: pending.question
        ))
        let receipt = try await result(
            SelectionReceipt.self,
            for: request("v1/intake/" + pending.fileId + "/selections", method: "POST", body: body)
        )
        guard receipt.candidateId == pending.candidateId,
              receipt.eventId == pending.candidateId,
              receipt.resultingRevision > 0 else {
            throw TrailError.message("Mac 返回的录音选句回执不完整。")
        }
        return receipt
    }

    enum PhotoReadOutcome: Sendable {
        case processing
        case completedDirectStudy(selectedText: String, contextText: String?, receipt: CommandReceipt)
        case completedTextOnly(PhotoText)
    }

    func readPhoto(_ command: QueuedCommand) async throws -> PhotoReadOutcome {
        struct DirectStudySpec: Encodable {
            let eventId: String
            let sceneCategory: SceneCategory
            let imageWidth: Int
            let imageHeight: Int
            let occurredAtMs: Int64?
            let mode: String
        }
        struct Request: Encodable {
            let requestId: String
            let question: String?
            let contextText: String?
            let sceneDescription: String?
            let directStudy: DirectStudySpec?
        }
        struct Response: Decodable {
            let requestId: String
            let state: String
            let selectedText: String?
            let contextText: String?
            let eventId: String?
            let resultingRevision: Int?
            let messageId: String?
            let errorCode: String?
        }
        guard let input = command.draft.input, let photo = input.contextPayload else { throw URLError(.cannotParseResponse) }
        let spec = DirectStudySpec(
            eventId: command.eventId,
            sceneCategory: photo.sceneCategory,
            imageWidth: photo.imageWidth,
            imageHeight: photo.imageHeight,
            occurredAtMs: command.draft.occurredAtMs,
            mode: "comprehension"
        )
        let body = try APIJSON.encode(Request(
            requestId: command.id,
            question: command.draft.question,
            contextText: input.contextText,
            sceneDescription: input.sceneDescription,
            directStudy: spec
        ))
        let response: Response
        do {
            response = try await result(Response.self, for: request("v1/intake/" + photo.photoId + "/photo-text",
                                                                    method: "PUT", body: body))
        } catch let error as APIError where [404, 405, 501].contains(error.status) {
            throw APIError(status: 422, code: "photo_text_unavailable")
        }
        guard response.requestId == command.id else { throw URLError(.cannotParseResponse) }
        switch response.state {
        case "queued", "running":
            return .processing
        case "completed":
            guard let text = response.selectedText?.nonBlank, text.utf8.count <= 64 * 1024,
                  (response.contextText?.utf8.count ?? 0) <= 256 * 1024 else {
                throw APIError(status: 422, code: "photo_text_failed")
            }
            if let rev = response.resultingRevision, rev > 0 {
                let receipt = CommandReceipt(
                    commandId: command.id,
                    eventId: response.eventId ?? command.eventId,
                    resultingRevision: rev,
                    messageId: response.messageId,
                    inputVersion: 1
                )
                return .completedDirectStudy(selectedText: text, contextText: response.contextText?.nonBlank, receipt: receipt)
            }
            return .completedTextOnly(PhotoText(selectedText: text, contextText: response.contextText?.nonBlank))
        case "failed":
            throw APIError(status: 422, code: response.errorCode ?? "photo_text_failed")
        default:
            throw URLError(.cannotParseResponse)
        }
    }

    func receipt(for id: String) async throws -> CommandReceipt? {
        do {
            return try await result(CommandReceipt.self, for: request("v1/receipts/" + id))
        } catch let failure as APIError where failure.status == 404 {
            return nil
        }
    }

    func send(_ body: Data) async throws -> CommandReceipt {
        try await result(CommandReceipt.self, for: request("v1/commands", method: "POST", body: body))
    }

    func event(_ id: String) async throws -> EventSnapshot {
        let result = try await result(EventSnapshot.self, for: request("v1/events/" + id))
        guard result.event.id == id, result.event.revision > 0, result.currentInput != nil else {
            throw TrailError.message("Mac 返回的学习记录不完整。")
        }
        return result
    }

    func stream(_ id: String, update: @Sendable (MessageCheckpoint) async throws -> Void) async throws {
        var request = request("v1/events/" + id + "/stream")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 50
        let (bytes, reply) = try await session.bytes(for: request)
        guard let reply = reply as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(reply.statusCode) else { throw APIError(status: reply.statusCode, code: nil) }
        guard reply.mimeType == "text/event-stream" else { throw URLError(.cannotParseResponse) }
        var framing = EventStreamFraming()
        for try await byte in bytes {
            if let data = try framing.receive(byte) {
                let checkpoint = try APIJSON.decode(MessageCheckpoint.self, from: data)
                try await update(checkpoint)
            }
        }
    }
}

struct PhotoText: Sendable {
    let selectedText: String
    let contextText: String?
}
