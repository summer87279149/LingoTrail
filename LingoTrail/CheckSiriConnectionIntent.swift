import AppIntents

@available(iOS 27.3, *)
@AppIntent(.tool)
struct CheckSiriConnectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Check LingoTrail Siri Connection"
    static let description = IntentDescription("Checks that Siri can call the LingoTrail app. Returns a confirmation without sending a question to the Mac.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        .result(value: "LingoTrail is connected to Siri.",
                dialog: "LingoTrail is connected to Siri.")
    }
}
