import ComposableArchitecture
import Foundation
import Testing
@testable import TrailData
@testable import TrailDomain
@testable import TrailFeatures

@Suite("iPhone Remote Model Backend Settings")
struct ModelSettingsTests {

    private static var sampleOptions: [RemoteModelOption] {
        [
            RemoteModelOption(
                alias: "chatgpt-web",
                vendor: "chatgpt-web",
                displayName: "ChatGPT 网络代理",
                model: "ChatGPT 网页版",
                images: true
            ),
            RemoteModelOption(
                alias: "deepseek-siri",
                vendor: "deepseek",
                displayName: "DeepSeek · deepseek-v4-pro",
                model: "deepseek-v4-pro",
                images: false,
                reasoningEffort: "minimal"
            ),
            RemoteModelOption(
                alias: "gemini-pro",
                vendor: "gemini",
                displayName: "Gemini · gemini-2.5-pro",
                model: "gemini-2.5-pro",
                images: true
            )
        ]
    }

    @Test("APIJSON decodes snake_case wire payload and builds plain-Chinese capability descriptions")
    func wireDecodingAndCapabilityLabels() throws {
        let raw = """
        {
          "english": "deepseek-siri",
          "siri": "deepseek-siri",
          "siri_follows_english": false,
          "options": [
            {
              "alias": "chatgpt-web",
              "vendor": "chatgpt-web",
              "display_name": "ChatGPT 网络代理",
              "model": "ChatGPT 网页版",
              "images": true
            },
            {
              "alias": "deepseek-siri",
              "vendor": "deepseek",
              "display_name": "DeepSeek · deepseek-v4-pro",
              "model": "deepseek-v4-pro",
              "images": false,
              "reasoning_effort": "minimal"
            }
          ]
        }
        """.data(using: .utf8)!

        let decoded = try APIJSON.decode(RemoteModelSettings.self, from: raw)
        #expect(decoded.english == "deepseek-siri")
        #expect(decoded.toolbarBadgeTitle == "DeepSeek")
        #expect(decoded.hasGeminiOption == false)
        #expect(decoded.options[0].capabilitySummary.contains("支持直接看照片"))
        #expect(decoded.options[1].capabilitySummary.contains("拍照时由 Mac 先认出英文"))
        #expect(decoded.options[1].capabilitySummary.contains("极简思考"))
    }

    @MainActor
    @Test("LibraryFeature and SettingsFeature switch routine backend between ChatGPT, DeepSeek, and Gemini while keeping Siri independent")
    func switchRoutineAndSiriBackendsFromSettingsSheet() async throws {
        let currentState = LockIsolated(
            RemoteModelSettings(
                english: "chatgpt-web",
                siri: "deepseek-siri",
                siriFollowsEnglish: false,
                options: Self.sampleOptions
            )
        )
        let updatesSent = LockIsolated<[RemoteModelSettingsUpdate]>([])

        let store = Store(initialState: LibraryFeature.State()) {
            LibraryFeature()
        } withDependencies: {
            $0.continuousClock = ImmediateClock()
            $0.study = StudyClient(
                list: { [] },
                submit: { _, _, _ in "" },
                enqueue: { _, _, _ in },
                supplyOriginal: { _, _ in },
                flush: { _ in },
                refresh: { _ in },
                observe: { _, _ in },
                resolveConflict: { _, _, _, _ in },
                cancelRejected: { _ in },
                connection: { MacConnection(address: "http://macmini.sgponte:8792") },
                connect: { MacConnection(address: "http://macmini.sgponte:8792") },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: { [] },
                watchTranscript: { _ in fatalError() },
                selectWatchTranscript: { _ in "" },
                cachedModelSettings: { currentState.value },
                modelSettings: { currentState.value },
                updateModelSettings: { req in
                    updatesSent.withValue { $0.append(req) }
                    return currentState.withValue { state in
                        let nextEnglish = req.english ?? state.english
                        let nextFollows: Bool
                        let nextSiri: String
                        if let s = req.siri {
                            if s.isEmpty {
                                nextFollows = true
                                nextSiri = nextEnglish
                            } else {
                                nextFollows = false
                                nextSiri = s
                            }
                        } else {
                            nextFollows = state.siriFollowsEnglish
                            nextSiri = state.siriFollowsEnglish ? nextEnglish : state.siri
                        }
                        state = RemoteModelSettings(
                            english: nextEnglish,
                            siri: nextSiri,
                            siriFollowsEnglish: nextFollows,
                            options: state.options
                        )
                        return state
                    }
                }
            )
        }

        await store.send(.reloadModelSettings).finish()
        #expect(store.state.modelSettings?.toolbarBadgeTitle == "ChatGPT")

        // Open settings sheet and switch routine study to DeepSeek.
        // Do not `.finish()` `.openSettings` directly because TCA PresentationReducer holds
        // a long-lived dismiss effect open until the sheet closes or is cancelled.
        let openTask = store.send(.openSettings)
        #expect(store.state.settings != nil)

        await store.send(.settings(.presented(.selectEnglish("deepseek-siri")))).finish()
        #expect(store.state.modelSettings?.english == "deepseek-siri")
        #expect(store.state.modelSettings?.toolbarBadgeTitle == "DeepSeek")
        #expect(store.state.modelSettings?.siri == "deepseek-siri")
        #expect(store.state.settings?.notice?.contains("DeepSeek") == true)

        // Switch routine study to Gemini; Siri stays independent on DeepSeek
        await store.send(.settings(.presented(.selectEnglish("gemini-pro")))).finish()
        #expect(store.state.modelSettings?.english == "gemini-pro")
        #expect(store.state.modelSettings?.toolbarBadgeTitle == "Gemini")
        #expect(store.state.modelSettings?.siri == "deepseek-siri")
        #expect(store.state.modelSettings?.siriFollowsEnglish == false)

        // Switch Siri to follow routine English model
        await store.send(.settings(.presented(.selectSiri("")))).finish()
        #expect(store.state.modelSettings?.siriFollowsEnglish == true)
        #expect(store.state.modelSettings?.siri == "gemini-pro")
        #expect(updatesSent.value.count == 3)
        await openTask.cancel()
    }

    @MainActor
    @Test("SettingsFeature preserves cached model choices and shows gentle hint when Mac is temporarily offline")
    func offlinePreservesCachedSettings() async {
        let cached = RemoteModelSettings(
            english: "chatgpt-web",
            siri: "deepseek-siri",
            siriFollowsEnglish: false,
            options: Self.sampleOptions
        )

        let store = Store(initialState: SettingsFeature.State(settings: nil)) {
            SettingsFeature()
        } withDependencies: {
            $0.study = StudyClient(
                list: { [] },
                submit: { _, _, _ in "" },
                enqueue: { _, _, _ in },
                supplyOriginal: { _, _ in },
                flush: { _ in },
                refresh: { _ in },
                observe: { _, _ in },
                resolveConflict: { _, _, _, _ in },
                cancelRejected: { _ in },
                connection: { nil },
                connect: { throw TrailError.message("Ponte 暂时连不上 Mac。") },
                watchNetwork: { AsyncStream { $0.finish() } },
                watchAudioEvents: { AsyncStream { $0.finish() } },
                watchRecordings: { [] },
                watchTranscript: { _ in fatalError() },
                selectWatchTranscript: { _ in "" },
                cachedModelSettings: { cached },
                modelSettings: { throw TrailError.message("Ponte 暂时连不上 Mac。") }
            )
        }

        await store.send(.task).finish()
        #expect(store.state.settings?.english == "chatgpt-web")
        #expect(store.state.offlineHint?.contains("上次同步") == true)
    }
}
