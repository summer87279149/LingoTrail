import AppIntents
import CoreTransferable
import Foundation
import TrailData
import TrailDomain

public enum SiriStudy {
    public struct Answer: Sendable {
        public let eventID: String
        public let messageID: String?
        public let text: String?
        public let saved: Bool
        public let failed: Bool

        public init(eventID: String, messageID: String?, text: String?, saved: Bool, failed: Bool) {
            self.eventID = eventID
            self.messageID = messageID
            self.text = text
            self.saved = saved
            self.failed = failed
        }
    }

    public static func ask(
        original: String?,
        context: String?,
        sourceTitle: String? = nil,
        question: String?
    ) async throws -> Answer {
        let (event, command) = try await LiveStudyClient.askSiri(
            original: original,
            context: context,
            sourceTitle: sourceTitle,
            question: question
        )
        return await waitForAnswer(event: event, command: command)
    }

    public static func followUp(event: String, message: String, question: String) async throws -> Answer {
        let command = try await LiveStudyClient.followUp(event: event, message: message, question: question)
        return await waitForAnswer(event: event, command: command)
    }

    public static func read(event: String, message: String) async throws -> Answer {
        guard UUID(uuidString: event) != nil, UUID(uuidString: message) != nil,
              let result = try await LiveStudyClient.readSiriAnswer(event: event, message: message) else {
            throw TrailError.message("找不到这条回答。")
        }
        return Answer(
            eventID: event,
            messageID: message,
            text: result.generationStatus == "completed" ? result.contentMarkdown : nil,
            saved: true,
            failed: !result.isRunning && result.generationStatus != "completed"
        )
    }

    public static func spokenSummary(from markdown: String, maxCharacters: Int = 360) -> String {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "" }

        let allLines = normalized.components(separatedBy: "\n")
        var leadLines: [String] = []
        for line in allLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isHorizontalRule(trimmed), !leadLines.joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                break
            }
            leadLines.append(line)
        }

        let cleanedLead = cleanMarkdownLines(leadLines)
        let candidate = cleanedLead.isEmpty ? cleanMarkdownLines(allLines) : cleanedLead
        guard candidate.count > maxCharacters else { return candidate }

        let prefix = String(candidate.prefix(maxCharacters))
        let boundaryPunctuation: Set<Character> = ["。", "！", "？", "\n"]
        if let lastIdx = prefix.lastIndex(where: { boundaryPunctuation.contains($0) }),
           prefix.distance(from: prefix.startIndex, to: lastIdx) >= min(60, maxCharacters / 3) {
            return String(prefix[...lastIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let dotRange = prefix.range(of: ". ", options: .backwards),
           prefix.distance(from: prefix.startIndex, to: dotRange.lowerBound) >= min(60, maxCharacters / 3) {
            return String(prefix[...dotRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        let nonSpace = trimmed.filter { !$0.isWhitespace }
        guard nonSpace.count >= 3, let ch = nonSpace.first, ["-", "*", "_"].contains(ch) else { return false }
        return nonSpace.allSatisfy { $0 == ch }
    }

    private static func cleanMarkdownLines(_ lines: [String]) -> String {
        var cleaned: [String] = []
        for raw in lines {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || isHorizontalRule(line) || line.hasPrefix("```") { continue }
            while line.first == "#" || line.first == ">" {
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespaces)
            }
            for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
                line = String(line.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            line = line
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty {
                cleaned.append(line)
            }
        }
        return cleaned.joined(separator: " ")
    }

    private static func waitForAnswer(event: String, command: String) async -> Answer {
        let waiting = Answer(eventID: event, messageID: nil, text: nil, saved: false, failed: false)
        let progress = AnswerProgress(waiting)
        return await withTaskGroup(of: Answer.self) { group in
            group.addTask {
                do {
                    let client = LiveStudyClient.client
                    if try await client.connection() == nil { _ = try await client.connect() }
                    try await client.flush(true)
                    if let message = try await LiveStudyClient.streamSiriAnswer(
                        event: event,
                        command: command,
                        onUpdate: { msg in
                            await progress.update(Answer(
                                eventID: event,
                                messageID: msg.id,
                                text: msg.generationStatus == "completed" ? msg.contentMarkdown : nil,
                                saved: true,
                                failed: !msg.isRunning && msg.generationStatus != "completed"
                            ))
                        }
                    ) {
                        let finalAnswer = Answer(
                            eventID: event,
                            messageID: message.id,
                            text: message.generationStatus == "completed" ? message.contentMarkdown : nil,
                            saved: true,
                            failed: !message.isRunning && message.generationStatus != "completed"
                        )
                        await progress.update(finalAnswer)
                        return finalAnswer
                    }
                } catch {}
                return await progress.latest
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(26))
                return await progress.latest
            }
            let result = await group.next() ?? waiting
            group.cancelAll()
            return result
        }
    }

    // Keep the Mac's receipt even when generation takes longer than Siri's wait.
    private actor AnswerProgress {
        private(set) var latest: Answer

        init(_ answer: Answer) { latest = answer }

        func update(_ answer: Answer) { latest = answer }
    }
}

@available(iOS 27.3, macOS 27.3, *)
public struct SiriStudyTarget: AppEntity, Transferable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "LingoTrail English"
    public static let defaultQuery = Query()

    public static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.selectedText)
    }

    public let id: String

    @Property(title: "Selected English", description: "The English phrase, sentence, or webpage excerpt stored or selected in LingoTrail.")
    public var selectedText: String

    @Property(title: "Surrounding Context", description: "Adjacent sentences or paragraph context around the English text.")
    public var contextText: String?

    @Property(title: "Source Title", description: "Title of the webpage, book, or source where this English appeared.")
    public var sourceTitle: String?

    @Property(title: "Question", description: "The user's saved or typed English learning question for this target, if any.")
    public var question: String?

    @Property(title: "Source Kind", description: "Whether this target is an active photo selection or a saved study record.")
    public var sourceKind: String

    public var displayRepresentation: DisplayRepresentation {
        let text = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackQuestion = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawTitle = !text.isEmpty ? text : fallbackQuestion
        let title = rawTitle.isEmpty
            ? (id.hasPrefix("selection:") ? "Selected English" : "English study record")
            : String(rawTitle.prefix(120))
        let subtitle: LocalizedStringResource = id.hasPrefix("selection:")
            ? "Selected English in LingoTrail"
            : "Saved English study record"
        return DisplayRepresentation(title: "\(title)", subtitle: subtitle)
    }

    public struct Query: EntityStringQuery, EnumerableEntityQuery {
        public init() {}

        public func entities(for identifiers: [String]) async throws -> [SiriStudyTarget] {
            await TrailRootView.siriTargets(identifiers)
        }

        public func entities(matching string: String) async throws -> [SiriStudyTarget] {
            await TrailRootView.siriMatchingTargets(string)
        }

        public func suggestedEntities() async throws -> [SiriStudyTarget] {
            await TrailRootView.siriSuggestedTargets()
        }

        public func allEntities() async throws -> [SiriStudyTarget] {
            await TrailRootView.siriAllTargets()
        }
    }

    public init(
        id: String,
        selectedText: String,
        contextText: String? = nil,
        sourceTitle: String? = nil,
        question: String? = nil,
        sourceKind: String = "record"
    ) {
        self.id = id
        self.selectedText = selectedText
        self.contextText = contextText
        self.sourceTitle = sourceTitle
        self.question = question
        self.sourceKind = sourceKind
    }
}
