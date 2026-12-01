import CryptoKit
import Foundation
import TrailDomain

// The repository owns one connection. Each synchronous method runs within its actor.
actor StudyRepository {
    private let db: SQLiteStore
    private let photoDirectory: URL
    private let audioDirectory: URL
    let namespace: String

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        photoDirectory = directory.appending(path: "Photos", directoryHint: .isDirectory)
        audioDirectory = directory.appending(path: "Audio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: photoDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        #if os(iOS) || os(watchOS)
        for dir in [directory, photoDirectory, audioDirectory] {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: dir.path
            )
        }
        #endif
        let store = try SQLiteStore(directory.appending(path: "pending.sqlite"))
        try store.executeScript(Self.schema)
        try? store.executeScript("ALTER TABLE local_studies ADD COLUMN source TEXT")
        try? store.executeScript("ALTER TABLE local_studies ADD COLUMN mode TEXT")
        try? store.executeScript("ALTER TABLE intake_files ADD COLUMN metadata_json TEXT")
        try? store.executeScript("ALTER TABLE intake_files ADD COLUMN attempt INTEGER NOT NULL DEFAULT 0")
        try? store.executeScript("ALTER TABLE intake_files ADD COLUMN next_attempt_at_ms INTEGER NOT NULL DEFAULT 0")
        try? store.executeScript("ALTER TABLE watch_selections ADD COLUMN needs_attention INTEGER NOT NULL DEFAULT 0")
        try? store.executeScript("ALTER TABLE watch_selections ADD COLUMN attempt INTEGER NOT NULL DEFAULT 0")
        try? store.executeScript("ALTER TABLE watch_selections ADD COLUMN next_attempt_at_ms INTEGER NOT NULL DEFAULT 0")
        try? store.executeScript("ALTER TABLE watch_selections ADD COLUMN last_error TEXT")
        try? store.executeScript("ALTER TABLE watch_selections ADD COLUMN error_code TEXT")
        try store.executeScript(Self.indexes)
        if let stored = try store.read("SELECT value FROM settings WHERE key = 'namespace'", map: { $0.text(0) }).first ?? nil {
            namespace = stored
        } else {
            let id = newID()
            try store.execute("INSERT INTO settings VALUES ('namespace', ?)", [.text(id)])
            namespace = id
        }
        db = store
        try Self.cleanOrphanPhotos(store, directory: photoDirectory)
        try Self.cleanOrphanAudio(store, directory: audioDirectory)
    }

    func studies() throws -> [LocalStudy] {
        let commands = try db.read("""
            SELECT \(Self.commandColumns)
            FROM outbox o JOIN local_studies s ON s.id = o.event_id
            WHERE o.state NOT IN ('acknowledged', 'cancelled')
               OR (o.state = 'acknowledged' AND o.resulting_revision > COALESCE(s.snapshot_revision, 0))
            ORDER BY o.local_sequence
            """, map: Self.readCommand)
        let watchIssues = try db.read("""
            SELECT candidate_id, needs_attention, attempt, next_attempt_at_ms, last_error, error_code
            FROM watch_selections
            WHERE state = 'pending' AND (COALESCE(needs_attention, 0) != 0 OR last_error IS NOT NULL)
            """) { row in
            let cid = try row.required(row.text(0))
            let attention = (row.integer(1) ?? 0) != 0
            return QueuedCommand(
                id: cid,
                eventId: cid,
                sequence: 0,
                draft: CommandDraft(type: .createEvent),
                initialRevision: nil,
                body: Data(),
                state: attention ? "needs_attention" : "queued",
                attempt: Int(row.integer(2) ?? 0),
                nextAttemptAtMs: row.integer(3) ?? 0,
                lastError: row.text(4),
                errorCode: row.text(5)
            )
        }
        var eventCommands = Dictionary(grouping: commands, by: \.eventId)
        for issue in watchIssues {
            eventCommands[issue.eventId, default: []].insert(issue, at: 0)
        }
        return try db.read("""
            SELECT id, input_json, question, created_at_ms, revision, snapshot_json, source, mode
              FROM local_studies ORDER BY created_at_ms DESC, id ASC
            """) { row in
            let id = try row.required(row.text(0))
            let input = try APIJSON.decode(StudyInput.self, from: row.required(row.data(1)))
            let snapshot = try row.data(5).map { try APIJSON.decode(EventSnapshot.self, from: $0) }
            let storedMode = row.text(7).flatMap(StudyMode.init(rawValue:))
            var study = LocalStudy(
                id: id,
                input: input,
                question: row.text(2),
                createdAtMs: try row.required(row.integer(3)),
                revision: row.integer(4).map(Int.init),
                snapshot: snapshot,
                source: row.text(6),
                mode: storedMode
            )
            study.commands = eventCommands[id, default: []]
            return study
        }
    }

    func study(id eventID: String) throws -> LocalStudy? {
        let commands = try db.read("""
            SELECT \(Self.commandColumns)
            FROM outbox o JOIN local_studies s ON s.id = o.event_id
            WHERE o.event_id = ?
              AND (o.state NOT IN ('acknowledged', 'cancelled')
                   OR (o.state = 'acknowledged' AND o.resulting_revision > COALESCE(s.snapshot_revision, 0)))
            ORDER BY o.local_sequence
            """, [.text(eventID)], map: Self.readCommand)
        let watchIssues = try db.read("""
            SELECT candidate_id, needs_attention, attempt, next_attempt_at_ms, last_error, error_code
            FROM watch_selections
            WHERE candidate_id = ? AND state = 'pending'
              AND (COALESCE(needs_attention, 0) != 0 OR last_error IS NOT NULL)
            """, [.text(eventID)]) { row in
            let cid = try row.required(row.text(0))
            let attention = (row.integer(1) ?? 0) != 0
            return QueuedCommand(
                id: cid,
                eventId: cid,
                sequence: 0,
                draft: CommandDraft(type: .createEvent),
                initialRevision: nil,
                body: Data(),
                state: attention ? "needs_attention" : "queued",
                attempt: Int(row.integer(2) ?? 0),
                nextAttemptAtMs: row.integer(3) ?? 0,
                lastError: row.text(4),
                errorCode: row.text(5)
            )
        }
        var combined = commands
        for issue in watchIssues.reversed() {
            combined.insert(issue, at: 0)
        }
        return try db.read("""
            SELECT id, input_json, question, created_at_ms, revision, snapshot_json, source, mode
              FROM local_studies WHERE id = ? LIMIT 1
            """, [.text(eventID)]) { row in
            let id = try row.required(row.text(0))
            let input = try APIJSON.decode(StudyInput.self, from: row.required(row.data(1)))
            let snapshot = try row.data(5).map { try APIJSON.decode(EventSnapshot.self, from: $0) }
            let storedMode = row.text(7).flatMap(StudyMode.init(rawValue:))
            var study = LocalStudy(
                id: id,
                input: input,
                question: row.text(2),
                createdAtMs: try row.required(row.integer(3)),
                revision: row.integer(4).map(Int.init),
                snapshot: snapshot,
                source: row.text(6),
                mode: storedMode
            )
            study.commands = combined
            return study
        }.first
    }

    func submit(_ input: StudyInput, jpeg: Data?, question: String?) throws -> String {
        let id = newID()
        guard let photoID = input.contextPayload?.photoId, UUID(uuidString: photoID) != nil else {
            throw TrailError.message("照片信息无效，请重新选图。")
        }
        let now = nowInMilliseconds()
        let draft = CommandDraft(type: .createEvent, input: input, question: question?.nonBlank, occurredAtMs: now)

        guard let jpeg else {
            // Local OCR text-only mode: do not store or upload the photo.
            try draft.validate(allowAwaitingPhotoText: false)
            try db.transaction {
                try db.execute(
                    "INSERT INTO local_studies (id, input_json, question, created_at_ms, source, mode) VALUES (?, ?, ?, ?, 'photo', 'comprehension')",
                    [.text(id), .blob(try APIJSON.encode(input)), SQLValue(draft.question), .integer(now)]
                )
                try insert(draft, eventID: id, initialRevision: nil)
            }
            return id
        }

        guard !jpeg.isEmpty, jpeg.count <= 8 * 1024 * 1024 else {
            throw TrailError.message("照片无法保存，请重新选图。")
        }
        try draft.validate(allowAwaitingPhotoText: true)
        let total = try db.read("SELECT COALESCE(SUM(byte_count), 0) FROM intake_files WHERE relative_path IS NOT NULL",
                                map: { $0.integer(0) ?? 0 }).first ?? 0
        let capacity = try photoDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard total + Int64(jpeg.count) <= 2 * 1024 * 1024 * 1024,
              (capacity.volumeAvailableCapacityForImportantUsage ?? .max) - Int64(jpeg.count) >= 1024 * 1024 * 1024
        else { throw TrailError.message("照片暂存空间不足，请腾出空间后再试。") }

        let name = photoID + ".jpg"
        let file = photoDirectory.appending(path: name)
        let digest = sha256(jpeg)
        try jpeg.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        do {
            try db.transaction {
                try db.execute("""
                    INSERT INTO intake_files(file_id, owner_namespace, kind, sha256, byte_count, relative_path, state, created_at_ms)
                    VALUES (?, ?, 'photo', ?, ?, ?, 'receiving', ?)
                    """, [.text(photoID), .text(namespace), .text(digest), .integer(Int64(jpeg.count)), .text(name), .integer(now)])
                try db.execute("INSERT INTO local_studies (id, input_json, question, created_at_ms, source, mode) VALUES (?, ?, ?, ?, 'photo', 'comprehension')",
                               [.text(id), .blob(try APIJSON.encode(input)), SQLValue(draft.question), .integer(now)])
                try insert(draft, eventID: id, initialRevision: nil)
            }
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return id
    }

    func submitSiri(original: String?, context: String?, sourceTitle: String? = nil, question: String?) throws -> (String, String) {
        let cleanOriginal = Self.boundedUTF8(original?.nonBlank, maxBytes: 24 * 1024)
        let cleanContext = Self.boundedUTF8(context?.nonBlank, maxBytes: 32 * 1024)
        let cleanTitle = Self.boundedUTF8(sourceTitle?.nonBlank, maxBytes: 1024)
        let cleanQuestion = Self.boundedUTF8(question?.nonBlank, maxBytes: 8 * 1024)
        guard cleanOriginal != nil || cleanQuestion != nil else {
            throw TrailError.message("请说出要解释的英文。")
        }
        let event = newID()
        let now = nowInMilliseconds()
        let input = StudyInput(selectedText: cleanOriginal ?? "", contextText: cleanContext, sourceTitle: cleanTitle)
        let draft = CommandDraft(type: .createEvent, input: input, question: cleanQuestion, occurredAtMs: now)
        try draft.validate()
        return try db.transaction {
            try db.execute("INSERT INTO local_studies (id, input_json, question, created_at_ms, source, mode) VALUES (?, ?, ?, ?, 'siri', 'comprehension')",
                [.text(event), .blob(try APIJSON.encode(input)), SQLValue(cleanQuestion), .integer(now)])
            return (event, try insert(draft, eventID: event, initialRevision: nil))
        }
    }

    private static func boundedUTF8(_ text: String?, maxBytes: Int) -> String? {
        guard let text = text?.nonBlank else { return nil }
        if text.utf8.count <= maxBytes { return text }
        var result = ""
        result.reserveCapacity(min(text.count, maxBytes))
        var used = 0
        for ch in text {
            let len = String(ch).utf8.count
            if used + len > maxBytes { break }
            result.append(ch)
            used += len
        }
        return result.nonBlank
    }

    @discardableResult
    func enqueue(_ draft: CommandDraft, eventID: String, observedRevision: Int?) throws -> String {
        try draft.validate()
        return try db.transaction {
            let exists = try db.read("SELECT 1 FROM local_studies WHERE id = ?", [.text(eventID)]) { _ in true }
            guard exists.first == true else { throw TrailError.message("找不到这次学习。") }
            let predecessor = try db.read("""
                SELECT 1 FROM outbox WHERE event_id = ? AND state NOT IN ('acknowledged', 'cancelled')
                UNION ALL
                SELECT 1 FROM watch_selections WHERE candidate_id = ? AND state = 'pending'
                LIMIT 1
                """, [.text(eventID), .text(eventID)]) { _ in true }
            return try insert(draft, eventID: eventID, initialRevision: predecessor.isEmpty ? observedRevision : nil)
        }
    }

    func supplyOriginal(_ id: String, input: StudyInput) throws {
        try input.validate()
        try db.transaction {
            let draft = try db.read("""
                SELECT draft_json FROM outbox
                WHERE event_id = ? AND command_type = 'create_event' AND request_body IS NULL
                  AND state IN ('queued', 'needs_attention')
                  AND COALESCE(error_code, '') NOT IN ('unpaired', 'reading_photo')
                """, [.text(id)]) { row in
                    try APIJSON.decode(CommandDraft.self, from: row.required(row.data(0)))
                }.first
            guard var draft, let original = draft.input,
                  let photo = input.contextPayload, original.contextPayload?.photoId == photo.photoId else {
                throw TrailError.message("原请求已经开始发送。等 Mac 接收后再改原文。")
            }
            var corrected = input
            if photo.ocrEngine == "model" {
                corrected.contextPayload = PhotoContext(photoId: photo.photoId, sceneCategory: photo.sceneCategory,
                    imageWidth: photo.imageWidth, imageHeight: photo.imageHeight, ocrEngine: "none",
                    ocrBlocks: [], selectedBlockIds: [])
            }
            draft.input = corrected
            try db.execute("UPDATE local_studies SET input_json = ? WHERE id = ?",
                           [.blob(try APIJSON.encode(corrected)), .text(id)])
            try db.execute("""
                UPDATE outbox SET command_id = ?, draft_json = ?, state = 'queued', attempt = 0,
                    next_attempt_at_ms = 0, error_code = NULL, last_error = NULL
                WHERE event_id = ? AND command_type = 'create_event'
                """, [.text(newID()), .blob(try APIJSON.encode(draft)), .text(id)])
        }
    }

    @discardableResult
    private func insert(_ draft: CommandDraft, eventID: String, initialRevision: Int?) throws -> String {
        let id = newID()
        try db.execute("""
            INSERT INTO outbox (command_id, namespace, event_id, local_sequence, command_type, draft_json, initial_revision, created_at_ms)
            VALUES (?, ?, ?, COALESCE((SELECT MAX(local_sequence) FROM outbox WHERE event_id = ?), 0) + 1, ?, ?, ?, ?)
            """, [.text(id), .text(namespace), .text(eventID), .text(eventID), .text(draft.type.rawValue),
                  .blob(try APIJSON.encode(draft)), SQLValue(initialRevision), .integer(nowInMilliseconds())])
        return id
    }

    func nextCommand() throws -> QueuedCommand? {
        try db.read("""
            SELECT \(Self.commandColumns)
              FROM outbox o
             WHERE o.state IN ('queued', 'sending') AND o.next_attempt_at_ms <= ?
               AND NOT EXISTS (
                   SELECT 1 FROM watch_selections w
                    WHERE w.candidate_id = o.event_id AND w.state = 'pending')
               AND NOT EXISTS (
                   SELECT 1 FROM outbox p
                    WHERE p.event_id = o.event_id AND p.local_sequence < o.local_sequence
                      AND p.state NOT IN ('acknowledged', 'cancelled'))
             ORDER BY o.created_at_ms, o.local_sequence LIMIT 1
            """, [.integer(nowInMilliseconds())], map: Self.readCommand).first
    }

    func freeze(_ command: QueuedCommand, reading: PhotoText? = nil) throws -> Data {
        let stillQueued = try db.read("""
            SELECT 1 FROM outbox WHERE command_id = ? AND state IN ('queued', 'sending')
            """, [.text(command.id)]) { _ in true }.first
        guard stillQueued == true else { throw TrailError.message("原文已更新，正在等待新请求。") }
        if let body = command.body { return body }
        let revision: Int?
        if command.draft.type == .createEvent {
            revision = nil
        } else {
            let previous = try db.read("SELECT revision FROM local_studies WHERE id = ?", [.text(command.eventId)]) {
                $0.integer(0).map(Int.init)
            }.first ?? nil
            guard let value = command.initialRevision ?? previous else {
                throw TrailError.message("先等 Mac 保存原文，再发送修改。")
            }
            revision = value
        }

        var draft = command.draft
        if let reading, var input = draft.input {
            input.selectedText = reading.selectedText
            if input.contextText == nil { input.contextText = reading.contextText }
            draft.input = input
        }
        try draft.validate()
        let body = try APIJSON.encode(CommandEnvelope(commandId: command.id, originNamespace: namespace,
                                                       eventId: command.eventId, expectedRevision: revision, draft: draft))
        guard body.count <= 2 * 1024 * 1024 else { throw APIError(status: 413, code: "too_large") }
        var requestBytes = Data("POST\n/v1/commands\n".utf8)
        requestBytes.append(body)
        try db.transaction {
            try db.execute("""
                UPDATE outbox SET request_body = ?, request_sha256 = ?, state = 'sending', draft_json = ?
                 WHERE command_id = ? AND request_body IS NULL
                """, [.blob(body), .text(sha256(requestBytes)), .blob(try APIJSON.encode(draft)), .text(command.id)])
            if let input = draft.input, reading != nil {
                try db.execute("UPDATE local_studies SET input_json = ? WHERE id = ?",
                               [.blob(try APIJSON.encode(input)), .text(command.eventId)])
            }
        }
        return body
    }

    struct PhotoUpload: Sendable {
        let id: String
        let data: Data
        let digest: String
    }

    func photoToUpload(for command: QueuedCommand) throws -> PhotoUpload? {
        guard command.draft.type == .createEvent, let id = command.draft.input?.contextPayload?.photoId else { return nil }
        return try db.read("SELECT relative_path, sha256, state FROM intake_files WHERE file_id = ?", [.text(id)]) { row in
            guard row.text(2) != "received" else { return nil }
            let name = try row.required(row.text(0))
            let data = try Data(contentsOf: photoDirectory.appending(path: name))
            let digest = try row.required(row.text(1))
            guard sha256(data) == digest else { throw TrailError.message("暂存照片校验失败，手机保留了原文件。") }
            return PhotoUpload(id: id, data: data, digest: digest)
        }.first ?? nil
    }

    func photoReceived(_ id: String) throws {
        try db.execute("UPDATE intake_files SET state = 'received' WHERE file_id = ?", [.text(id)])
    }

    func acknowledge(_ command: QueuedCommand, with receipt: CommandReceipt) throws {
        guard receipt.commandId == command.id, receipt.eventId == command.eventId, receipt.resultingRevision > 0 else {
            throw TrailError.message("Mac 回执里的编号不匹配，原问题仍保存在手机上。")
        }
        try db.transaction {
            try db.execute("UPDATE local_studies SET revision = ? WHERE id = ?",
                           [.integer(Int64(receipt.resultingRevision)), .text(command.eventId)])
            try db.execute("""
                UPDATE outbox SET state = 'acknowledged', resulting_revision = ?, last_error = NULL, error_code = NULL, request_body = NULL,
                                  acknowledged_at_ms = ? WHERE command_id = ?
                """, [.integer(Int64(receipt.resultingRevision)), .integer(nowInMilliseconds()), .text(command.id)])
        }

        if let photoID = command.draft.input?.contextPayload?.photoId, command.draft.type == .createEvent {
            try? cleanReceivedPhoto(photoID)
        }
    }

    func acknowledgeDirectPhoto(_ command: QueuedCommand, selectedText: String, contextText: String?, receipt: CommandReceipt) throws {
        guard receipt.commandId == command.id, receipt.eventId == command.eventId, receipt.resultingRevision > 0 else {
            throw TrailError.message("Mac 回执里的编号不匹配，原问题仍保存在手机上。")
        }
        var updatedInput = command.draft.input ?? StudyInput(selectedText: selectedText, contextText: contextText)
        updatedInput.selectedText = selectedText
        if updatedInput.contextText == nil {
            updatedInput.contextText = contextText
        }
        let encodedInput = try APIJSON.encode(updatedInput)
        try db.transaction {
            try db.execute(
                "UPDATE local_studies SET input_json = ?, revision = ? WHERE id = ?",
                [.blob(encodedInput), .integer(Int64(receipt.resultingRevision)), .text(command.eventId)]
            )
            try db.execute("""
                UPDATE outbox SET state = 'acknowledged', resulting_revision = ?, last_error = NULL, error_code = NULL, request_body = NULL,
                                  acknowledged_at_ms = ? WHERE command_id = ?
                """, [.integer(Int64(receipt.resultingRevision)), .integer(nowInMilliseconds()), .text(command.id)])
        }

        if let photoID = command.draft.input?.contextPayload?.photoId {
            try? cleanReceivedPhoto(photoID)
        }
    }

    func recoverDuplicateCreate(_ command: QueuedCommand, snapshot: EventSnapshot) throws {
        guard command.draft.type == .createEvent, snapshot.event.id == command.eventId, snapshot.event.revision > 0 else {
            return
        }
        var updatedInput = command.draft.input ?? StudyInput(selectedText: snapshot.currentInput?.selectedText ?? "", contextText: snapshot.currentInput?.contextText)
        if let current = snapshot.currentInput {
            updatedInput.selectedText = current.selectedText
            updatedInput.contextText = current.contextText
        }
        let encodedInput = try APIJSON.encode(updatedInput)
        let encodedSnapshot = try APIJSON.encode(snapshot)
        try db.transaction {
            try db.execute("""
                UPDATE local_studies
                   SET input_json = ?, revision = ?, snapshot_revision = ?, snapshot_json = ?
                 WHERE id = ?
                """, [.blob(encodedInput), .integer(Int64(snapshot.event.revision)),
                      .integer(Int64(snapshot.event.revision)), .blob(encodedSnapshot), .text(command.eventId)])
            try db.execute("""
                UPDATE outbox
                   SET state = 'acknowledged', resulting_revision = ?, last_error = NULL, error_code = NULL,
                       request_body = NULL, acknowledged_at_ms = ?
                 WHERE command_id = ?
                """, [.integer(Int64(snapshot.event.revision)), .integer(nowInMilliseconds()), .text(command.id)])
        }
        if let photoID = command.draft.input?.contextPayload?.photoId {
            try? cleanReceivedPhoto(photoID)
        }
    }

    func deferWhileProcessing(_ command: QueuedCommand, delayMs: Int64 = 1200) throws {
        try db.execute("""
            UPDATE outbox
               SET state = 'queued', next_attempt_at_ms = ?, last_error = NULL, error_code = 'reading_photo'
             WHERE command_id = ? AND state IN ('queued', 'sending')
            """, [.integer(nowInMilliseconds() + delayMs), .text(command.id)])
    }

    private func cleanReceivedPhoto(_ id: String) throws {
        let path = try db.read("SELECT relative_path FROM intake_files WHERE file_id = ? AND state = 'received'",
                               [.text(id)], map: { $0.text(0) }).first ?? nil
        guard let path else { return }
        let file = photoDirectory.appending(path: path)
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        try db.execute("UPDATE intake_files SET relative_path = NULL WHERE file_id = ?", [.text(id)])
    }

    func rememberFailure(_ command: QueuedCommand, message: String, code: String?, needsAttention: Bool) throws {
        let delay = min(60_000, 1000 * (1 << min(command.attempt, 6)))
        let jitter = Int64.random(in: 0...Int64(delay / 5))
        try db.execute("""
            UPDATE outbox SET state = ?, attempt = attempt + 1, next_attempt_at_ms = ?, last_error = ?, error_code = ?
             WHERE command_id = ?
            """, [.text(needsAttention ? "needs_attention" : "queued"),
                  .integer(nowInMilliseconds() + Int64(delay) + jitter), .text(message), SQLValue(code), .text(command.id)])
    }

    func retryWaiting() throws {
        try db.execute("UPDATE outbox SET next_attempt_at_ms = 0 WHERE state IN ('queued', 'sending')")
        try db.execute("UPDATE intake_files SET next_attempt_at_ms = 0 WHERE kind = 'audio' AND state NOT IN ('received', 'needs_attention')")
        try db.execute("UPDATE watch_selections SET next_attempt_at_ms = 0 WHERE state = 'pending' AND COALESCE(needs_attention, 0) = 0")
    }

    func retryAfterPairing() throws {
        try db.execute("""
            UPDATE outbox SET state = 'queued', next_attempt_at_ms = 0, last_error = NULL, error_code = NULL
             WHERE state = 'needs_attention' AND error_code = 'unpaired'
            """)
        try db.execute("""
            UPDATE intake_files SET state = 'receiving', next_attempt_at_ms = 0, error = NULL
             WHERE kind = 'audio' AND state = 'needs_attention'
            """)
        try db.execute("""
            UPDATE watch_selections SET needs_attention = 0, next_attempt_at_ms = 0, last_error = NULL, error_code = NULL
             WHERE state = 'pending' AND COALESCE(needs_attention, 0) != 0 AND error_code = 'unpaired'
            """)
        try retryWaiting()
    }

    func checkServiceID(_ id: String) throws {
        let current = try db.read("SELECT value FROM settings WHERE key = 'service_id'", map: { $0.text(0) }).first ?? nil
        if let current, current != id {
            throw TrailError.message("这个码来自另一台 Mac。请使用原来的 Mac 配对。")
        }
    }

    func bindServiceID(_ id: String) throws {
        try checkServiceID(id)
        try db.execute("INSERT OR IGNORE INTO settings VALUES ('service_id', ?)", [.text(id)])
    }

    func resolveConflict(_ commandID: String, eventID: String, revision: Int, retry: Bool) throws {
        try db.transaction {
            // Re-check the revision the user actually saw before allowing a new command.
            let actual = try db.read("SELECT snapshot_revision FROM local_studies WHERE id = ?", [.text(eventID)]) {
                $0.integer(0).map(Int.init)
            }.first ?? nil
            guard actual == revision else { throw TrailError.message("Mac 上的记录又变了，请先刷新。") }
            if retry {
                try db.execute("""
                    UPDATE outbox SET command_id = ?, initial_revision = ?, request_body = NULL, request_sha256 = NULL,
                        state = 'queued', attempt = 0, next_attempt_at_ms = 0, last_error = NULL, error_code = NULL
                     WHERE command_id = ? AND event_id = ? AND state = 'needs_attention' AND error_code = 'revision_conflict'
                    """, [.text(newID()), .integer(Int64(revision)), .text(commandID), .text(eventID)])
            } else {
                try db.execute("""
                    UPDATE outbox SET state = 'cancelled', request_body = NULL
                     WHERE command_id = ? AND event_id = ? AND state = 'needs_attention' AND error_code = 'revision_conflict'
                    """, [.text(commandID), .text(eventID)])
                try db.execute("""
                    UPDATE outbox SET initial_revision = ?
                     WHERE command_id = (
                        SELECT command_id FROM outbox WHERE event_id = ? AND state = 'queued'
                         ORDER BY local_sequence LIMIT 1)
                    """, [.integer(Int64(revision)), .text(eventID)])
            }
        }
    }

    func cancelRejected(_ commandID: String) throws {
        try db.execute("""
            UPDATE outbox SET state = 'cancelled', request_body = NULL
            WHERE command_id = ? AND state = 'needs_attention' AND command_type != 'create_event'
              AND COALESCE(error_code, '') NOT IN ('unpaired', 'revision_conflict')
            """, [.text(commandID)])
    }

    func cancelQueuedCommand(_ commandID: String) throws {
        try db.execute("""
            UPDATE outbox SET state = 'cancelled', request_body = NULL
            WHERE command_id = ? AND state = 'queued' AND request_body IS NULL AND command_type != 'create_event'
            """, [.text(commandID)])
    }

    func applyCheckpoint(_ checkpoint: MessageCheckpoint, eventID: String) throws -> Bool {
        let current = try db.read("SELECT snapshot_json FROM local_studies WHERE id = ?", [.text(eventID)]) {
            try $0.data(0).map { try APIJSON.decode(EventSnapshot.self, from: $0) }
        }.first ?? nil
        guard var snapshot = current,
              let index = snapshot.messages.firstIndex(where: { $0.id == checkpoint.messageId }),
              checkpoint.contentRevision > snapshot.messages[index].contentRevision else { return false }
        snapshot.messages[index].contentRevision = checkpoint.contentRevision
        snapshot.messages[index].contentMarkdown = checkpoint.contentMarkdown
        snapshot.messages[index].generationStatus = checkpoint.generationStatus
        try saveSnapshot(snapshot)
        return true
    }

    func saveSnapshot(_ snapshot: EventSnapshot) throws {
        try db.transaction {
            let existingRows = try db.read("SELECT snapshot_json, revision FROM local_studies WHERE id = ?", [.text(snapshot.event.id)]) {
                (try $0.data(0).map { try APIJSON.decode(EventSnapshot.self, from: $0) }, $0.integer(1).map(Int.init))
            }
            let hasRow = !existingRows.isEmpty
            let previous = existingRows.first?.0 ?? nil
            let existingRevision = existingRows.first?.1 ?? nil
            guard (previous?.event.revision ?? 0) <= snapshot.event.revision else { return }
            var merged = snapshot
            if let previous {
                let messages = Dictionary(previous.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for index in merged.messages.indices {
                    let incoming = merged.messages[index]
                    if let local = messages[incoming.id], local.contentRevision > incoming.contentRevision {
                        merged.messages[index].contentMarkdown = local.contentMarkdown
                        merged.messages[index].contentRevision = local.contentRevision
                        merged.messages[index].generationStatus = local.generationStatus
                    }
                    if merged.messages[index].candidates.isEmpty,
                       let local = messages[incoming.id], !local.candidates.isEmpty {
                        merged.messages[index].candidates = local.candidates
                    }
                }
            }
            let nextRevision = max(existingRevision ?? 0, merged.event.revision)
            if hasRow {
                try db.execute("UPDATE local_studies SET revision = ?, snapshot_json = ?, snapshot_revision = ? WHERE id = ?",
                               [.integer(Int64(nextRevision)), .blob(try APIJSON.encode(merged)),
                                .integer(Int64(merged.event.revision)), .text(merged.event.id)])
            } else {
                let currentInput = merged.currentInput
                let studyInput = StudyInput(
                    selectedText: currentInput?.selectedText ?? "",
                    contextText: currentInput?.contextText,
                    sourceTitle: currentInput?.sourceTitle
                )
                let firstUserQuestion = merged.messages.first(where: { $0.role == "user" })?.contentMarkdown.nonBlank
                try db.execute("""
                    INSERT INTO local_studies (id, input_json, question, created_at_ms, revision, snapshot_revision, snapshot_json, source, mode)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [
                        .text(merged.event.id),
                        .blob(try APIJSON.encode(studyInput)),
                        SQLValue(firstUserQuestion),
                        .integer(nowInMilliseconds()),
                        .integer(Int64(nextRevision)),
                        .integer(Int64(merged.event.revision)),
                        .blob(try APIJSON.encode(merged)),
                        SQLValue(merged.event.source),
                        SQLValue(merged.event.mode?.rawValue)
                    ])
            }
            try db.execute("""
                DELETE FROM outbox WHERE event_id = ? AND state = 'acknowledged' AND resulting_revision <= ?
                  AND acknowledged_at_ms < ?
                """, [.text(merged.event.id), .integer(Int64(merged.event.revision)),
                      .integer(nowInMilliseconds() - 30 * 24 * 60 * 60 * 1000)])
            try db.execute("""
                UPDATE outbox SET draft_json = ? WHERE event_id = ? AND state = 'acknowledged' AND resulting_revision <= ?
                  AND draft_json <> ?
                """, [.blob(Data("{}".utf8)), .text(merged.event.id), .integer(Int64(merged.event.revision)), .blob(Data("{}".utf8))])
        }
    }

    private static func cleanOrphanPhotos(_ db: SQLiteStore, directory: URL) throws {
        let referenced = Set(try db.read("SELECT relative_path FROM intake_files WHERE kind = 'photo' AND relative_path IS NOT NULL") {
            $0.text(0)
        }.compactMap { $0 })
        // Only this app writes to Photos. Remove copies left before the create transaction committed.
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where file.pathExtension == "jpg" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
                && !referenced.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func cleanOrphanAudio(_ db: SQLiteStore, directory: URL) throws {
        let referenced = Set(try db.read("SELECT relative_path FROM intake_files WHERE kind = 'audio' AND relative_path IS NOT NULL") {
            $0.text(0)
        }.compactMap { $0 })
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where file.pathExtension == "m4a" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
                && !referenced.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - Watch Audio Reception, Upload & Selection Delivery

    private struct StoredAudioMetadata: Codable, Sendable {
        let sessionId: String
        let segmentStartMs: Int64
        let segmentEndMs: Int64
        let durationMs: Int64
        let recordedAtMs: Int64?
        let bookmarksMs: [Int64]
    }

    struct AudioUpload: Sendable {
        let id: String
        let data: Data
        let digest: String
        let sessionId: String
        let segmentStartMs: Int64
        let segmentEndMs: Int64
        let recordedAtMs: Int64?
        let bookmarksMs: [Int64]
        let attempt: Int
    }

    struct PendingWatchSelection: Sendable {
        let candidateId: String
        let fileId: String
        let transcriptVersion: Int
        let firstUnitId: String
        let lastUnitId: String
        let mode: String
        let question: String?
        let attempt: Int
    }

    struct LocalAudioRecord: Sendable {
        let fileId: String
        let sessionId: String?
        let byteCount: Int
        let createdAtMs: Int64
        let segmentStartMs: Int64
        let segmentEndMs: Int64
        let bookmarksMs: [Int64]
        let pendingUpload: Bool
    }

    func receiveWatchAudio(
        from stagingURL: URL,
        fileId rawFileID: String,
        expectedSha256 rawSHA: String,
        sessionId rawSessionID: String?,
        segmentStartMs: Int64,
        segmentEndMs: Int64,
        durationMs: Int64,
        recordedAtMs: Int64? = nil,
        bookmarksMs: [Int64]
    ) throws -> String {
        guard let fileUUID = UUID(uuidString: rawFileID) else {
            throw TrailError.message("手表录音编号无效。")
        }
        let fileID = fileUUID.uuidString.lowercased()
        let expectedSHA = rawSHA.lowercased()
        guard expectedSHA.count == 64 else {
            throw TrailError.message("手表录音缺少有效 SHA-256 摘要。")
        }

        if let existingSHA = try db.read("SELECT sha256 FROM intake_files WHERE file_id = ? AND kind = 'audio'", [.text(fileID)], map: { $0.text(0) }).first ?? nil {
            try? FileManager.default.removeItem(at: stagingURL)
            guard existingSHA.lowercased() == expectedSHA else {
                throw TrailError.message("同一手表录音编号出现不同内容，手机已拒绝覆盖。")
            }
            return fileID
        }

        let data = try Data(contentsOf: stagingURL)
        defer { try? FileManager.default.removeItem(at: stagingURL) }
        guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else {
            throw TrailError.message("单段手表录音超过 16 MB 上限或为空。")
        }
        let actualSHA = sha256(data)
        guard actualSHA == expectedSHA else {
            throw TrailError.message("手表录音摘要校验未通过，将由手表重试发送。")
        }

        let total = try db.read("SELECT COALESCE(SUM(byte_count), 0) FROM intake_files WHERE relative_path IS NOT NULL",
                                map: { $0.integer(0) ?? 0 }).first ?? 0
        let capacity = try audioDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard total + Int64(data.count) <= 2 * 1024 * 1024 * 1024,
              (capacity.volumeAvailableCapacityForImportantUsage ?? .max) - Int64(data.count) >= 1024 * 1024 * 1024 else {
            throw TrailError.message("手机暂存空间不足，请腾出空间后再同步手表录音。")
        }

        let sessionID = rawSessionID.flatMap(UUID.init(uuidString:))?.uuidString.lowercased() ?? fileID
        let segStart = max(0, segmentStartMs)
        let segEnd = max(segStart + 1, segmentEndMs > segStart ? segmentEndMs : (segStart + max(1, durationMs)))
        let meta = StoredAudioMetadata(
            sessionId: sessionID,
            segmentStartMs: segStart,
            segmentEndMs: segEnd,
            durationMs: max(1, durationMs),
            recordedAtMs: recordedAtMs,
            bookmarksMs: bookmarksMs
        )
        let metaJSON = String(decoding: try APIJSON.encode(meta), as: UTF8.self)
        let fileName = fileID + ".m4a"
        let finalURL = audioDirectory.appending(path: fileName)
        let now = nowInMilliseconds()

        try data.write(to: finalURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        do {
            guard sha256(try Data(contentsOf: finalURL)) == expectedSHA else {
                throw TrailError.message("手机落盘录音校验失败。")
            }
            try db.transaction {
                try db.execute("""
                    INSERT INTO intake_files(file_id, owner_namespace, kind, sha256, byte_count, relative_path, state, created_at_ms, metadata_json)
                    VALUES (?, ?, 'audio', ?, ?, ?, 'receiving', ?, ?)
                    """, [
                        .text(fileID), .text(namespace), .text(expectedSHA),
                        .integer(Int64(data.count)), .text(fileName), .integer(now), .text(metaJSON)
                    ])
            }
        } catch {
            try? FileManager.default.removeItem(at: finalURL)
            throw error
        }
        return fileID
    }

    func watchReceiptStatus(for candidateIDs: [String]) throws -> (acknowledged: [String], missing: [String]) {
        let normalized = candidateIDs.compactMap { UUID(uuidString: $0)?.uuidString.lowercased() }
        guard !normalized.isEmpty else { return ([], []) }
        let existing = Set(try db.read("SELECT file_id FROM intake_files WHERE kind = 'audio'", map: { $0.text(0)?.lowercased() }).compactMap { $0 })
        let acked = normalized.filter { existing.contains($0) }
        let missing = normalized.filter { !existing.contains($0) }
        return (acked, missing)
    }

    func recentAcknowledgedAudioIDs(limit: Int = 200) throws -> [String] {
        try db.read("""
            SELECT file_id FROM intake_files WHERE kind = 'audio' ORDER BY created_at_ms DESC LIMIT ?
            """, [.integer(Int64(limit))], map: { $0.text(0) }).compactMap { $0 }
    }

    func hasPendingWatchWork(nowMs: Int64 = nowInMilliseconds()) throws -> Bool {
        let hasAudio = try db.read("""
            SELECT 1 FROM intake_files
            WHERE kind = 'audio' AND state NOT IN ('received', 'needs_attention')
              AND relative_path IS NOT NULL AND COALESCE(next_attempt_at_ms, 0) <= ?
            LIMIT 1
            """, [.integer(nowMs)]) { _ in true }.first == true
        if hasAudio { return true }
        return try db.read("""
            SELECT 1 FROM watch_selections
            WHERE state = 'pending' AND COALESCE(needs_attention, 0) = 0
              AND COALESCE(next_attempt_at_ms, 0) <= ?
            LIMIT 1
            """, [.integer(nowMs)]) { _ in true }.first == true
    }

    func nextRetryDelayMs(nowMs: Int64 = nowInMilliseconds()) throws -> Int64? {
        let earliest = try db.read("""
            SELECT MIN(due_ms) FROM (
                SELECT COALESCE(next_attempt_at_ms, 0) AS due_ms
                  FROM outbox
                 WHERE state IN ('queued', 'sending')
                UNION ALL
                SELECT COALESCE(next_attempt_at_ms, 0) AS due_ms
                  FROM intake_files
                 WHERE kind = 'audio' AND state NOT IN ('received', 'needs_attention')
                   AND relative_path IS NOT NULL
                UNION ALL
                SELECT COALESCE(next_attempt_at_ms, 0) AS due_ms
                  FROM watch_selections
                 WHERE state = 'pending' AND COALESCE(needs_attention, 0) = 0
            )
            """) { $0.integer(0) }.first ?? nil
        guard let earliest else { return nil }
        return earliest <= nowMs ? 0 : max(250, earliest - nowMs)
    }

    func pendingAudioUploads(nowMs: Int64 = nowInMilliseconds()) throws -> [AudioUpload] {
        try db.read("""
            SELECT file_id, relative_path, sha256, metadata_json, COALESCE(attempt, 0)
            FROM intake_files
            WHERE kind = 'audio' AND state NOT IN ('received', 'needs_attention')
              AND relative_path IS NOT NULL AND COALESCE(next_attempt_at_ms, 0) <= ?
            ORDER BY created_at_ms ASC
            """, [.integer(nowMs)]) { row in
            let id = try row.required(row.text(0))
            let rel = try row.required(row.text(1))
            let expectedDigest = try row.required(row.text(2))
            let data = try Data(contentsOf: audioDirectory.appending(path: rel))
            guard sha256(data) == expectedDigest else {
                throw TrailError.message("手机暂存录音摘要校验失败，已保留原文件。")
            }
            let meta = row.text(3).flatMap { try? APIJSON.decode(StoredAudioMetadata.self, from: Data($0.utf8)) }
            let attempt = Int(row.integer(4) ?? 0)
            return AudioUpload(
                id: id,
                data: data,
                digest: expectedDigest,
                sessionId: meta?.sessionId ?? id,
                segmentStartMs: meta?.segmentStartMs ?? 0,
                segmentEndMs: meta?.segmentEndMs ?? 60_000,
                recordedAtMs: meta?.recordedAtMs,
                bookmarksMs: meta?.bookmarksMs ?? [],
                attempt: attempt
            )
        }
    }

    func rememberAudioUploadFailure(_ id: String, attempt: Int, message: String, needsAttention: Bool) throws {
        let delay = min(60_000, 1000 * (1 << min(attempt, 6)))
        let jitter = Int64.random(in: 0...Int64(delay / 5))
        try db.execute("""
            UPDATE intake_files
               SET state = ?, attempt = COALESCE(attempt, 0) + 1, next_attempt_at_ms = ?, error = ?
             WHERE file_id = ? AND kind = 'audio' AND state != 'received'
            """, [
                .text(needsAttention ? "needs_attention" : "receiving"),
                .integer(nowInMilliseconds() + Int64(delay) + jitter),
                .text(message),
                .text(id)
            ])
    }

    func audioReceivedByMac(_ id: String) throws {
        let rel = try db.read("SELECT relative_path FROM intake_files WHERE file_id = ? AND kind = 'audio'",
                              [.text(id)], map: { $0.text(0) }).first ?? nil
        if let rel {
            let fileURL = audioDirectory.appending(path: rel)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
        }
        try db.execute("""
            UPDATE intake_files
               SET state = 'received', relative_path = NULL, processed_at_ms = ?, error = NULL, next_attempt_at_ms = 0
             WHERE file_id = ? AND kind = 'audio'
            """, [.integer(nowInMilliseconds()), .text(id)])
    }

    func localAudioRecords() throws -> [LocalAudioRecord] {
        try db.read("""
            SELECT file_id, byte_count, created_at_ms, relative_path, state, metadata_json
            FROM intake_files WHERE kind = 'audio' ORDER BY created_at_ms DESC LIMIT 500
            """) { row in
            let id = try row.required(row.text(0))
            let bytes = Int(row.integer(1) ?? 0)
            let created = row.integer(2) ?? 0
            let rel = row.text(3)
            let state = row.text(4) ?? "receiving"
            let meta = row.text(5).flatMap { try? APIJSON.decode(StoredAudioMetadata.self, from: Data($0.utf8)) }
            return LocalAudioRecord(
                fileId: id,
                sessionId: meta?.sessionId,
                byteCount: bytes,
                createdAtMs: created,
                segmentStartMs: meta?.segmentStartMs ?? 0,
                segmentEndMs: meta?.segmentEndMs ?? 0,
                bookmarksMs: meta?.bookmarksMs ?? [],
                pendingUpload: rel != nil && state != "received"
            )
        }
    }

    func enqueueWatchSelection(_ draft: WatchSelectionDraft) throws -> String {
        guard let selected = draft.selectedText.nonBlank else {
            throw TrailError.message("请先选择至少一句转写对话。")
        }
        let question = draft.question?.nonBlank
        if let existingID = try db.read("""
            SELECT candidate_id FROM watch_selections
            WHERE file_id = ? AND transcript_version = ? AND first_unit_id = ?
              AND last_unit_id = ? AND mode = ? AND COALESCE(question, '') = ?
            LIMIT 1
            """, [
                .text(draft.fileId), .integer(Int64(draft.transcriptVersion)),
                .text(draft.firstUnitId), .text(draft.lastUnitId),
                .text(draft.mode.rawValue), .text(question ?? "")
            ], map: { $0.text(0) }).first ?? nil {
            return existingID
        }

        let candidateID = newID()
        let now = nowInMilliseconds()
        let input = StudyInput(selectedText: selected, contextText: draft.contextText?.nonBlank)
        try input.validate()
        try db.transaction {
            try db.execute("""
                INSERT INTO local_studies (id, input_json, question, created_at_ms, source, mode)
                VALUES (?, ?, ?, ?, 'watch', ?)
                """, [
                    .text(candidateID), .blob(try APIJSON.encode(input)),
                    SQLValue(question), .integer(now), .text(draft.mode.rawValue)
                ])
            try db.execute("""
                INSERT INTO watch_selections (
                    candidate_id, file_id, transcript_version, first_unit_id, last_unit_id, mode, question, state, created_at_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, 'pending', ?)
                """, [
                    .text(candidateID), .text(draft.fileId), .integer(Int64(draft.transcriptVersion)),
                    .text(draft.firstUnitId), .text(draft.lastUnitId), .text(draft.mode.rawValue),
                    SQLValue(question), .integer(now)
                ])
        }
        return candidateID
    }

    func pendingWatchSelections(nowMs: Int64 = nowInMilliseconds()) throws -> [PendingWatchSelection] {
        try db.read("""
            SELECT candidate_id, file_id, transcript_version, first_unit_id, last_unit_id, mode, question, COALESCE(attempt, 0)
            FROM watch_selections
            WHERE state = 'pending' AND COALESCE(needs_attention, 0) = 0 AND COALESCE(next_attempt_at_ms, 0) <= ?
            ORDER BY created_at_ms ASC
            """, [.integer(nowMs)]) { row in
            PendingWatchSelection(
                candidateId: try row.required(row.text(0)),
                fileId: try row.required(row.text(1)),
                transcriptVersion: Int(try row.required(row.integer(2))),
                firstUnitId: try row.required(row.text(3)),
                lastUnitId: try row.required(row.text(4)),
                mode: try row.required(row.text(5)),
                question: row.text(6),
                attempt: Int(row.integer(7) ?? 0)
            )
        }
    }

    func rememberWatchSelectionFailure(_ candidateID: String, attempt: Int, message: String, code: String?, needsAttention: Bool) throws {
        let delay = min(60_000, 1000 * (1 << min(attempt, 6)))
        let jitter = Int64.random(in: 0...Int64(delay / 5))
        try db.execute("""
            UPDATE watch_selections
               SET needs_attention = ?, attempt = COALESCE(attempt, 0) + 1, next_attempt_at_ms = ?,
                   last_error = ?, error_code = ?
             WHERE candidate_id = ? AND state = 'pending'
            """, [
                .integer(needsAttention ? 1 : 0),
                .integer(nowInMilliseconds() + Int64(delay) + jitter),
                .text(message),
                SQLValue(code),
                .text(candidateID)
            ])
    }

    func acknowledgeWatchSelection(_ candidateID: String, revision: Int) throws {
        try db.transaction {
            try db.execute("UPDATE local_studies SET revision = ? WHERE id = ?",
                           [.integer(Int64(revision)), .text(candidateID)])
            try db.execute("""
                UPDATE watch_selections
                   SET state = 'acknowledged', needs_attention = 0, last_error = NULL, error_code = NULL, next_attempt_at_ms = 0
                 WHERE candidate_id = ?
                """, [.text(candidateID)])
        }
    }

    func cachedRecordingList() throws -> [WatchRecordingItem] {
        guard let json = try db.read("SELECT value FROM settings WHERE key='watch_recordings'", map: { $0.text(0) }).first ?? nil else { return [] }
        return try APIJSON.decode([WatchRecordingItem].self, from: Data(json.utf8))
    }

    func cacheRecordingList(_ items: [WatchRecordingItem]) throws {
        let json = String(decoding: try APIJSON.encode(items), as: UTF8.self)
        try db.execute("INSERT OR REPLACE INTO settings(key, value) VALUES ('watch_recordings', ?)", [.text(json)])
    }

    func cachedTranscript(_ fileID: String) throws -> WatchTranscriptDocument? {
        guard let json = try db.read("SELECT document FROM watch_reading_cache WHERE file_id=?", [.text(fileID)], map: { $0.text(0) }).first ?? nil else { return nil }
        return try APIJSON.decode(WatchTranscriptDocument.self, from: Data(json.utf8))
    }

    func cacheTranscript(_ document: WatchTranscriptDocument) throws {
        let json = String(decoding: try APIJSON.encode(document), as: UTF8.self)
        try db.transaction {
            try db.execute("INSERT OR REPLACE INTO watch_reading_cache(file_id, document) VALUES (?, ?)", [.text(document.fileId), .text(json)])
            try db.execute("DELETE FROM watch_reading_cache WHERE rowid NOT IN (SELECT rowid FROM watch_reading_cache ORDER BY rowid DESC LIMIT 12)")
        }
    }

    func cachedVocabulary() throws -> [WatchVocabularyEntry] {
        try db.read("""
            SELECT id, term, note, created_at_ms, updated_at_ms
            FROM watch_vocabulary_cache
            ORDER BY updated_at_ms DESC, term ASC
            LIMIT 500
            """) { row in
            WatchVocabularyEntry(
                id: try row.required(row.text(0)),
                term: try row.required(row.text(1)),
                note: row.text(2)?.nonBlank,
                createdAtMs: row.integer(3) ?? 0,
                updatedAtMs: row.integer(4) ?? 0
            )
        }
    }

    func replaceCachedVocabulary(_ entries: [WatchVocabularyEntry]) throws {
        try db.transaction {
            try db.execute("DELETE FROM watch_vocabulary_cache")
            for item in entries {
                try db.execute("""
                    INSERT INTO watch_vocabulary_cache (id, term, note, created_at_ms, updated_at_ms)
                    VALUES (?, ?, ?, ?, ?)
                    """, [
                        .text(item.id), .text(item.term), SQLValue(item.note?.nonBlank),
                        .integer(item.createdAtMs), .integer(item.updatedAtMs)
                    ])
            }
        }
    }

    private static let commandColumns = """
        o.command_id, o.event_id, o.local_sequence, o.draft_json, o.initial_revision,
        o.request_body, o.state, o.attempt, o.next_attempt_at_ms, o.last_error, o.error_code
        """

    private static func readCommand(_ row: SQLiteStore.Row) throws -> QueuedCommand {
        let draft = try APIJSON.decode(CommandDraft.self, from: row.required(row.data(3)))
        return QueuedCommand(id: try row.required(row.text(0)), eventId: try row.required(row.text(1)),
                             sequence: Int(try row.required(row.integer(2))), draft: draft,
                             initialRevision: row.integer(4).map(Int.init), body: row.data(5),
                             state: try row.required(row.text(6)), attempt: Int(row.integer(7) ?? 0),
                             nextAttemptAtMs: row.integer(8) ?? 0, lastError: row.text(9), errorCode: row.text(10))
    }

    private static let schema = """
        PRAGMA foreign_keys = ON;
        CREATE TABLE IF NOT EXISTS watch_reading_cache (file_id TEXT NOT NULL UNIQUE, document TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS local_studies (
            id TEXT PRIMARY KEY, input_json BLOB NOT NULL, question TEXT, created_at_ms INTEGER NOT NULL,
            revision INTEGER, snapshot_json BLOB, snapshot_revision INTEGER
        );
        CREATE TABLE IF NOT EXISTS intake_files (
            file_id TEXT PRIMARY KEY, owner_namespace TEXT NOT NULL, kind TEXT NOT NULL,
            sha256 TEXT NOT NULL, byte_count INTEGER NOT NULL, relative_path TEXT,
            metadata_json TEXT, attempt INTEGER NOT NULL DEFAULT 0, next_attempt_at_ms INTEGER NOT NULL DEFAULT 0,
            state TEXT NOT NULL, created_at_ms INTEGER NOT NULL, processed_at_ms INTEGER,
            delete_after_ms INTEGER, error TEXT
        );
        CREATE TABLE IF NOT EXISTS outbox (
            command_id TEXT PRIMARY KEY, namespace TEXT NOT NULL,
            event_id TEXT NOT NULL REFERENCES local_studies(id), local_sequence INTEGER NOT NULL,
            command_type TEXT NOT NULL, draft_json BLOB NOT NULL, initial_revision INTEGER,
            request_body BLOB, request_sha256 TEXT, state TEXT NOT NULL DEFAULT 'queued'
                CHECK (state IN ('queued', 'sending', 'acknowledged', 'needs_attention', 'cancelled')),
            attempt INTEGER NOT NULL DEFAULT 0, next_attempt_at_ms INTEGER NOT NULL DEFAULT 0,
            last_error TEXT, error_code TEXT, created_at_ms INTEGER NOT NULL,
            resulting_revision INTEGER, acknowledged_at_ms INTEGER,
            UNIQUE(event_id, local_sequence)
        );
        CREATE TABLE IF NOT EXISTS watch_selections (
            candidate_id TEXT PRIMARY KEY REFERENCES local_studies(id),
            file_id TEXT NOT NULL,
            transcript_version INTEGER NOT NULL,
            first_unit_id TEXT NOT NULL,
            last_unit_id TEXT NOT NULL,
            mode TEXT NOT NULL,
            question TEXT,
            needs_attention INTEGER NOT NULL DEFAULT 0,
            attempt INTEGER NOT NULL DEFAULT 0,
            next_attempt_at_ms INTEGER NOT NULL DEFAULT 0,
            last_error TEXT,
            error_code TEXT,
            state TEXT NOT NULL DEFAULT 'pending' CHECK (state IN ('pending', 'acknowledged')),
            created_at_ms INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS watch_vocabulary_cache (
            id TEXT PRIMARY KEY,
            term TEXT NOT NULL,
            note TEXT,
            created_at_ms INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL
        );
        """

    private static let indexes = """
        CREATE INDEX IF NOT EXISTS idx_local_studies_created ON local_studies(created_at_ms DESC, id ASC);
        CREATE INDEX IF NOT EXISTS idx_outbox_state_due ON outbox(state, next_attempt_at_ms, created_at_ms, local_sequence);
        CREATE INDEX IF NOT EXISTS idx_outbox_event ON outbox(event_id, local_sequence);
        CREATE INDEX IF NOT EXISTS idx_intake_kind_state_due ON intake_files(kind, state, next_attempt_at_ms, created_at_ms);
        CREATE INDEX IF NOT EXISTS idx_watch_sel_state_due ON watch_selections(state, needs_attention, next_attempt_at_ms);
        """
}

func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
