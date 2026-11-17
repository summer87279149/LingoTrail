import AppIntents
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
    }

    public static func ask(original: String?, context: String?, question: String?) async throws -> Answer {
        let (event, command) = try await LiveStudyClient.askSiri(original: original, context: context, question: question)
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
        return Answer(eventID: event, messageID: message, text: result.generationStatus == "completed" ? result.contentMarkdown : nil,
                      saved: true, failed: !result.isRunning && result.generationStatus != "completed")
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
                    while !Task.isCancelled {
                        if let message = try await LiveStudyClient.siriAnswer(event: event, command: command) {
                            let answer = Answer(eventID: event, messageID: message.id,
                                text: message.generationStatus == "completed" ? message.contentMarkdown : nil,
                                saved: true, failed: !message.isRunning && message.generationStatus != "completed")
                            await progress.update(answer)
                            if !message.isRunning { return answer }
                        }
                        try await Task.sleep(for: .milliseconds(500))
                    }
                } catch {}
                return await progress.latest
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(20))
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

public struct SiriStudyTarget: AppEntity {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "LingoTrail English"
    public static let defaultQuery = Query()

    public let id: String

    public var displayRepresentation: DisplayRepresentation {
        id.hasPrefix("selection:") ? "Selected English" : "English study record"
    }

    public struct Query: EntityQuery {
        public init() {}

        public func entities(for identifiers: [String]) async throws -> [SiriStudyTarget] {
            await TrailRootView.siriTargets(identifiers)
        }
    }

    init(id: String) { self.id = id }
}
