import Foundation
import Security
import TrailDomain

struct APIError: LocalizedError {
    let status: Int
    let code: String?

    var errorDescription: String? {
        switch (status, code) {
        case (401, _): "配对已失效，请和同一台 Mac 重新配对。"
        case (409, "revision_conflict"): "另一台设备改过这条学习记录。请选择要保留的内容。"
        case (409, _): "Mac 上的记录状态已变。请核对后再操作。"
        case (_, "photo_text_unavailable"): "这台 Mac 暂时不支持模型读图。可以手动补一句原文。"
        case (_, "photo_text_failed"): "模型没能读出可保存的原文。可以手动补一句原文再试。"
        case (413, _): "内容超过 Mac 接受的大小。"
        case (422, _): "Mac 无法接受这次修改。"
        default: "Mac 暂时无法处理请求。"
        }
    }
}

final class PinnedSessionDelegate: NSObject, URLSessionTaskDelegate {
    let address: URL
    let fingerprint: String

    init(address: URL, fingerprint: String) {
        self.address = address
        self.fingerprint = fingerprint
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let protection = challenge.protectionSpace
        guard protection.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              protection.host.caseInsensitiveCompare(address.host ?? "") == .orderedSame,
              protection.port == (address.port ?? 443),
              let trust = protection.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              sha256(SecCertificateCopyData(leaf) as Data) == fingerprint else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

final class MacAPI: Sendable {
    private let session: URLSession
    private let address: URL
    private let token: String?

    init(address: URL, fingerprint: String, token: String? = nil) {
        self.address = address
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config, delegate: PinnedSessionDelegate(address: address, fingerprint: fingerprint),
                             delegateQueue: nil)
    }

    convenience init(_ mac: PairedMac) {
        self.init(address: mac.address, fingerprint: mac.certificateSha256, token: mac.accessToken)
    }

    deinit { session.finishTasksAndInvalidate() }

    private func request(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: address.appending(path: path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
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
    }

    func health(serviceID: String) async throws -> Health {
        let health = try await result(Health.self, for: request("v1/health"))
        guard health.protocolVersion == 1, health.serviceId.lowercased() == serviceID.lowercased() else {
            throw TrailError.message("连接到的服务与配对码不一致。")
        }
        return health
    }

    func pair(code: PairingCode, namespace: String) async throws -> PairedMac {
        struct Request: Encodable {
            let protocolVersion = 1
            let serviceId: String
            let originNamespace: String
            let pairingToken: String
            let deviceName = "LingoTrail"
        }
        struct Response: Decodable {
            let serviceId: String
            let originNamespace: String
            let accessToken: String
        }
        _ = try await health(serviceID: code.serviceId)
        let body = try APIJSON.encode(Request(serviceId: code.serviceId, originNamespace: namespace,
                                              pairingToken: code.pairingToken))
        let response = try await result(Response.self, for: request("v1/pair", method: "POST", body: body))
        guard response.serviceId.lowercased() == code.serviceId.lowercased(),
              response.originNamespace == namespace, response.accessToken.nonBlank != nil,
              response.accessToken.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw TrailError.message("Mac 返回的配对凭据无效。")
        }
        return PairedMac(serviceId: code.serviceId.lowercased(), address: address,
                         certificateSha256: code.fingerprint, accessToken: response.accessToken)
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

    func readPhoto(_ command: QueuedCommand) async throws -> PhotoText? {
        struct Request: Encodable {
            let requestId: String
            let question: String?
            let contextText: String?
        }
        struct Response: Decodable {
            let requestId: String
            let state: String
            let selectedText: String?
            let contextText: String?
        }
        guard let input = command.draft.input, let photo = input.contextPayload else { throw URLError(.cannotParseResponse) }
        let body = try APIJSON.encode(Request(requestId: command.id, question: command.draft.question,
                                              contextText: input.contextText))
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
            return nil
        case "completed":
            guard let text = response.selectedText?.nonBlank, text.utf8.count <= 64 * 1024,
                  (response.contextText?.utf8.count ?? 0) <= 256 * 1024 else {
                throw APIError(status: 422, code: "photo_text_failed")
            }
            return PhotoText(selectedText: text, contextText: response.contextText?.nonBlank)
        case "failed":
            throw APIError(status: 422, code: "photo_text_failed")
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
