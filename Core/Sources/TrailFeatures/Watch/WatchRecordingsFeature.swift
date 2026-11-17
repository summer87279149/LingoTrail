import ComposableArchitecture
import Foundation
import TrailDomain

@Reducer
struct WatchRecordingsFeature {
    @ObservableState
    struct State: Equatable {
        var recordings: [WatchRecordingItem] = []
        var isLoading = true
        var isLoadingTranscript = false
        var isSubmitting = false
        var activeTranscript: WatchTranscriptDocument?
        var selectedStartIndex: Int?
        var selectedEndIndex: Int?
        var mode: StudyMode = .comprehension
        var question: String = ""
        var error: String?

        var bookmarkedUnits: [WatchTranscriptUnit] {
            activeTranscript?.units.filter(\.nearBookmark) ?? []
        }

        var selectedUnits: [WatchTranscriptUnit] {
            guard let doc = activeTranscript,
                  let start = selectedStartIndex,
                  let end = selectedEndIndex,
                  start >= 0, end >= start, end < doc.units.count else {
                return []
            }
            return Array(doc.units[start...end])
        }

        var mergedSelectedText: String {
            selectedUnits
                .map(\.text)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var surroundingContextText: String? {
            guard let doc = activeTranscript,
                  let start = selectedStartIndex,
                  let end = selectedEndIndex,
                  start >= 0, end >= start, end < doc.units.count else {
                return nil
            }
            let ctxStart = max(0, start - 1)
            let ctxEnd = min(doc.units.count - 1, end + 1)
            guard ctxStart < start || ctxEnd > end else { return nil }
            return doc.units[ctxStart...ctxEnd].map(\.text).joined(separator: "\n")
        }

        var canMergePrevious: Bool {
            guard let start = selectedStartIndex else { return false }
            return start > 0
        }

        var canMergeNext: Bool {
            guard let doc = activeTranscript, let end = selectedEndIndex else { return false }
            return end + 1 < doc.units.count
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case task
        case refresh
        case loadedRecordings([WatchRecordingItem])
        case selectRecording(String)
        case retryTranscription(String)
        case closeTranscript
        case loadedTranscript(WatchTranscriptDocument)
        case tapUnit(Int)
        case mergePrevious
        case mergeNext
        case resetSingleUnit
        case selectMode(StudyMode)
        case submitSelection
        case failed(String)
        case clearError
        case delegate(Delegate)

        enum Delegate {
            case savedWatchStudy(String)
        }
    }

    @Dependency(\.study) private var study
    @Dependency(\.continuousClock) private var clock

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .clearError:
                state.error = nil
                return .none

            case .task:
                return .merge(
                    .send(.refresh),
                    .run { [study] send in
                        for await _ in study.watchAudioEvents() {
                            await send(.refresh)
                        }
                    },
                    .run { [clock] send in
                        for await _ in clock.timer(interval: .seconds(3)) {
                            await send(.refresh)
                        }
                    }
                )

            case .refresh:
                return .run { [study] send in
                    do {
                        try? await study.flush(false)
                        let items = try await study.watchRecordings()
                        await send(.loadedRecordings(items))
                    } catch {
                        await send(.failed(shownError(error, fallback: "未能读取手表录音列表。")))
                    }
                }

            case .loadedRecordings(let items):
                state.recordings = items
                state.isLoading = false
                return .none

            case .selectRecording(let fileId):
                state.isLoadingTranscript = true
                state.error = nil
                return .run { [study] send in
                    do {
                        let doc = try await study.watchTranscript(fileId)
                        await send(.loadedTranscript(doc))
                    } catch {
                        await send(.failed(shownError(error, fallback: "暂时无法打开这段转写结果。")))
                    }
                }

            case .retryTranscription(let fileId):
                state.isLoading = true
                state.error = nil
                return .run { [study] send in
                    do {
                        try await study.retryWatchTranscription(fileId)
                        await send(.refresh)
                    } catch {
                        await send(.failed(shownError(error, fallback: "暂时无法重试录音转写。")))
                    }
                }

            case .closeTranscript:
                state.activeTranscript = nil
                state.selectedStartIndex = nil
                state.selectedEndIndex = nil
                state.question = ""
                state.mode = .comprehension
                return .none

            case .loadedTranscript(let doc):
                state.isLoadingTranscript = false
                state.activeTranscript = doc
                state.mode = .comprehension
                state.question = ""
                if let firstBookmarked = doc.units.first(where: \.nearBookmark) {
                    state.selectedStartIndex = firstBookmarked.index
                    state.selectedEndIndex = firstBookmarked.index
                } else if let first = doc.units.first {
                    state.selectedStartIndex = first.index
                    state.selectedEndIndex = first.index
                } else {
                    state.selectedStartIndex = nil
                    state.selectedEndIndex = nil
                }
                return .none

            case .tapUnit(let index):
                guard let doc = state.activeTranscript, index >= 0, index < doc.units.count else {
                    return .none
                }
                if let start = state.selectedStartIndex, let end = state.selectedEndIndex {
                    if index == start - 1 {
                        state.selectedStartIndex = index
                    } else if index == end + 1 {
                        state.selectedEndIndex = index
                    } else {
                        state.selectedStartIndex = index
                        state.selectedEndIndex = index
                    }
                } else {
                    state.selectedStartIndex = index
                    state.selectedEndIndex = index
                }
                return .none

            case .mergePrevious:
                guard let start = state.selectedStartIndex, start > 0 else { return .none }
                state.selectedStartIndex = start - 1
                return .none

            case .mergeNext:
                guard let doc = state.activeTranscript,
                      let end = state.selectedEndIndex,
                      end + 1 < doc.units.count else { return .none }
                state.selectedEndIndex = end + 1
                return .none

            case .resetSingleUnit:
                if let start = state.selectedStartIndex {
                    state.selectedEndIndex = start
                }
                return .none

            case .selectMode(let mode):
                state.mode = mode
                return .none

            case .submitSelection:
                guard !state.isSubmitting,
                      let doc = state.activeTranscript,
                      let first = state.selectedUnits.first,
                      let last = state.selectedUnits.last,
                      let selectedText = state.mergedSelectedText.nonBlank else {
                    state.error = "请先选至少一句对话。"
                    return .none
                }
                state.isSubmitting = true
                let draft = WatchSelectionDraft(
                    fileId: doc.fileId,
                    transcriptVersion: doc.transcriptVersion,
                    firstUnitId: first.unitId,
                    lastUnitId: last.unitId,
                    mode: state.mode,
                    selectedText: selectedText,
                    contextText: state.surroundingContextText,
                    question: state.question.nonBlank
                )
                return .run { [study] send in
                    do {
                        let eventID = try await study.selectWatchTranscript(draft)
                        await send(.delegate(.savedWatchStudy(eventID)))
                    } catch {
                        await send(.failed(shownError(error, fallback: "未能保存选中的对话。")))
                    }
                }

            case .failed(let message):
                state.isLoading = false
                state.isLoadingTranscript = false
                state.isSubmitting = false
                state.error = message
                return .none

            case .delegate:
                return .none
            }
        }
    }
}
