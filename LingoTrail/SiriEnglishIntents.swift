import AppIntents
import Foundation
import SwiftUI
import TrailFeatures

@available(iOS 27.3, *)
@AppIntent(.tool)
struct ExplainEnglishWithSiriIntent: AppIntent {
    static let title: LocalizedStringResource = "Explain English with LingoTrail"
    static let description = IntentDescription("Explains supplied English or the selected LingoTrail text, and saves the question and answer in the English library.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "LingoTrail selection", description: "The English selection on screen in LingoTrail, when the user refers to it.")
    var selection: SiriStudyTarget?

    @Parameter(title: "Original text", description: "Exact words the user said or shared from another app. Only pass words actually provided.")
    var original: String?

    @Parameter(title: "Surrounding text", description: "Relevant text actually supplied around the original.")
    var context: String?

    @Parameter(title: "Question", description: "The user's specific English learning question.")
    var question: String?

    @Parameter(title: "Question stands on its own", description: "Use true only for a complete English learning question that does not depend on omitted text, such as asking for examples of the past perfect.")
    var standaloneQuestion: Bool?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let result: SiriStudy.Answer
        if let selection {
            guard let selected = try await TrailRootView.askAboutSiriSelection(selection, question: question) else {
                return SiriResult.clarify()
            }
            result = selected
        } else {
            let text = original?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let text, !text.isEmpty {
                result = try await SiriStudy.ask(original: text, context: context, question: question)
            } else if standaloneQuestion == true,
                      let question, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result = try await SiriStudy.ask(original: nil, context: nil, question: question)
            } else {
                return SiriResult.clarify()
            }
        }
        return SiriResult.response(result)
    }
}

@available(iOS 27.3, *)
@AppIntent(.tool)
struct FollowUpEnglishWithSiriIntent: AppIntent {
    static let title: LocalizedStringResource = "Follow Up on a LingoTrail Answer"
    static let description = IntentDescription("Adds an English question to the same study record. Use the record and answer IDs from the earlier result.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Record ID", description: "The exact record ID returned by the earlier LingoTrail tool.")
    var recordID: String
    @Parameter(title: "Answer ID", description: "The exact completed answer ID returned by the earlier LingoTrail tool.")
    var answerID: String
    @Parameter(title: "Question", description: "The new question about that answer.")
    var question: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        SiriResult.response(try await SiriStudy.followUp(event: recordID, message: answerID, question: question))
    }
}

@available(iOS 27.3, *)
@AppIntent(.tool)
struct ReadLingoTrailAnswerIntent: AppIntent {
    static let title: LocalizedStringResource = "Read a LingoTrail Answer"
    static let description = IntentDescription("Reads an existing English answer without generating it again. Requires the exact record and answer IDs.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Record ID", description: "The exact record ID returned by LingoTrail.")
    var recordID: String
    @Parameter(title: "Answer ID", description: "The exact answer ID returned by LingoTrail.")
    var answerID: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        SiriResult.response(try await SiriStudy.read(event: recordID, message: answerID))
    }
}

struct OpenSiriStudyIntent: AppIntent {
    static let title: LocalizedStringResource = "Open LingoTrail Study"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Record ID") var recordID: String

    init() {}
    init(recordID: String) { self.recordID = recordID }

    @MainActor
    func perform() async throws -> some IntentResult {
        TrailRootView.openSiriStudy(recordID)
        return .result()
    }
}

private enum SiriResult {
    typealias Output = IntentResultContainer<String, Never, _SnippetViewContainer, IntentDialog>

    static func response(_ answer: SiriStudy.Answer) -> Output {
        let summary = answer.text.map { String($0.prefix(360)) }
            ?? (answer.failed ? "Mac couldn't complete the answer. Open LingoTrail for details."
                             : answer.saved ? "LingoTrail saved your question on the Mac. The answer is still being prepared."
                             : "LingoTrail kept your question on this iPhone. It hasn't confirmed delivery to the Mac yet.")
        let value = [
            "Record ID: " + answer.eventID,
            answer.messageID.map { "Answer ID: " + $0 },
            "Saved to the Mac: " + (answer.saved ? "yes" : "not confirmed"),
            answer.text
        ].compactMap { $0 }.joined(separator: "\n")
        return .result(value: value, dialog: IntentDialog(stringLiteral: summary)) {
            Button(intent: OpenSiriStudyIntent(recordID: answer.eventID)) { Text("Open study") }
        }
    }

    static func clarify() -> Output {
        .result(value: "Original text needed.", dialog: "Which English phrase or sentence do you want me to explain?") {
            EmptyView()
        }
    }
}
