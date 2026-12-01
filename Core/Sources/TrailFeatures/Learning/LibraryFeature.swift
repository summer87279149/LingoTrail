import ComposableArchitecture
import Foundation
import TrailDomain

@Reducer
struct LibraryFeature {
    @ObservableState
    struct State {
        @Presents var capture: CaptureFeature.State?
        @Presents var watchRecordings: WatchRecordingsFeature.State?
        @Presents var settings: SettingsFeature.State?
        @Presents var vocabularyLibrary: VocabularyLibraryFeature.State?
        var mac: MacConnection?
        var modelSettings: RemoteModelSettings?
        var studies: [LocalStudy] = []
        var recordingList: [WatchRecordingItem] = []
        var hasDueWatchSync = false
        var navigation: [String] = []
        var pendingNavigation: String?
        var showDiscarded = false
        var isLoading = true
        var error: String?
        var isFlushing = false
        var isConnectingAutomatically = false
        var isStarted = false
        var shortcutResult: String?
        var waitForShortcutSave = false
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case start
        case clearError
        case loadedConnection(MacConnection?)
        case connectAutomatically
        case automaticConnectionFinished(MacConnection?)
        case reload
        case reloadSingleStudy(String)
        case loadedStudies([LocalStudy])
        case updatedSingleStudy(LocalStudy)
        case reloadWatchSummary
        case loadedWatchSummary([WatchRecordingItem], hasDue: Bool)
        case watchDueUpdated(Bool)
        case scheduleRetryIfNeeded
        case failed(String)
        case openCapture
        case openWatchRecordings
        case openWatchRecording(String)
        case openSettings
        case openVocabularyLibrary
        case reloadModelSettings
        case loadedModelSettings(RemoteModelSettings)
        case capture(PresentationAction<CaptureFeature.Action>)
        case watchRecordings(PresentationAction<WatchRecordingsFeature.Action>)
        case settings(PresentationAction<SettingsFeature.Action>)
        case vocabularyLibrary(PresentationAction<VocabularyLibraryFeature.Action>)
        case flush(force: Bool)
        case flushed
        case change(String, CommandDraft)
        case supplyOriginal(String, StudyInput)
        case refresh(String)
        case observe(String)
        case resolve(String, String, Int, Bool)
        case cancelRejected(String)
        case cancelQueuedOccurrence(String)
        case shortcut(String?)
        case openSiriStudy(String)
    }

    private enum CancelID {
        case reload
        case retryTimer
    }

    @Dependency(\.study) private var study
    @Dependency(\.continuousClock) private var clock

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding, .capture(.dismiss), .watchRecordings(.dismiss), .settings(.dismiss), .vocabularyLibrary(.dismiss):
                return .none
            case .clearError:
                state.error = nil
                return .none
            case .start:
                state.isStarted = true
                state.isFlushing = false
                state.isConnectingAutomatically = false
                if state.modelSettings == nil {
                    state.modelSettings = study.cachedModelSettings()
                }
                return .merge(
                    .run { [study] send in
                        if let existing = try? await study.connection() {
                            await send(.loadedConnection(existing))
                        }
                        await send(.reload)
                        if let cached = try? await study.cachedWatchRecordings(), !cached.isEmpty {
                            await send(.loadedWatchSummary(cached, hasDue: false))
                        }
                        await send(.reloadWatchSummary)
                        await send(.connectAutomatically)
                        await send(.reloadModelSettings)
                        await send(.flush(force: true))
                    },
                    .run { [study] send in
                        for await _ in study.watchNetwork() {
                            await send(.connectAutomatically)
                            await send(.flush(force: true))
                            await send(.reloadWatchSummary)
                        }
                    },
                    .run { [study] send in
                        for await _ in study.watchAudioEvents() {
                            await send(.reloadWatchSummary)
                            await send(.connectAutomatically)
                            await send(.flush(force: true))
                        }
                    }
                )
            case .connectAutomatically:
                guard !state.isConnectingAutomatically else { return .none }
                let hasUnpaired = state.studies.contains {
                    $0.commands.contains { $0.errorCode == "unpaired" }
                }
                if state.mac != nil && !hasUnpaired {
                    return .run { [study] send in
                        if (try? await study.connection()) == nil {
                            let mac = try? await study.connect()
                            await send(.automaticConnectionFinished(mac))
                        }
                    }
                }
                state.isConnectingAutomatically = true
                return .run { [study] send in
                    let mac = try? await study.connect()
                    await send(.automaticConnectionFinished(mac))
                }
            case .automaticConnectionFinished(let mac):
                state.isConnectingAutomatically = false
                state.mac = mac
                guard mac != nil else { return .send(.scheduleRetryIfNeeded) }
                return .merge(.send(.flush(force: true)), .send(.reloadWatchSummary), .send(.reloadModelSettings))
            case .reloadModelSettings:
                return .run { [study] send in
                    if let current = try? await study.modelSettings() {
                        await send(.loadedModelSettings(current))
                    }
                }
            case .loadedModelSettings(let current):
                state.modelSettings = current
                return .none
            case .loadedConnection(let mac):
                state.mac = mac
                return .none
            case .reload:
                return .run { [study] send in
                    do { await send(.loadedStudies(try await study.list())) }
                    catch { await send(.failed(shownError(error, fallback: "学习记录读取失败。"))) }
                }
                .cancellable(id: CancelID.reload, cancelInFlight: true)
            case .reloadSingleStudy(let id):
                return .run { [study] send in
                    if let single = try? await study.getStudy(id) {
                        await send(.updatedSingleStudy(single))
                    } else if let all = try? await study.list() {
                        await send(.loadedStudies(all))
                    }
                }
            case .updatedSingleStudy(let updated):
                if let idx = state.studies.firstIndex(where: { $0.id == updated.id }) {
                    state.studies[idx] = updated
                } else {
                    state.studies.insert(updated, at: 0)
                }
                if let id = state.pendingNavigation, id == updated.id {
                    state.pendingNavigation = nil
                    state.navigation = [id]
                }
                return .send(.scheduleRetryIfNeeded)
            case .reloadWatchSummary:
                return .run { [study] send in
                    let due = (try? await study.hasDueWatchWork()) == true
                    if let recs = try? await study.watchRecordings() {
                        await send(.loadedWatchSummary(recs, hasDue: due))
                    } else {
                        await send(.watchDueUpdated(due))
                    }
                }
            case let .loadedWatchSummary(items, hasDue):
                state.recordingList = items
                state.hasDueWatchSync = hasDue
                return .send(.scheduleRetryIfNeeded)
            case .watchDueUpdated(let hasDue):
                state.hasDueWatchSync = hasDue
                return hasDue ? .send(.flush(force: false)) : .none
            case .scheduleRetryIfNeeded:
                guard state.isStarted else { return .none }
                return .run { [study, clock] send in
                    guard let delayMs = try? await study.nextRetryDelayMs() else { return }
                    let waitMs = delayMs > 0 ? Int(min(delayMs + 25, 60_000)) : 1_500
                    try? await clock.sleep(for: .milliseconds(waitMs))
                    guard !Task.isCancelled else { return }
                    let due = (try? await study.hasDueWatchWork()) == true
                    await send(.watchDueUpdated(due))
                    await send(.connectAutomatically)
                    await send(.flush(force: false))
                }
                .cancellable(id: CancelID.retryTimer, cancelInFlight: true)
            case .loadedStudies(let studies):
                state.studies = studies
                state.isLoading = false
                if let id = state.pendingNavigation, studies.contains(where: { $0.id == id }) {
                    state.pendingNavigation = nil
                    state.navigation = [id]
                }
                return .send(.scheduleRetryIfNeeded)
            case .failed(let message):
                state.error = message
                state.isLoading = false
                return .send(.scheduleRetryIfNeeded)
            case .openCapture:
                state.capture = CaptureFeature.State()
                return .none
            case .openWatchRecording(let fileID):
                state.watchRecordings = WatchRecordingsFeature.State(recordings: state.recordingList)
                return .send(.watchRecordings(.presented(.selectRecording(fileID))))
            case .watchRecordings(.presented(.loadedRecordings(let items))):
                state.recordingList = items
                return .none
            case .openWatchRecordings:
                state.watchRecordings = WatchRecordingsFeature.State(recordings: state.recordingList)
                return .none
            case .openSettings:
                state.settings = SettingsFeature.State(settings: state.modelSettings ?? study.cachedModelSettings())
                return .none
            case .openVocabularyLibrary:
                state.vocabularyLibrary = VocabularyLibraryFeature.State()
                return .none
            case .vocabularyLibrary(.presented(.delegate(.openStudy(let eventID)))):
                state.vocabularyLibrary = nil
                state.showDiscarded = false
                if state.studies.contains(where: { $0.id == eventID }) {
                    state.pendingNavigation = nil
                    state.navigation = [eventID]
                } else {
                    state.pendingNavigation = eventID
                }
                return .send(.refresh(eventID))
            case .settings(.presented(.delegate(.settingsChanged(let updated)))):
                state.modelSettings = updated
                return .none
            case .watchRecordings(.presented(.delegate(.savedWatchStudy))):
                return .merge(.send(.reload), .send(.flush(force: true)), .send(.connectAutomatically))
            case .watchRecordings(.presented(.delegate(.openStudy(let id)))):
                state.watchRecordings = nil
                state.showDiscarded = false
                state.pendingNavigation = id
                return .merge(.send(.reload), .send(.flush(force: true)), .send(.connectAutomatically))
            case .capture(.presented(.delegate(.saved(let id)))):
                state.capture = nil
                state.showDiscarded = false
                state.pendingNavigation = id
                if state.waitForShortcutSave {
                    state.waitForShortcutSave = false
                    state.shortcutResult = "已在手机暂存，会发到 Mac。"
                }
                return .merge(.send(.reload), .send(.flush(force: true)), .send(.connectAutomatically))
            case .capture(.presented(.submitFailed(let error))) where state.waitForShortcutSave:
                state.waitForShortcutSave = false
                state.shortcutResult = error
                return .none
            case .capture, .watchRecordings, .settings, .vocabularyLibrary:
                return .none
            case .flush(let force):
                guard state.mac != nil, !state.isFlushing,
                      force || state.hasDueWatchSync || state.studies.contains(where: {
                          $0.commands.contains { ["queued", "sending"].contains($0.state) && $0.nextAttemptAtMs <= nowInMilliseconds() }
                      }) else {
                    return .send(.scheduleRetryIfNeeded)
                }
                state.isFlushing = true
                state.hasDueWatchSync = false
                return .run { [study] send in
                    do { try await study.flush(force) }
                    catch is CancellationError { return }
                    catch { await send(.failed(shownError(error, fallback: "待发内容读取失败。"))) }
                    await send(.flushed)
                }
            case .flushed:
                state.isFlushing = false
                return .merge(.send(.reload), .send(.reloadWatchSummary))
            case let .change(id, draft):
                guard let item = state.studies.first(where: { $0.id == id }) else { return .none }
                let revision = [item.snapshot?.event.revision, item.revision].compactMap { $0 }.max()
                if draft.type == .discard, state.navigation.last == id {
                    state.navigation.removeLast()
                }
                return write { [study] in try await study.enqueue(draft, id, revision) }
            case let .supplyOriginal(id, input):
                return write { [study] in try await study.supplyOriginal(id, input) }
            case .refresh(let id):
                return .run { [study] send in
                    do { try await study.refresh(id) }
                    catch is CancellationError { return }
                    catch { await send(.failed(shownError(error, fallback: "暂时无法从 Mac 刷新。"))) }
                    await send(.reloadSingleStudy(id))
                }
            case .observe(let id):
                return .run { [study, clock] send in
                    while !Task.isCancelled {
                        do {
                            try await study.observe(id) { await send(.reloadSingleStudy(id)) }
                        } catch is CancellationError {
                            return
                        } catch {
                            // Re-open with an event snapshot after an offline period.
                        }
                        try await clock.sleep(for: .seconds(3))
                    }
                }
            case let .resolve(command, event, revision, retry):
                return write { [study] in try await study.resolveConflict(command, event, revision, retry) }
            case .cancelRejected(let command):
                return write { [study] in try await study.cancelRejected(command) }
            case .cancelQueuedOccurrence(let command):
                return write { [study] in try await study.cancelQueuedCommand(command) }
            case .openSiriStudy(let id):
                state.capture = nil
                state.showDiscarded = false
                state.pendingNavigation = id
                return .send(.reload)
            case .shortcut(let question):
                state.shortcutResult = nil
                guard state.capture?.isSaving != true else {
                    state.shortcutResult = "手机正在保存这句英文。"
                    return .none
                }
                if state.capture == nil { state.capture = CaptureFeature.State() }
                if let question = question?.nonBlank { state.capture?.question = question }
                guard let capture = state.capture, capture.preview != nil, !capture.isRecognizing,
                      capture.directModelVision || capture.text.nonBlank != nil else {
                    state.shortcutResult = "请在 LingoTrail 里拍照或选图，再选一句英文。"
                    return .none
                }
                state.waitForShortcutSave = true
                return .send(.capture(.presented(.submit)))
            }
        }
        .ifLet(\.$capture, action: \.capture) { CaptureFeature() }
        .ifLet(\.$watchRecordings, action: \.watchRecordings) { WatchRecordingsFeature() }
        .ifLet(\.$settings, action: \.settings) { SettingsFeature() }
        .ifLet(\.$vocabularyLibrary, action: \.vocabularyLibrary) { VocabularyLibraryFeature() }
    }

    private func write(_ operation: @escaping @Sendable () async throws -> Void) -> Effect<Action> {
        .run { send in
            do {
                try await operation()
                await send(.reload)
                await send(.flush(force: false))
            } catch {
                await send(.failed(shownError(error, fallback: "手机未能保存修改，请重试。")))
            }
        }
    }
}
