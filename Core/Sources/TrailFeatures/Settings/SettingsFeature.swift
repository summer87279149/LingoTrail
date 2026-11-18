import ComposableArchitecture
import Foundation
import TrailDomain

@Reducer
struct SettingsFeature {
    @ObservableState
    struct State: Equatable {
        var settings: RemoteModelSettings?
        var isLoading = false
        var savingEnglishAlias: String?
        var isSavingSiri = false
        var notice: String?
        var offlineHint: String?
        var error: String?

        var isBusy: Bool {
            isLoading || savingEnglishAlias != nil || isSavingSiri
        }
    }

    enum Action: Equatable {
        case task
        case refresh
        case loaded(RemoteModelSettings)
        case loadFailed(String)
        case selectEnglish(String)
        case selectSiri(String)
        case updated(RemoteModelSettings, String)
        case updateFailed(String)
        case clearError
        case delegate(Delegate)

        enum Delegate: Equatable {
            case settingsChanged(RemoteModelSettings)
        }
    }

    @Dependency(\.study) private var study

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                if state.settings == nil {
                    state.settings = study.cachedModelSettings()
                }
                return .send(.refresh)

            case .refresh:
                guard !state.isLoading else { return .none }
                state.isLoading = true
                state.offlineHint = nil
                return .run { [study] send in
                    do {
                        let current = try await study.modelSettings()
                        await send(.loaded(current))
                        await send(.delegate(.settingsChanged(current)))
                    } catch {
                        await send(.loadFailed(shownError(error, fallback: "暂时无法从家里 Mac 读取模型设置。")))
                    }
                }

            case .loaded(let loaded):
                state.isLoading = false
                state.offlineHint = nil
                state.settings = loaded
                return .none

            case .loadFailed(let message):
                state.isLoading = false
                if state.settings != nil {
                    state.offlineHint = "暂时连不上家里 Mac，当前显示上次同步的设置。连接恢复后可切换。"
                } else {
                    state.offlineHint = message
                }
                return .none

            case .selectEnglish(let alias):
                guard state.savingEnglishAlias == nil, !state.isSavingSiri else { return .none }
                guard state.settings?.english != alias else { return .none }
                state.savingEnglishAlias = alias
                state.notice = nil
                state.error = nil
                return .run { [study] send in
                    do {
                        let next = try await study.updateModelSettings(RemoteModelSettingsUpdate(english: alias))
                        let label = next.activeEnglishOption?.displayName ?? alias
                        await send(.updated(next, "日常学习已切换到 \(label)"))
                        await send(.delegate(.settingsChanged(next)))
                    } catch {
                        await send(.updateFailed(shownError(error, fallback: "切换模型失败，请确认家里 Mac 在线后再试。")))
                    }
                }

            case .selectSiri(let target):
                guard state.savingEnglishAlias == nil, !state.isSavingSiri else { return .none }
                if let current = state.settings {
                    if target.isEmpty && current.siriFollowsEnglish { return .none }
                    if !target.isEmpty && !current.siriFollowsEnglish && current.siri == target { return .none }
                }
                state.isSavingSiri = true
                state.notice = nil
                state.error = nil
                return .run { [study] send in
                    do {
                        let next = try await study.updateModelSettings(RemoteModelSettingsUpdate(siri: target))
                        let msg: String
                        if next.siriFollowsEnglish {
                            msg = "Siri 语音已设为跟随日常学习模型"
                        } else {
                            let label = next.activeSiriOption?.displayName ?? target
                            msg = "Siri 语音已切换到 \(label)"
                        }
                        await send(.updated(next, msg))
                        await send(.delegate(.settingsChanged(next)))
                    } catch {
                        await send(.updateFailed(shownError(error, fallback: "切换 Siri 模型失败，请稍后再试。")))
                    }
                }

            case let .updated(updated, message):
                state.savingEnglishAlias = nil
                state.isSavingSiri = false
                state.offlineHint = nil
                state.settings = updated
                state.notice = message
                return .none

            case .updateFailed(let message):
                state.savingEnglishAlias = nil
                state.isSavingSiri = false
                state.error = message
                return .none

            case .clearError:
                state.error = nil
                return .none

            case .delegate:
                return .none
            }
        }
    }
}
