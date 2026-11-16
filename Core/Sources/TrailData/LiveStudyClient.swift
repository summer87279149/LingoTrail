import Foundation
import Network
import TrailDomain

package enum LiveStudyClient {
    private static let service = Service()

    package static func askSiri(original: String?, context: String?, question: String?) async throws -> (String, String) {
        try await service.storage().submitSiri(original: original, context: context, question: question)
    }

    package static func followUp(event: String, message: String, question: String) async throws -> String {
        let repository = try await service.storage()
        guard let current = try await repository.studies().first(where: { $0.id == event }),
              let snapshot = current.snapshot, let input = snapshot.currentInput else {
            throw TrailError.message("请先打开这条学习记录。")
        }
        return try await repository.enqueue(.init(type: .ask, question: question, inputVersion: input.version,
            replyToMessageId: message), eventID: event, observedRevision: snapshot.event.revision)
    }

    package static func readSiriAnswer(event: String, message: String) async throws -> StudyMessage? {
        guard let mac = try MacKeychain.load() else { return nil }
        let snapshot = try await MacAPI(mac).event(event)
        try await service.storage().saveSnapshot(snapshot)
        return snapshot.messages.first { $0.id == message && $0.role == "assistant" }
    }

    package static func siriAnswer(event: String, command: String) async throws -> StudyMessage? {
        guard let mac = try MacKeychain.load() else { return nil }
        let api = MacAPI(mac)
        guard let receipt = try await api.receipt(for: command),
              let messageID = receipt.messageId, receipt.eventId == event else { return nil }
        let snapshot = try await api.event(event)
        try await service.storage().saveSnapshot(snapshot)
        return snapshot.messages.first { $0.id == messageID }
    }

    package static var client: StudyClient {
        return StudyClient(
            list: { try await service.storage().studies() },
            submit: { try await service.storage().submit($0, jpeg: $1, question: $2) },
            enqueue: { _ = try await service.storage().enqueue($0, eventID: $1, observedRevision: $2) },
            supplyOriginal: { try await service.storage().supplyOriginal($0, input: $1) },
            flush: { try await service.flush(force: $0) },
            refresh: { try await service.refresh($0) },
            observe: { try await service.observe($0, didUpdate: $1) },
            resolveConflict: { try await service.storage().resolveConflict($0, eventID: $1, revision: $2, retry: $3) },
            cancelRejected: { try await service.storage().cancelRejected($0) },
            connection: { try MacKeychain.load()?.display },
            pair: { try await service.pair($0, alternateAddress: $1) },
            updateAddress: { try await service.updateAddress($0) },
            watchNetwork: networkChanges
        )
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
    private var isFlushing = false
    private var isPairing = false

    func storage() throws -> StudyRepository {
        if let repository { return repository }
        let directory = URL.applicationSupportDirectory.appending(path: "LingoTrail", directoryHint: .isDirectory)
        let opened = try StudyRepository(directory: directory)
        repository = opened
        return opened
    }

    func pair(_ text: String, alternateAddress: String?) async throws -> MacConnection {
        guard !isPairing else { throw TrailError.message("正在连接 Mac，请稍等。") }
        isPairing = true
        defer { isPairing = false }
        let code = try PairingCode.parse(text)
        let store = try storage()
        try await store.checkServiceID(code.serviceId.lowercased())
        let address = try PairingCode.httpsAddress(alternateAddress ?? code.address)
        let result = try await MacAPI(address: address, fingerprint: code.fingerprint).pair(code: code, namespace: store.namespace)
        try await store.bindServiceID(result.serviceId)
        try MacKeychain.save(result)
        try await store.retryAfterPairing()
        return result.display
    }

    func updateAddress(_ address: String) async throws -> MacConnection {
        guard !isPairing, var mac = try MacKeychain.load() else { throw TrailError.message("请先扫描 Mac 配对码。") }
        isPairing = true
        defer { isPairing = false }
        mac.address = try PairingCode.httpsAddress(address)
        _ = try await MacAPI(mac).health(serviceID: mac.serviceId)
        try MacKeychain.save(mac)
        return mac.display
    }

    func flush(force: Bool) async throws {
        guard !isFlushing, let mac = try MacKeychain.load() else { return }
        isFlushing = true
        defer { isFlushing = false }
        let store = try storage()
        if force { try await store.retryWaiting() }
        let api = MacAPI(mac)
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
                    let reading: PhotoText?
                    if command.body == nil, let input = command.draft.input,
                       command.draft.type == .createEvent, input.contextPayload?.ocrEngine == "model",
                       input.selectedText.nonBlank == nil {
                        guard let result = try await api.readPhoto(command) else {
                            try await store.rememberFailure(command, message: "Mac 正在用模型读图。", code: "reading_photo", needsAttention: false)
                            continue
                        }
                        reading = result
                    } else {
                        reading = nil
                    }
                    let body = try await store.freeze(command, reading: reading)
                    let receipt = try await api.send(body)
                    try await store.acknowledge(command, with: receipt)
                }
                if let snapshot = try? await api.event(command.eventId) {
                    try await store.saveSnapshot(snapshot)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                let apiError = error as? APIError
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
        guard let mac = try MacKeychain.load() else { return }
        let store = try storage()
        let snapshot = try await MacAPI(mac).event(id)
        try await store.saveSnapshot(snapshot)
    }

    func observe(_ id: String, didUpdate: @escaping @Sendable () async -> Void) async throws {
        guard let mac = try MacKeychain.load() else { return }
        let api = MacAPI(mac)
        let store = try storage()
        try await store.saveSnapshot(api.event(id))
        await didUpdate()
        try await api.stream(id) { checkpoint in
            if try await store.applyCheckpoint(checkpoint, eventID: id) {
                await didUpdate()
            }
        }
    }

    private static func connectionError(_ error: URLError) -> String {
        switch error.code {
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .secureConnectionFailed, .userCancelledAuthentication:
            "无法核对 Mac 的证书。请重新扫描配对码。"
        default:
            "暂时连不上 Mac。手机已保留内容。"
        }
    }
}
