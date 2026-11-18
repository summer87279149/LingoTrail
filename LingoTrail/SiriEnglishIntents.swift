import AppIntents
import Foundation
import SwiftUI
import TrailFeatures

@available(iOS 27.3, *)
@AppIntent(.tool)
struct ExplainEnglishWithSiriIntent: AppIntent {
    static let title: LocalizedStringResource = "Explain English with LingoTrail"
    static let description = IntentDescription("Teaches and explains English from the webpage or screen currently being browsed, selected text, or a spoken English question, and saves the study note to the Mac English library.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "LingoTrail selection", description: "The active selection or study record inside LingoTrail when the user is viewing LingoTrail.")
    var selection: SiriStudyTarget?

    @Parameter(title: "English text", description: "English text to teach or explain, including English visible on the current webpage or screen, selected text, or words spoken by the user.")
    var original: String?

    @Parameter(title: "Page or source title", description: "Title of the webpage, article, or app screen currently being browsed, if available.")
    var pageTitle: String?

    @Parameter(title: "Surrounding Context", description: "Surrounding paragraphs or page context that help clarify tone and meaning.")
    var context: String?

    @Parameter(title: "Learning question", description: "The user's specific English learning request or question, such as explaining key phrases on this page.")
    var question: String?

    @Parameter(title: "Standalone question", description: "True when the user asks a self-contained English question that does not need source text, such as how to say a Chinese idea in English or a grammar rule.")
    var standaloneQuestion: Bool?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let result: SiriStudy.Answer
        if let selection {
            guard let selected = try await TrailRootView.askAboutSiriSelection(selection, question: question) else {
                return SiriResult.clarify()
            }
            result = selected
        } else {
            let trimmedOriginal = original?.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedContext = context?.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedQuestion = question?.trimmingCharacters(in: .whitespacesAndNewlines)

            if let text = trimmedOriginal, !text.isEmpty {
                result = try await SiriStudy.ask(
                    original: text,
                    context: trimmedContext,
                    sourceTitle: pageTitle,
                    question: trimmedQuestion
                )
            } else if let fallbackText = trimmedContext, !fallbackText.isEmpty {
                result = try await SiriStudy.ask(
                    original: fallbackText,
                    context: nil,
                    sourceTitle: pageTitle,
                    question: trimmedQuestion
                )
            } else if let q = trimmedQuestion, !q.isEmpty,
                      standaloneQuestion == true || (standaloneQuestion != false && !Self.requiresMissingScreenText(q)) {
                result = try await SiriStudy.ask(
                    original: nil,
                    context: nil,
                    sourceTitle: pageTitle,
                    question: q
                )
            } else {
                return SiriResult.clarify()
            }
        }
        return SiriResult.response(result)
    }

    static func requiresMissingScreenText(_ question: String) -> Bool {
        let lower = question.lowercased()
        let hasASCIIWords = lower.range(of: #"[a-z]{3,}"#, options: .regularExpression) != nil
        let cjkDeictics = ["这页", "这个页面", "当前页面", "当前网页", "这篇", "这段", "这句话", "这句英文", "屏幕", "上面这"]
        if !hasASCIIWords && cjkDeictics.contains(where: { lower.contains($0) }) {
            return true
        }
        let enDeictics = ["this page", "current page", "this webpage", "this article", "this sentence", "this paragraph", "on screen", "on my screen", "selected text"]
        if enDeictics.contains(where: { lower.contains($0) }) {
            // Check whether the user only said e.g. "explain this page" without quoting other text
            var stripped = lower
            for phrase in enDeictics {
                stripped = stripped.replacingOccurrences(of: phrase, with: " ")
            }
            for filler in ["explain", "teach", "translate", "analyze", "lingotrail", "lingo", "trail", "english", "on", "in", "of", "the", "me", "please", "use", "with", "about", "what", "does", "mean"] {
                stripped = stripped.replacingOccurrences(of: filler, with: " ")
            }
            if stripped.range(of: #"[a-z]{3,}"#, options: .regularExpression) == nil {
                return true
            }
        }
        return false
    }
}

@available(iOS 27.3, *)
@AppIntent(.tool)
struct FollowUpEnglishWithSiriIntent: AppIntent {
    static let title: LocalizedStringResource = "Follow Up on a LingoTrail Answer"
    static let description = IntentDescription("Asks a follow-up English question on the same LingoTrail study record using the Record ID and Answer ID from an earlier result.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Record ID", description: "The exact Record ID returned by the earlier LingoTrail tool.")
    var recordID: String
    @Parameter(title: "Answer ID", description: "The exact completed Answer ID returned by the earlier LingoTrail tool.")
    var answerID: String
    @Parameter(title: "Follow-up question", description: "The user's follow-up question about that English explanation.")
    var question: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        SiriResult.response(try await SiriStudy.followUp(event: recordID, message: answerID, question: question))
    }
}

@available(iOS 27.3, *)
@AppIntent(.tool)
struct ReadLingoTrailAnswerIntent: AppIntent {
    static let title: LocalizedStringResource = "Read a LingoTrail Answer"
    static let description = IntentDescription("Reads an existing LingoTrail English answer from the Mac without generating it again. Requires the exact Record ID and Answer ID.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Record ID", description: "The exact Record ID returned by LingoTrail.")
    var recordID: String
    @Parameter(title: "Answer ID", description: "The exact Answer ID returned by LingoTrail.")
    var answerID: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        SiriResult.response(try await SiriStudy.read(event: recordID, message: answerID))
    }
}

struct OpenSiriStudyIntent: AppIntent {
    static let title: LocalizedStringResource = "Open LingoTrail Study"
    static let description = IntentDescription("Opens the saved English study record in LingoTrail.")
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
        let dialog: IntentDialog
        if let fullText = answer.text {
            let spoken = SiriStudy.spokenSummary(from: fullText)
            dialog = IntentDialog(stringLiteral: spoken.isEmpty ? String(fullText.prefix(280)) : spoken)
        } else if answer.failed {
            dialog = "Mac couldn't complete the answer. Open LingoTrail for details."
        } else if answer.saved {
            dialog = "LingoTrail saved your question on the Mac. The answer is still being prepared."
        } else {
            dialog = "LingoTrail kept your question on this iPhone. It hasn't confirmed delivery to the Mac yet."
        }
        let value = [
            "Record ID: " + answer.eventID,
            answer.messageID.map { "Answer ID: " + $0 },
            "Saved to the Mac: " + (answer.saved ? "yes" : "not confirmed"),
            answer.text
        ].compactMap { $0 }.joined(separator: "\n")
        return .result(value: value, dialog: dialog) {
            VStack(alignment: .leading, spacing: 10) {
                if let text = answer.text {
                    let preview = SiriStudy.spokenSummary(from: text, maxCharacters: 260)
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.subheadline)
                            .lineLimit(6)
                    }
                }
                Button(intent: OpenSiriStudyIntent(recordID: answer.eventID)) {
                    Label("Open study", systemImage: "book.pages")
                }
            }
            .padding(.vertical, 4)
        }
    }

    static func clarify() -> Output {
        .result(
            value: "No English text was passed in 'original'. If English text is visible on the user's current webpage or screen, call ExplainEnglishWithSiriIntent again with that visible English text in 'original'; otherwise ask the user to select or read the English text.",
            dialog: "Please select or read the English sentence on the page you want LingoTrail to explain."
        ) {
            EmptyView()
        }
    }
}
