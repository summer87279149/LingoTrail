import ComposableArchitecture
import Foundation
import TrailDomain

@Reducer
struct WatchRecordingsFeature {
    @ObservableState
    struct State: Equatable {
        var recordings: [WatchRecordingItem] = []
        var vocabulary: [WatchVocabularyEntry] = []
        var isLoading = true
        var loadingTranscriptFileId: String?
        var isLoadingTranscript: Bool {
            get { loadingTranscriptFileId != nil }
            set { if !newValue { loadingTranscriptFileId = nil } }
        }
        var isRetranslating = false
        var isSubmitting = false
        var isVocabularyPresented = false
        var isSavingVocabulary = false
        var newVocabTerm: String = ""
        var newVocabNote: String = ""
        var bulkVocabText: String = ""
        var activeTranscript: WatchTranscriptDocument?
        var selectedStartIndex: Int?
        var selectedEndIndex: Int?
        var mode: StudyMode = .comprehension
        var hasManuallyChosenMode = false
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

        var mergedIdiomaticEnglish: String? {
            let parts = selectedUnits
                .compactMap { $0.idiomaticEnglish?.nonBlank }
            guard !parts.isEmpty else { return nil }
            return parts.joined(separator: " ")
        }

        var draftSelectedTextForSubmission: String {
            let source = mergedSelectedText
            if source.containsCJKCharacters, let eng = mergedIdiomaticEnglish {
                return "\(source)\n\(eng)"
            }
            return source
        }

        var surroundingContextText: String? {
            guard let doc = activeTranscript,
                  let start = selectedStartIndex,
                  let end = selectedEndIndex,
                  start >= 0, end >= start, end < doc.units.count else {
                return nil
            }
            let ctxStart = max(0, start - 2)
            let ctxEnd = min(doc.units.count - 1, end + 2)
            guard ctxStart < start || ctxEnd > end else { return nil }
            return doc.units[ctxStart...ctxEnd].map { u in
                if let eng = u.idiomaticEnglish?.nonBlank, eng != u.text {
                    return "\(u.text) / \(eng)"
                }
                return u.text
            }.joined(separator: "\n")
        }

        var activeRecordingItem: WatchRecordingItem? {
            guard let fid = activeTranscript?.fileId else { return nil }
            return recordings.first { $0.fileId == fid }
        }

        var isTranslationRunning: Bool {
            guard let doc = activeTranscript, !doc.units.isEmpty else { return false }
            return doc.translationState == "running" || doc.translationState == nil
        }

        var hasActiveBackgroundWork: Bool {
            if isTranslationRunning || isRetranslating { return true }
            return recordings.contains { rec in
                if rec.localPendingUpload { return true }
                if rec.transcriptionState == "queued" || rec.transcriptionState == "running" { return true }
                if rec.macState == "receiving" || rec.macState == "processing" { return true }
                if rec.canOpenTranscript && (rec.translationState == "running" || rec.translationState == nil) { return true }
                return false
            }
        }

        var canMergePrevious: Bool {
            guard let start = selectedStartIndex else { return false }
            return start > 0
        }

        var canMergeNext: Bool {
            guard let doc = activeTranscript, let end = selectedEndIndex else { return false }
            return end + 1 < doc.units.count
        }

        mutating func applySuggestedModeIfNeeded() {
            guard !hasManuallyChosenMode else { return }
            mode = mergedSelectedText.containsCJKCharacters ? .expression : .comprehension
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case task
        case refresh
        case pollTickIfActive
        case pollActiveTranscriptIfNeeded
        case loadedRecordings([WatchRecordingItem])
        case loadedVocabulary([WatchVocabularyEntry])
        case openVocabulary
        case closeVocabulary
        case addSingleVocabulary
        case uploadBulkVocabulary
        case importVocabularyFileText(String)
        case savedVocabulary([WatchVocabularyEntry])
        case deleteVocabulary(String)
        case selectRecording(String)
        case retryTranscription(String)
        case retranslateCurrentTranscript
        case closeTranscript
        case loadedTranscript(WatchTranscriptDocument, preserveSelection: Bool)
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
                        if let vocab = try? await study.watchVocabulary() {
                            await send(.loadedVocabulary(vocab))
                        }
                    },
                    .run { [study] send in
                        for await _ in study.watchAudioEvents() {
                            await send(.refresh)
                        }
                    },
                    .run { [clock] send in
                        for await _ in clock.timer(interval: .seconds(3)) {
                            await send(.pollTickIfActive)
                        }
                    }
                )

            case .pollTickIfActive:
                guard state.hasActiveBackgroundWork else { return .none }
                let needsListRefresh = state.recordings.contains { rec in
                    rec.localPendingUpload
                        || rec.transcriptionState == "queued"
                        || rec.transcriptionState == "running"
                        || rec.macState == "receiving"
                        || rec.macState == "processing"
                        || (rec.canOpenTranscript && (rec.translationState == "running" || rec.translationState == nil))
                }
                let needsDocPoll = state.isTranslationRunning || state.isRetranslating
                if needsListRefresh && needsDocPoll {
                    return .merge(.send(.refresh), .send(.pollActiveTranscriptIfNeeded))
                } else if needsListRefresh {
                    return .send(.refresh)
                } else if needsDocPoll {
                    return .send(.pollActiveTranscriptIfNeeded)
                }
                return .none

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

            case .pollActiveTranscriptIfNeeded:
                guard let doc = state.activeTranscript,
                      !doc.units.isEmpty,
                      (doc.translationState == "running" || doc.translationState == nil || state.isRetranslating) else {
                    return .none
                }
                let fileId = doc.fileId
                return .run { [study] send in
                    if let updated = try? await study.watchTranscript(fileId) {
                        await send(.loadedTranscript(updated, preserveSelection: true))
                    }
                }

            case .loadedRecordings(let items):
                state.recordings = items
                state.isLoading = false
                return .none

            case .loadedVocabulary(let entries):
                state.vocabulary = entries
                return .none

            case .openVocabulary:
                state.isVocabularyPresented = true
                return .run { [study] send in
                    if let entries = try? await study.watchVocabulary() {
                        await send(.loadedVocabulary(entries))
                    }
                }

            case .closeVocabulary:
                state.isVocabularyPresented = false
                return .none

            case .addSingleVocabulary:
                guard !state.isSavingVocabulary,
                      let term = state.newVocabTerm.nonBlank else {
                    state.error = "请先输入一个日常词汇或称呼。"
                    return .none
                }
                state.isSavingVocabulary = true
                let draft = WatchVocabularyUpsertDraft(
                    term: term,
                    note: state.newVocabNote.nonBlank
                )
                return .run { [study] send in
                    do {
                        let updated = try await study.saveWatchVocabulary(draft)
                        await send(.savedVocabulary(updated))
                    } catch {
                        await send(.failed(shownError(error, fallback: "未能保存这条日常词汇。")))
                    }
                }

            case .uploadBulkVocabulary:
                guard !state.isSavingVocabulary,
                      let raw = state.bulkVocabText.nonBlank else {
                    state.error = "请先粘贴至少一行日常词汇。"
                    return .none
                }
                state.isSavingVocabulary = true
                let draft = WatchVocabularyUpsertDraft(rawText: raw)
                return .run { [study] send in
                    do {
                        let updated = try await study.saveWatchVocabulary(draft)
                        await send(.savedVocabulary(updated))
                    } catch {
                        await send(.failed(shownError(error, fallback: "未能上传这批日常词汇。")))
                    }
                }

            case .importVocabularyFileText(let text):
                guard !state.isSavingVocabulary,
                      let raw = text.nonBlank else {
                    state.error = "所选文件中没有可读取的日常词汇。"
                    return .none
                }
                state.isSavingVocabulary = true
                let draft = WatchVocabularyUpsertDraft(rawText: raw)
                return .run { [study] send in
                    do {
                        let updated = try await study.saveWatchVocabulary(draft)
                        await send(.savedVocabulary(updated))
                    } catch {
                        await send(.failed(shownError(error, fallback: "未能导入词表文件。")))
                    }
                }

            case .savedVocabulary(let updated):
                state.isSavingVocabulary = false
                state.vocabulary = updated
                state.newVocabTerm = ""
                state.newVocabNote = ""
                state.bulkVocabText = ""
                return .none

            case .deleteVocabulary(let id):
                return .run { [study] send in
                    do {
                        let updated = try await study.deleteWatchVocabulary(id)
                        await send(.loadedVocabulary(updated))
                    } catch {
                        await send(.failed(shownError(error, fallback: "未能删除该词条。")))
                    }
                }

            case .selectRecording(let fileId):
                state.loadingTranscriptFileId = fileId
                state.error = nil
                return .run { [study] send in
                    do {
                        let doc = try await study.watchTranscript(fileId)
                        await send(.loadedTranscript(doc, preserveSelection: false))
                    } catch {
                        await send(.failed(shownError(error, fallback: "暂时无法打开这段日常对话。")))
                    }
                }

            case .retryTranscription(let fileId):
                state.isLoading = true
                state.error = nil
                let shouldCloseActive = (state.activeTranscript?.fileId == fileId)
                if shouldCloseActive {
                    state.activeTranscript = nil
                }
                return .run { [study] send in
                    do {
                        try await study.retryWatchTranscription(fileId)
                        await send(.refresh)
                    } catch {
                        await send(.failed(shownError(error, fallback: "暂时无法重试录音转写。")))
                    }
                }

            case .retranslateCurrentTranscript:
                guard !state.isRetranslating, let fileId = state.activeTranscript?.fileId else {
                    return .none
                }
                state.isRetranslating = true
                state.error = nil
                return .run { [study] send in
                    do {
                        try await study.retranslateWatchTranscript(fileId)
                        if let doc = try? await study.watchTranscript(fileId) {
                            await send(.loadedTranscript(doc, preserveSelection: true))
                        }
                    } catch {
                        await send(.failed(shownError(error, fallback: "暂时无法重新生成地道生活英语。")))
                    }
                }

            case .closeTranscript:
                state.activeTranscript = nil
                state.selectedStartIndex = nil
                state.selectedEndIndex = nil
                state.isRetranslating = false
                state.hasManuallyChosenMode = false
                state.question = ""
                state.mode = .comprehension
                return .none

            case let .loadedTranscript(doc, preserveSelection):
                state.loadingTranscriptFileId = nil
                if doc.translationState == "completed" || doc.translationState == "failed" || doc.translationState == "skipped" {
                    state.isRetranslating = false
                }
                state.activeTranscript = doc
                if preserveSelection,
                   let s = state.selectedStartIndex,
                   let e = state.selectedEndIndex,
                   s >= 0, e >= s, e < doc.units.count {
                    state.applySuggestedModeIfNeeded()
                    return .none
                }
                state.hasManuallyChosenMode = false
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
                state.applySuggestedModeIfNeeded()
                return .none

            case .tapUnit(let index):
                guard let doc = state.activeTranscript, index >= 0, index < doc.units.count else {
                    return .none
                }
                state.selectedStartIndex = index
                state.selectedEndIndex = index
                state.applySuggestedModeIfNeeded()
                return .none

            case .mergePrevious:
                guard let start = state.selectedStartIndex, start > 0 else { return .none }
                state.selectedStartIndex = start - 1
                state.applySuggestedModeIfNeeded()
                return .none

            case .mergeNext:
                guard let doc = state.activeTranscript,
                      let end = state.selectedEndIndex,
                      end + 1 < doc.units.count else { return .none }
                state.selectedEndIndex = end + 1
                state.applySuggestedModeIfNeeded()
                return .none

            case .resetSingleUnit:
                if let start = state.selectedStartIndex {
                    state.selectedEndIndex = start
                    state.applySuggestedModeIfNeeded()
                }
                return .none

            case .selectMode(let mode):
                state.hasManuallyChosenMode = true
                state.mode = mode
                return .none

            case .submitSelection:
                guard !state.isSubmitting,
                      let doc = state.activeTranscript,
                      let first = state.selectedUnits.first,
                      let last = state.selectedUnits.last,
                      let selectedText = state.draftSelectedTextForSubmission.nonBlank else {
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
                state.isRetranslating = false
                state.isSavingVocabulary = false
                state.isSubmitting = false
                state.error = message
                return .none

            case .delegate:
                return .none
            }
        }
    }
}
