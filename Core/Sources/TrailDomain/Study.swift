import CoreGraphics
import Foundation

package enum SceneCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case book, game, sign, other
    package var id: Self { self }

    package var title: String {
        switch self {
        case .book: "书页"
        case .game: "游戏"
        case .sign: "标牌"
        case .other: "其他"
        }
    }
}

package enum LearningReason: String, Codable, CaseIterable, Identifiable, Sendable {
    case word, phrase, grammar, pronunciation
    package var id: Self { self }

    package var title: String {
        switch self {
        case .word: "单词"
        case .phrase: "短语"
        case .grammar: "语法"
        case .pronunciation: "发音"
        }
    }
}

package enum StudyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case comprehension, expression, correction
    package var id: Self { self }

    package var title: String {
        switch self {
        case .comprehension: "理解"
        case .expression: "中文求英文"
        case .correction: "英文纠错"
        }
    }

    package var subtitle: String {
        switch self {
        case .comprehension: "听到了英文想弄懂意思与场景"
        case .expression: "说了中文，想知道母语者怎么说"
        case .correction: "说了英文，想检查并润色得更地道"
        }
    }
}

package struct WatchRecordingItem: Codable, Identifiable, Equatable, Sendable {
    package init(
        fileId: String,
        sessionId: String?,
        byteCount: Int,
        createdAtMs: Int64,
        segmentStartMs: Int64,
        segmentEndMs: Int64,
        bookmarksMs: [Int64],
        localPendingUpload: Bool,
        hasLocalFileOnMac: Bool = false,
        macState: String?,
        transcriptionState: String?,
        translationState: String? = nil,
        latestTranscriptVersion: Int?,
        previewText: String? = nil,
        previewEnglish: String? = nil,
        error: String?
    ) {
        self.fileId = fileId
        self.sessionId = sessionId
        self.byteCount = byteCount
        self.createdAtMs = createdAtMs
        self.segmentStartMs = segmentStartMs
        self.segmentEndMs = segmentEndMs
        self.bookmarksMs = bookmarksMs
        self.localPendingUpload = localPendingUpload
        self.hasLocalFileOnMac = hasLocalFileOnMac
        self.macState = macState
        self.transcriptionState = transcriptionState
        self.translationState = translationState
        self.latestTranscriptVersion = latestTranscriptVersion
        self.previewText = previewText
        self.previewEnglish = previewEnglish
        self.error = error
    }

    package let fileId: String
    package let sessionId: String?
    package let byteCount: Int
    package let createdAtMs: Int64
    package let segmentStartMs: Int64
    package let segmentEndMs: Int64
    package let bookmarksMs: [Int64]
    package let localPendingUpload: Bool
    package let hasLocalFileOnMac: Bool
    package let macState: String?
    package let transcriptionState: String?
    package let translationState: String?
    package let latestTranscriptVersion: Int?
    package let previewText: String?
    package let previewEnglish: String?
    package let error: String?
    package var id: String { fileId }

    package var canOpenTranscript: Bool {
        latestTranscriptVersion != nil || transcriptionState == "completed"
    }
}

package struct WatchTranscriptUnit: Codable, Identifiable, Equatable, Sendable {
    package init(
        unitId: String,
        index: Int,
        startMs: Int64,
        endMs: Int64,
        text: String,
        rawAsrText: String? = nil,
        idiomaticEnglish: String? = nil,
        speakerLabel: String?,
        engineScore: Double?,
        nearBookmark: Bool
    ) {
        self.unitId = unitId
        self.index = index
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.rawAsrText = rawAsrText
        self.idiomaticEnglish = idiomaticEnglish
        self.speakerLabel = speakerLabel
        self.engineScore = engineScore
        self.nearBookmark = nearBookmark
    }

    package let unitId: String
    package let index: Int
    package let startMs: Int64
    package let endMs: Int64
    package let text: String
    package let rawAsrText: String?
    package let idiomaticEnglish: String?
    package let speakerLabel: String?
    package let engineScore: Double?
    package let nearBookmark: Bool
    package var id: String { unitId }
}

package struct WatchTranscriptDocument: Codable, Equatable, Sendable {
    package init(
        fileId: String,
        transcriptVersion: Int,
        recordingSessionId: String,
        segmentStartMs: Int64,
        segmentEndMs: Int64,
        bookmarksMs: [Int64],
        asrEngine: String,
        asrVersion: String,
        translationState: String? = nil,
        translationModel: String? = nil,
        translationError: String? = nil,
        units: [WatchTranscriptUnit]
    ) {
        self.fileId = fileId
        self.transcriptVersion = transcriptVersion
        self.recordingSessionId = recordingSessionId
        self.segmentStartMs = segmentStartMs
        self.segmentEndMs = segmentEndMs
        self.bookmarksMs = bookmarksMs
        self.asrEngine = asrEngine
        self.asrVersion = asrVersion
        self.translationState = translationState
        self.translationModel = translationModel
        self.translationError = translationError
        self.units = units
    }

    package let fileId: String
    package let transcriptVersion: Int
    package let recordingSessionId: String
    package let segmentStartMs: Int64
    package let segmentEndMs: Int64
    package let bookmarksMs: [Int64]
    package let asrEngine: String
    package let asrVersion: String
    package let translationState: String?
    package let translationModel: String?
    package let translationError: String?
    package let units: [WatchTranscriptUnit]
}

package struct WatchVocabularyEntry: Codable, Identifiable, Equatable, Sendable {
    package init(
        id: String,
        term: String,
        note: String?,
        createdAtMs: Int64,
        updatedAtMs: Int64
    ) {
        self.id = id
        self.term = term
        self.note = note
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
    }

    package let id: String
    package let term: String
    package let note: String?
    package let createdAtMs: Int64
    package let updatedAtMs: Int64
}

package struct WatchVocabularyUpsertDraft: Equatable, Sendable {
    package init(
        term: String? = nil,
        note: String? = nil,
        rawText: String? = nil,
        replaceAll: Bool = false
    ) {
        self.term = term
        self.note = note
        self.rawText = rawText
        self.replaceAll = replaceAll
    }

    package let term: String?
    package let note: String?
    package let rawText: String?
    package let replaceAll: Bool
}

package struct WatchSelectionDraft: Equatable, Sendable {
    package init(
        fileId: String,
        transcriptVersion: Int,
        firstUnitId: String,
        lastUnitId: String,
        mode: StudyMode,
        selectedText: String,
        contextText: String?,
        question: String?
    ) {
        self.fileId = fileId
        self.transcriptVersion = transcriptVersion
        self.firstUnitId = firstUnitId
        self.lastUnitId = lastUnitId
        self.mode = mode
        self.selectedText = selectedText
        self.contextText = contextText
        self.question = question
    }

    package let fileId: String
    package let transcriptVersion: Int
    package let firstUnitId: String
    package let lastUnitId: String
    package let mode: StudyMode
    package let selectedText: String
    package let contextText: String?
    package let question: String?
}

package enum APIJSON {
    package static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    package static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }
}

package struct StudyInput: Codable, Sendable {
    package init(selectedText: String, contextText: String?, sceneDescription: String? = nil, sceneDescriptionOrigin: String? = nil, sourceTitle: String? = nil, inputLanguage: String? = nil, contextPayload: PhotoContext? = nil) {
        self.selectedText = selectedText
        self.contextText = contextText
        self.sceneDescription = sceneDescription
        self.sceneDescriptionOrigin = sceneDescriptionOrigin
        self.sourceTitle = sourceTitle
        self.inputLanguage = inputLanguage
        self.contextPayload = contextPayload
    }

    package var selectedText: String
    package var contextText: String?
    package var sceneDescription: String?
    package var sceneDescriptionOrigin: String?
    package var sourceTitle: String?
    package var inputLanguage: String?
    package var payloadVersion = 1
    package var contextPayload: PhotoContext?

    package func validate(allowAwaitingPhotoText: Bool = false) throws {
        guard contextPayload == nil || (allowAwaitingPhotoText && contextPayload?.ocrEngine == "model") || !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TrailError.message("请先选中或输入一句原文。")
        }
        guard selectedText.utf8.count <= 64 * 1024,
              (contextText?.utf8.count ?? 0) <= 256 * 1024,
              (sourceTitle?.utf8.count ?? 0) <= 4096,
              try APIJSON.encode(contextPayload).count <= 512 * 1024 else {
            throw TrailError.message("文字超过上限，请缩小选区或裁剪图片。")
        }
    }
}

package struct PhotoContext: Codable, Sendable {
    package init(photoId: String, sceneCategory: SceneCategory, imageWidth: Int, imageHeight: Int, ocrEngine: String, ocrBlocks: [OCRBlock], selectedBlockIds: [String]) {
        self.photoId = photoId
        self.sceneCategory = sceneCategory
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.ocrEngine = ocrEngine
        self.ocrBlocks = ocrBlocks
        self.selectedBlockIds = selectedBlockIds
    }

    package let photoId: String
    package let sceneCategory: SceneCategory
    package let imageWidth: Int
    package let imageHeight: Int
    package let ocrEngine: String
    package let ocrBlocks: [OCRBlock]
    package let selectedBlockIds: [String]
}

package struct OCRBlock: Codable, Sendable {
    package init(id: String, text: String, bbox: ImageBox) {
        self.id = id
        self.text = text
        self.bbox = bbox
    }

    package let id: String
    package let text: String
    package let bbox: ImageBox
}

package struct ImageBox: Codable, Sendable {
    package let x: Double
    package let y: Double
    package let width: Double
    package let height: Double

    package var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    package init(visionRect: CGRect) {
        let clipped = CGRect(x: visionRect.minX, y: 1 - visionRect.maxY,
                             width: visionRect.width, height: visionRect.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        x = clipped.isNull ? 0 : clipped.minX
        y = clipped.isNull ? 0 : clipped.minY
        width = clipped.isNull ? 0 : clipped.width
        height = clipped.isNull ? 0 : clipped.height
    }
}

package enum CommandType: String, Codable, Sendable {
    case createEvent = "create_event"
    case ask, regenerate, rate, favorite, discard, restore
    case replaceInput = "replace_input"
    case setReason = "set_reason"
    case addOccurrence = "add_occurrence"
    case editOccurrence = "edit_occurrence"
}

package struct CommandDraft: Codable, Sendable {
    package init(
        type: CommandType,
        input: StudyInput? = nil,
        question: String? = nil,
        inputVersion: Int? = nil,
        replyToMessageId: String? = nil,
        usePhoto: Bool? = nil,
        masteryRating: Int? = nil,
        learningReason: LearningReason? = nil,
        messageId: String? = nil,
        value: Bool? = nil,
        occurredAtMs: Int64? = nil,
        originKind: String? = nil,
        anchorField: String? = nil,
        surfaceText: String? = nil,
        canonicalExpression: String? = nil,
        occurrenceKind: String? = nil,
        senseSummary: String? = nil,
        contextualMeaning: String? = nil,
        occurrenceId: String? = nil,
        itemId: String? = nil,
        senseId: String? = nil,
        occurrenceStatus: String? = nil,
        startUtf16: Int? = nil,
        endUtf16: Int? = nil
    ) {
        self.type = type
        self.input = input
        self.question = question
        self.inputVersion = inputVersion
        self.replyToMessageId = replyToMessageId
        self.usePhoto = usePhoto
        self.masteryRating = masteryRating
        self.learningReason = learningReason
        self.messageId = messageId
        self.value = value
        self.occurredAtMs = occurredAtMs
        self.originKind = originKind
        self.anchorField = anchorField
        self.surfaceText = surfaceText
        self.canonicalExpression = canonicalExpression
        self.occurrenceKind = occurrenceKind
        self.senseSummary = senseSummary
        self.contextualMeaning = contextualMeaning
        self.occurrenceId = occurrenceId
        self.itemId = itemId
        self.senseId = senseId
        self.occurrenceStatus = occurrenceStatus
        self.startUtf16 = startUtf16
        self.endUtf16 = endUtf16
    }

    package let type: CommandType
    package var input: StudyInput? = nil
    package var question: String? = nil
    package var inputVersion: Int? = nil
    package var replyToMessageId: String? = nil
    package var usePhoto: Bool? = nil
    package var masteryRating: Int? = nil
    package var learningReason: LearningReason? = nil
    package var messageId: String? = nil
    package var value: Bool? = nil
    package var occurredAtMs: Int64? = nil
    package var originKind: String? = nil
    package var anchorField: String? = nil
    package var surfaceText: String? = nil
    package var canonicalExpression: String? = nil
    package var occurrenceKind: String? = nil
    package var senseSummary: String? = nil
    package var contextualMeaning: String? = nil
    package var occurrenceId: String? = nil
    package var itemId: String? = nil
    package var senseId: String? = nil
    package var occurrenceStatus: String? = nil
    package var startUtf16: Int? = nil
    package var endUtf16: Int? = nil

    package func validate(allowAwaitingPhotoText: Bool = false) throws {
        try input?.validate(allowAwaitingPhotoText: allowAwaitingPhotoText)
        guard (question?.utf8.count ?? 0) <= 64 * 1024 else {
            throw TrailError.message("问题太长，请缩短到 64 KiB 以内。")
        }
        if type == .addOccurrence {
            guard let surf = surfaceText?.nonBlank, surf.utf8.count <= 4096 else {
                throw TrailError.message("请先选择要加入词库的单词或短语。")
            }
        }
    }
}

package struct CommandEnvelope: Encodable, Sendable {
    package init(commandId: String, originNamespace: String, eventId: String, expectedRevision: Int?, draft: CommandDraft) {
        self.commandId = commandId
        self.originNamespace = originNamespace
        self.eventId = eventId
        self.expectedRevision = expectedRevision
        self.draft = draft
    }

    package let protocolVersion = 1
    package let commandId: String
    package let originNamespace: String
    package let eventId: String
    package let expectedRevision: Int?
    package let draft: CommandDraft

    package enum CodingKeys: String, CodingKey {
        case protocolVersion, commandId, originNamespace, type, eventId, expectedRevision, payload
    }

    package enum PayloadKeys: String, CodingKey {
        case originEventId, source, mode, occurredAtMs, sourceGroupId, input, question, inputVersion
        case replyToMessageId, usePhoto, masteryRating, learningReason, messageId, value
        case originKind, anchorField, surfaceText, sourceMessageId, canonicalExpression, kind
        case senseSummary, contextualMeaning, occurrenceId, itemId, senseId, status
        case startUtf16, endUtf16
    }

    package func encode(to encoder: Encoder) throws {
        var root = encoder.container(keyedBy: CodingKeys.self)
        try root.encode(protocolVersion, forKey: .protocolVersion)
        try root.encode(commandId, forKey: .commandId)
        try root.encode(originNamespace, forKey: .originNamespace)
        try root.encode(draft.type, forKey: .type)
        try root.encode(eventId, forKey: .eventId)
        try root.encode(expectedRevision, forKey: .expectedRevision)

        if draft.type == .replaceInput, let input = draft.input {
            try root.encode(input, forKey: .payload)
            return
        }

        var payload = root.nestedContainer(keyedBy: PayloadKeys.self, forKey: .payload)
        switch draft.type {
        case .createEvent:
            try payload.encode(eventId, forKey: .originEventId)
            try payload.encode(draft.input?.contextPayload == nil ? "siri" : "photo", forKey: .source)
            try payload.encode("comprehension", forKey: .mode)
            try payload.encode(draft.occurredAtMs, forKey: .occurredAtMs)
            try payload.encode(draft.input?.contextPayload?.photoId, forKey: .sourceGroupId)
            try payload.encode(draft.input, forKey: .input)
            try payload.encodeIfPresent(draft.question, forKey: .question)
        case .ask, .regenerate:
            try payload.encode(draft.inputVersion, forKey: .inputVersion)
            try payload.encode(draft.replyToMessageId, forKey: .replyToMessageId)
            try payload.encodeIfPresent(draft.question, forKey: .question)
            try payload.encodeIfPresent(draft.usePhoto, forKey: .usePhoto)
        case .replaceInput:
            throw TrailError.message("缺少要保存的新原文。")
        case .rate:
            try payload.encode(draft.masteryRating, forKey: .masteryRating)
        case .setReason:
            try payload.encode(draft.learningReason, forKey: .learningReason)
        case .favorite:
            try payload.encode(draft.messageId, forKey: .messageId)
            try payload.encode(draft.value, forKey: .value)
        case .addOccurrence:
            try payload.encode(draft.inputVersion, forKey: .inputVersion)
            try payload.encode(draft.originKind, forKey: .originKind)
            try payload.encode(draft.anchorField, forKey: .anchorField)
            try payload.encode(draft.surfaceText, forKey: .surfaceText)
            try payload.encodeIfPresent(draft.messageId, forKey: .sourceMessageId)
            try payload.encodeIfPresent(draft.canonicalExpression, forKey: .canonicalExpression)
            try payload.encodeIfPresent(draft.occurrenceKind, forKey: .kind)
            try payload.encodeIfPresent(draft.senseSummary, forKey: .senseSummary)
            try payload.encodeIfPresent(draft.contextualMeaning, forKey: .contextualMeaning)
            try payload.encodeIfPresent(draft.itemId, forKey: .itemId)
            try payload.encodeIfPresent(draft.senseId, forKey: .senseId)
            try payload.encodeIfPresent(draft.startUtf16, forKey: .startUtf16)
            try payload.encodeIfPresent(draft.endUtf16, forKey: .endUtf16)
        case .editOccurrence:
            try payload.encode(draft.occurrenceId, forKey: .occurrenceId)
            try payload.encodeIfPresent(draft.itemId, forKey: .itemId)
            try payload.encodeIfPresent(draft.senseId, forKey: .senseId)
            try payload.encodeIfPresent(draft.contextualMeaning, forKey: .contextualMeaning)
            try payload.encode(draft.occurrenceStatus ?? "dismissed", forKey: .status)
        case .discard, .restore:
            break
        }
    }
}

package struct CommandReceipt: Codable, Sendable {
    package init(
        commandId: String,
        eventId: String,
        resultingRevision: Int,
        messageId: String?,
        inputVersion: Int?
    ) {
        self.commandId = commandId
        self.eventId = eventId
        self.resultingRevision = resultingRevision
        self.messageId = messageId
        self.inputVersion = inputVersion
    }

    package let commandId: String
    package let eventId: String
    package let resultingRevision: Int
    package let messageId: String?
    package let inputVersion: Int?
}

package struct MessageCandidate: Codable, Equatable, Sendable, Identifiable {
    package let index: Int
    package let surfaceText: String
    package let canonicalExpression: String
    package let kind: String
    package let shortGloss: String?
    package let originKind: String
    package let anchorField: String

    package var id: String { "\(index):\(canonicalExpression)" }

    package init(
        index: Int,
        surfaceText: String,
        canonicalExpression: String,
        kind: String,
        shortGloss: String? = nil,
        originKind: String,
        anchorField: String
    ) {
        self.index = index
        self.surfaceText = surfaceText
        self.canonicalExpression = canonicalExpression
        self.kind = kind
        self.shortGloss = shortGloss
        self.originKind = originKind
        self.anchorField = anchorField
    }
}

package struct StudyOccurrence: Codable, Identifiable, Equatable, Sendable {
    package let id: String
    package let inputVersion: Int
    package let itemId: String
    package let canonicalExpression: String
    package let kind: String
    package let senseId: String?
    package let senseSummary: String?
    package let sourceMessageId: String?
    package let originKind: String
    package let anchorField: String?
    package let surfaceText: String
    package let startUtf16: Int?
    package let endUtf16: Int?
    package let contextualMeaning: String?
    package let managedBy: String
    package var status: String

    package init(
        id: String,
        inputVersion: Int,
        itemId: String,
        canonicalExpression: String,
        kind: String,
        senseId: String? = nil,
        senseSummary: String? = nil,
        sourceMessageId: String? = nil,
        originKind: String,
        anchorField: String? = nil,
        surfaceText: String,
        startUtf16: Int? = nil,
        endUtf16: Int? = nil,
        contextualMeaning: String? = nil,
        managedBy: String = "user",
        status: String = "active"
    ) {
        self.id = id
        self.inputVersion = inputVersion
        self.itemId = itemId
        self.canonicalExpression = canonicalExpression
        self.kind = kind
        self.senseId = senseId
        self.senseSummary = senseSummary
        self.sourceMessageId = sourceMessageId
        self.originKind = originKind
        self.anchorField = anchorField
        self.surfaceText = surfaceText
        self.startUtf16 = startUtf16
        self.endUtf16 = endUtf16
        self.contextualMeaning = contextualMeaning
        self.managedBy = managedBy
        self.status = status
    }
}

package struct KnowledgeItemSummary: Codable, Identifiable, Equatable, Sendable {
    package let id: String
    package let languageTag: String
    package let kind: String
    package let canonicalExpression: String
    package let normalizedKey: String
    package let createdAtMs: Int64
    package let updatedAtMs: Int64
    package let relatedEventCount: Int
    package let encounterCount: Int
    package let senseCount: Int
    package let senseSummary: String?

    package init(
        id: String,
        languageTag: String = "en",
        kind: String,
        canonicalExpression: String,
        normalizedKey: String,
        createdAtMs: Int64,
        updatedAtMs: Int64,
        relatedEventCount: Int,
        encounterCount: Int,
        senseCount: Int,
        senseSummary: String? = nil
    ) {
        self.id = id
        self.languageTag = languageTag
        self.kind = kind
        self.canonicalExpression = canonicalExpression
        self.normalizedKey = normalizedKey
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
        self.relatedEventCount = relatedEventCount
        self.encounterCount = encounterCount
        self.senseCount = senseCount
        self.senseSummary = senseSummary
    }

    package var kindTitle: String {
        switch kind {
        case "word": "单词"
        case "phrase": "短语"
        case "sentence": "句型"
        case "grammar": "语法"
        case "pronunciation": "发音"
        default: kind
        }
    }
}

package struct KnowledgeSenseItem: Codable, Identifiable, Equatable, Sendable {
    package let id: String
    package let senseSummary: String
    package let createdAtMs: Int64
    package let updatedAtMs: Int64

    package init(id: String, senseSummary: String, createdAtMs: Int64, updatedAtMs: Int64) {
        self.id = id
        self.senseSummary = senseSummary
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
    }
}

package struct KnowledgeOccurrenceItem: Codable, Identifiable, Equatable, Sendable {
    package let id: String
    package let eventId: String
    package let inputVersion: Int
    package let senseId: String?
    package let senseSummary: String?
    package let sourceMessageId: String?
    package let originKind: String
    package let anchorField: String?
    package let surfaceText: String
    package let startUtf16: Int?
    package let endUtf16: Int?
    package let contextualMeaning: String?
    package let managedBy: String
    package let source: String
    package let eventStatus: String
    package let occurredAtMs: Int64?
    package let ingestKind: String
    package let selectedText: String
    package let contextText: String?

    package init(
        id: String,
        eventId: String,
        inputVersion: Int,
        senseId: String? = nil,
        senseSummary: String? = nil,
        sourceMessageId: String? = nil,
        originKind: String,
        anchorField: String? = nil,
        surfaceText: String,
        startUtf16: Int? = nil,
        endUtf16: Int? = nil,
        contextualMeaning: String? = nil,
        managedBy: String = "user",
        source: String,
        eventStatus: String = "active",
        occurredAtMs: Int64? = nil,
        ingestKind: String = "native",
        selectedText: String,
        contextText: String? = nil
    ) {
        self.id = id
        self.eventId = eventId
        self.inputVersion = inputVersion
        self.senseId = senseId
        self.senseSummary = senseSummary
        self.sourceMessageId = sourceMessageId
        self.originKind = originKind
        self.anchorField = anchorField
        self.surfaceText = surfaceText
        self.startUtf16 = startUtf16
        self.endUtf16 = endUtf16
        self.contextualMeaning = contextualMeaning
        self.managedBy = managedBy
        self.source = source
        self.eventStatus = eventStatus
        self.occurredAtMs = occurredAtMs
        self.ingestKind = ingestKind
        self.selectedText = selectedText
        self.contextText = contextText
    }

    package var sourceTitle: String {
        switch source {
        case "photo": "拍照"
        case "siri": "Siri"
        case "watch": "手表对话"
        case "looplingo": "视频"
        default: "历史记录"
        }
    }

    package var originTitle: String {
        switch originKind {
        case "source_text": "原句"
        case "assistant_suggestion": "讲解"
        default: "旧词条"
        }
    }
}

package struct KnowledgeItemDetail: Codable, Equatable, Sendable {
    package struct ItemHeader: Codable, Equatable, Sendable {
        package let id: String
        package let languageTag: String
        package let kind: String
        package let canonicalExpression: String
        package let normalizedKey: String
        package let createdAtMs: Int64
        package let updatedAtMs: Int64
        package let relatedEventCount: Int
        package let encounterCount: Int

        package init(
            id: String,
            languageTag: String = "en",
            kind: String,
            canonicalExpression: String,
            normalizedKey: String,
            createdAtMs: Int64,
            updatedAtMs: Int64,
            relatedEventCount: Int,
            encounterCount: Int
        ) {
            self.id = id
            self.languageTag = languageTag
            self.kind = kind
            self.canonicalExpression = canonicalExpression
            self.normalizedKey = normalizedKey
            self.createdAtMs = createdAtMs
            self.updatedAtMs = updatedAtMs
            self.relatedEventCount = relatedEventCount
            self.encounterCount = encounterCount
        }

        package var kindTitle: String {
            switch kind {
            case "word": "单词"
            case "phrase": "短语"
            case "sentence": "句型"
            case "grammar": "语法"
            case "pronunciation": "发音"
            default: kind
            }
        }
    }

    package let item: ItemHeader
    package let senses: [KnowledgeSenseItem]
    package let occurrences: [KnowledgeOccurrenceItem]

    package init(item: ItemHeader, senses: [KnowledgeSenseItem], occurrences: [KnowledgeOccurrenceItem]) {
        self.item = item
        self.senses = senses
        self.occurrences = occurrences
    }
}

package struct EventSnapshot: Codable, Sendable {
    package struct Event: Codable, Sendable {
        package let id: String
        package let revision: Int
        package let status: String
        package let masteryRating: Int
        package let learningReason: LearningReason?
        package let source: String?
        package let mode: StudyMode?

        package init(
            id: String,
            revision: Int,
            status: String,
            masteryRating: Int,
            learningReason: LearningReason? = nil,
            source: String? = nil,
            mode: StudyMode? = nil
        ) {
            self.id = id
            self.revision = revision
            self.status = status
            self.masteryRating = masteryRating
            self.learningReason = learningReason
            self.source = source
            self.mode = mode
        }
    }

    package struct Input: Codable, Sendable {
        package let version: Int
        package let selectedText: String
        package let contextText: String?
        package var sourceTitle: String? = nil

        package init(
            version: Int,
            selectedText: String,
            contextText: String?,
            sourceTitle: String? = nil
        ) {
            self.version = version
            self.selectedText = selectedText
            self.contextText = contextText
            self.sourceTitle = sourceTitle
        }
    }

    package let event: Event
    package let inputs: [Input]
    package var messages: [StudyMessage]
    package var occurrences: [StudyOccurrence]
    package var currentInput: Input? { inputs.max { $0.version < $1.version } }

    package init(
        event: Event,
        inputs: [Input],
        messages: [StudyMessage],
        occurrences: [StudyOccurrence] = []
    ) {
        self.event = event
        self.inputs = inputs
        self.messages = messages
        self.occurrences = occurrences
    }

    private enum CodingKeys: String, CodingKey {
        case event, inputs, messages, occurrences
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        event = try container.decode(Event.self, forKey: .event)
        inputs = try container.decode([Input].self, forKey: .inputs)
        messages = try container.decode([StudyMessage].self, forKey: .messages)
        occurrences = try container.decodeIfPresent([StudyOccurrence].self, forKey: .occurrences) ?? []
    }
}

package struct StudyMessage: Codable, Identifiable, Sendable {
    package let id: String
    package let inputVersion: Int
    package let messageIndex: Int
    package let role: String
    package var generationInputKind: String? = nil
    package var generationStatus: String
    package var contentRevision: Int
    package var contentMarkdown: String
    package let favoritedAtMs: Int64?
    package let errorCode: String?
    package var candidates: [MessageCandidate]

    package init(
        id: String,
        inputVersion: Int,
        messageIndex: Int,
        role: String,
        generationInputKind: String? = nil,
        generationStatus: String,
        contentRevision: Int,
        contentMarkdown: String,
        favoritedAtMs: Int64? = nil,
        errorCode: String? = nil,
        candidates: [MessageCandidate] = []
    ) {
        self.id = id
        self.inputVersion = inputVersion
        self.messageIndex = messageIndex
        self.role = role
        self.generationInputKind = generationInputKind
        self.generationStatus = generationStatus
        self.contentRevision = contentRevision
        self.contentMarkdown = contentMarkdown
        self.favoritedAtMs = favoritedAtMs
        self.errorCode = errorCode
        self.candidates = candidates
    }

    private enum CodingKeys: String, CodingKey {
        case id, inputVersion, messageIndex, role, generationInputKind, generationStatus
        case contentRevision, contentMarkdown, favoritedAtMs, errorCode, candidates
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        inputVersion = try container.decode(Int.self, forKey: .inputVersion)
        messageIndex = try container.decode(Int.self, forKey: .messageIndex)
        role = try container.decode(String.self, forKey: .role)
        generationInputKind = try container.decodeIfPresent(String.self, forKey: .generationInputKind)
        generationStatus = try container.decode(String.self, forKey: .generationStatus)
        contentRevision = try container.decode(Int.self, forKey: .contentRevision)
        contentMarkdown = try container.decode(String.self, forKey: .contentMarkdown)
        favoritedAtMs = try container.decodeIfPresent(Int64.self, forKey: .favoritedAtMs)
        errorCode = try container.decodeIfPresent(String.self, forKey: .errorCode)
        candidates = try container.decodeIfPresent([MessageCandidate].self, forKey: .candidates) ?? []
    }

    package var isRunning: Bool { generationStatus == "pending" || generationStatus == "streaming" }
    package var canFavorite: Bool { role == "assistant" && ["completed", "imported"].contains(generationStatus) }
}

package struct MessageCheckpoint: Decodable, Sendable {
    package let messageId: String
    package let contentRevision: Int
    package let generationStatus: String
    package let contentMarkdown: String

    package init(
        messageId: String,
        contentRevision: Int,
        generationStatus: String,
        contentMarkdown: String
    ) {
        self.messageId = messageId
        self.contentRevision = contentRevision
        self.generationStatus = generationStatus
        self.contentMarkdown = contentMarkdown
    }
}

package struct LocalStudy: Identifiable, Sendable {
    package init(
        id: String,
        input: StudyInput,
        question: String?,
        createdAtMs: Int64,
        revision: Int?,
        snapshot: EventSnapshot?,
        source: String? = nil,
        mode: StudyMode? = nil
    ) {
        self.id = id
        self.input = input
        self.question = question
        self.createdAtMs = createdAtMs
        self.revision = revision
        self.snapshot = snapshot
        self.source = source
        self.mode = mode
    }

    package let id: String
    package let input: StudyInput
    package let question: String?
    package let createdAtMs: Int64
    package var revision: Int?
    package var snapshot: EventSnapshot?
    package var source: String?
    package var mode: StudyMode?
    package var commands: [QueuedCommand] = []

    package var resolvedSource: String {
        if let s = snapshot?.event.source ?? source {
            return s
        }
        return input.contextPayload == nil ? "siri" : "photo"
    }

    package var resolvedMode: StudyMode {
        snapshot?.event.mode ?? mode ?? .comprehension
    }

    package var displayText: String {
        latestInput.selectedText.nonBlank ?? question?.nonBlank ?? "照片提问"
    }

    package var isDiscarded: Bool {
        if let command = commands.last(where: { [.discard, .restore].contains($0.draft.type) }) {
            return command.draft.type == .discard
        }
        return snapshot?.event.status == "discarded"
    }

    package var rating: Int {
        commands.last(where: { $0.draft.type == .rate })?.draft.masteryRating
            ?? snapshot?.event.masteryRating ?? 0
    }

    package var reason: LearningReason? {
        if let command = commands.last(where: { $0.draft.type == .setReason }) {
            return command.draft.learningReason
        }
        return snapshot?.event.learningReason
    }

    package var latestInput: StudyInput {
        if let replacement = commands.last(where: { $0.draft.type == .replaceInput })?.draft.input {
            return replacement
        }
        var value = input
        if let remote = snapshot?.currentInput {
            value.selectedText = remote.selectedText
            value.contextText = remote.contextText
            if let remoteTitle = remote.sourceTitle {
                value.sourceTitle = remoteTitle
            }
        }
        return value
    }

    package func favorited(_ message: StudyMessage) -> Bool {
        commands.last(where: { $0.draft.type == .favorite && $0.draft.messageId == message.id })?
            .draft.value ?? (message.favoritedAtMs != nil)
    }

    package var currentInputVersion: Int {
        snapshot?.currentInput?.version ?? 1
    }

    package var activeOccurrences: [StudyOccurrence] {
        let ver = currentInputVersion
        let dismissedIDs = Set(
            commands.compactMap { cmd -> String? in
                guard cmd.draft.type == .editOccurrence,
                      (cmd.draft.occurrenceStatus ?? "dismissed") == "dismissed",
                      !["cancelled", "needs_attention"].contains(cmd.state) else {
                    return nil
                }
                return cmd.draft.occurrenceId
            }
        )
        var list = (snapshot?.occurrences ?? []).filter {
            $0.inputVersion == ver && $0.status == "active" && !dismissedIDs.contains($0.id)
        }
        for cmd in commands where cmd.draft.type == .addOccurrence
            && !["cancelled", "needs_attention"].contains(cmd.state)
            && (cmd.draft.inputVersion ?? ver) == ver {
            let surf = cmd.draft.surfaceText?.trimmed ?? ""
            let canon = cmd.draft.canonicalExpression?.trimmed ?? surf
            guard !canon.isEmpty else { continue }
            let canonKey = canon.normalizedLookupKey
            let surfKey = surf.normalizedLookupKey
            let alreadyExists = list.contains {
                $0.canonicalExpression.normalizedLookupKey == canonKey
                    || (!surfKey.isEmpty && $0.surfaceText.normalizedLookupKey == surfKey)
            }
            if !alreadyExists {
                list.append(StudyOccurrence(
                    id: "pending:" + cmd.id,
                    inputVersion: cmd.draft.inputVersion ?? ver,
                    itemId: cmd.draft.itemId ?? "",
                    canonicalExpression: canon,
                    kind: cmd.draft.occurrenceKind ?? "phrase",
                    senseId: cmd.draft.senseId,
                    senseSummary: cmd.draft.senseSummary,
                    sourceMessageId: cmd.draft.messageId,
                    originKind: cmd.draft.originKind ?? "source_text",
                    anchorField: cmd.draft.anchorField,
                    surfaceText: surf,
                    startUtf16: cmd.draft.startUtf16,
                    endUtf16: cmd.draft.endUtf16,
                    contextualMeaning: cmd.draft.contextualMeaning ?? cmd.draft.senseSummary,
                    managedBy: "user",
                    status: "active"
                ))
            }
        }
        return list
    }

    package func matchingActiveOccurrence(for candidate: MessageCandidate) -> StudyOccurrence? {
        let ck = candidate.canonicalExpression.normalizedLookupKey
        let sk = candidate.surfaceText.normalizedLookupKey
        return activeOccurrences.first {
            $0.canonicalExpression.normalizedLookupKey == ck
                || (!sk.isEmpty && $0.surfaceText.normalizedLookupKey == sk)
                || (!sk.isEmpty && $0.canonicalExpression.normalizedLookupKey == sk)
        }
    }
}

package struct QueuedCommand: Identifiable, Sendable {
    package init(id: String, eventId: String, sequence: Int, draft: CommandDraft, initialRevision: Int?, body: Data?, state: String, attempt: Int, nextAttemptAtMs: Int64, lastError: String?, errorCode: String?) {
        self.id = id
        self.eventId = eventId
        self.sequence = sequence
        self.draft = draft
        self.initialRevision = initialRevision
        self.body = body
        self.state = state
        self.attempt = attempt
        self.nextAttemptAtMs = nextAttemptAtMs
        self.lastError = lastError
        self.errorCode = errorCode
    }

    package let id: String
    package let eventId: String
    package let sequence: Int
    package let draft: CommandDraft
    package let initialRevision: Int?
    package var body: Data?
    package var state: String
    package var attempt: Int
    package var nextAttemptAtMs: Int64
    package var lastError: String?
    package var errorCode: String?
}

package enum TrailError: LocalizedError, Sendable {
    case message(String)

    package var errorDescription: String? {
        switch self {
        case .message(let text): text
        }
    }
}

package func newID() -> String { UUID().uuidString.lowercased() }
package func nowInMilliseconds() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

extension String {
    package var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    package var nonBlank: String? { trimmed.isEmpty ? nil : trimmed }
    package var normalizedLookupKey: String {
        precomposedStringWithCanonicalMapping
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }
    package var containsASCIILetter: Bool {
        unicodeScalars.contains { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }
    }
    package var containsCJKCharacters: Bool {
        unicodeScalars.contains { s in
            (0x4E00...0x9FFF).contains(s.value)
                || (0x3400...0x4DBF).contains(s.value)
                || (0x3040...0x30FF).contains(s.value)
                || (0xAC00...0xD7AF).contains(s.value)
        }
    }
}
