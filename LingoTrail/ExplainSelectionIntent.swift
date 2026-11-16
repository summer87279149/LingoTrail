import AppIntents
import TrailFeatures

struct ExplainSelectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Explain Selected English"
    static let description = IntentDescription("Ask about the English you selected in a LingoTrail photo.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Question")
    var question: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await TrailRootView.askAboutSelection(question: question)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

struct LingoTrailShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ExplainSelectionIntent(),
            phrases: [
                "Explain this sentence in \(.applicationName)",
                "Ask \(.applicationName) about this English"
            ],
            shortTitle: "Explain Selected English",
            systemImageName: "text.viewfinder"
        )
    }
}
