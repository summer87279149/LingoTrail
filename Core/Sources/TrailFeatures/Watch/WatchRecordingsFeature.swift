import ComposableArchitecture
import Foundation
import TrailDomain

@Reducer
struct WatchRecordingsFeature {
    @ObservableState
    struct State: Equatable {
        var recordings: [WatchRecordingItem] = []
        var vocabulary: [WatchVocabularyEntry] = []
        var isLoading = false
        var listNotice: String?
        var openedFileID: String?
        var detailNotice: String?
        var loadingTranscriptFileId: String?
        var isLoadingTranscript: Bool {
            get { loadingTranscriptFileId != nil }
            set { if !newValue { loadingTranscriptFileId = nil } }
        }
        var isRetranslating = false
        var isSubmitting = false
        var savedStudyID: String?
        var isVocabularyPresented = false
        var isSavingVocabulary = false
        var newVocabTerm: String = ""
        var newVocabNote: String = ""
        var bulkVocabText: String = ""
        var activeTranscript: WatchTranscriptDocument?
        var selectedStartIndex: Int?
        var selectedEndIndex: Int?
        var replacementIndex: Int?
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
            guard let fid = openedFileID else { return nil }
            return recordings.first { $0.fileId == fid }
        }

        var isTranslationRunning: Bool {
            guard let doc = activeTranscript, !doc.units.isEmpty else { return false }
            return doc.translationState == "running"
        }

        var hasActiveBackgroundWork: Bool {
            if isTranslationRunning || isRetranslating { return true }
            return recordings.contains { item in
                if item.localPendingUpload || item.transcriptionState == "queued" || item.transcriptionState == "running" { return true }
                if item.macState == "receiving" || item.macState == "processing" || item.translationState == "running" { return true }
                // A newly transcribed clip can be waiting for the Mac's model slot.
                return item.canOpenTranscript && item.translationState == nil && item.previewText != nil
                    && Date.now.timeIntervalSince1970 - Double(item.createdAtMs) / 1000 < 1800
            }
        }

        mutating func clearSelection() {
            replacementIndex = nil
            selectedStartIndex = nil
            selectedEndIndex = nil
            hasManuallyChosenMode = false
            question = ""
            mode = .comprehension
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
        case listUnavailable
        case cachedRecordings([WatchRecordingItem])
        case documentUnavailable(String)
        case clearSelection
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
        case cancelReplacement
        case replaceSelection
        case submitSelection
        case submitOptions(mode: StudyMode, question: String)
        case selectionSubmitted(fileID: String, studyID: String)
        case submissionFailed(fileID: String, message: String)
        case openSavedStudy
        case failed(String)
        case clearError
        case delegate(Delegate)

        enum Delegate {
            case savedWatchStudy(String)
            case openStudy(String)
        }
    }

    @Dependency(\.study) private var study
    private enum CancelID { case document, translation }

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
                    .run { [study] send in
                        if let items = try? await study.cachedWatchRecordings() {
                            await send(.cachedRecordings(items))
                        }
                        await send(.refresh)
                    },
                    .run { [study] send in
                        for await _ in study.watchAudioEvents() {
                            if let items = try? await study.cachedWatchRecordings() {
                                await send(.cachedRecordings(items))
                            }
                            await send(.refresh)
                        }
                    }
                )

            case .cachedRecordings(let items):
                if state.recordings.isEmpty { state.recordings = items }
                else {
                    let existing = Set(state.recordings.map(\.id))
                    state.recordings.insert(contentsOf: items.filter { !existing.contains($0.id) }, at: 0)
                }
                return .none

            case .refresh:
                guard !state.isLoading else { return .none }
                state.isLoading = true
                return .run { [study] send in
                    do { await send(.loadedRecordings(try await study.watchRecordings())) }
                    catch { await send(.listUnavailable) }
                }

            case .listUnavailable:
                state.isLoading = false
                state.listNotice = "暂时连不上 Mac，下拉可重试"
                return .none

            case .loadedRecordings(let items):
                state.recordings = items
                state.isLoading = false
                state.listNotice = nil
                if let doc = state.activeTranscript, state.loadingTranscriptFileId == nil,
                   let row = state.activeRecordingItem,
                   doc.translationState != row.translationState || doc.transcriptVersion != row.latestTranscriptVersion || (state.isRetranslating && doc.translationState != "running") {
                    return .send(.selectRecording(doc.fileId))
                }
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
                let same = state.openedFileID == fileId
                if !same {
                    state.savedStudyID = nil
                    state.activeTranscript = nil
                    state.clearSelection()
                    state.isRetranslating = false
                }
                state.openedFileID = fileId
                state.loadingTranscriptFileId = fileId
                state.detailNotice = nil
                return .run { [study] send in
                    if !same, let cached = try? await study.cachedWatchTranscript(fileId) {
                        await send(.loadedTranscript(cached, preserveSelection: false))
                    }
                    do {
                        let doc = try await study.watchTranscript(fileId)
                        try Task.checkCancellation()
                        await send(.loadedTranscript(doc, preserveSelection: true))
                    } catch {
                        if !Task.isCancelled { await send(.documentUnavailable(fileId)) }
                    }
                }
                .cancellable(id: CancelID.document, cancelInFlight: true)

            case .documentUnavailable(let id):
                guard state.openedFileID == id else { return .none }
                state.loadingTranscriptFileId = nil
                state.isRetranslating = false
                state.detailNotice = "未能更新对话，点此重试"
                return .none

            case .retryTranscription(let fileId):
                state.error = nil
                let shouldCloseActive = (state.activeTranscript?.fileId == fileId)
                if shouldCloseActive {
                    state.openedFileID = nil
                    state.activeTranscript = nil
                    state.clearSelection()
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
                guard !state.isRetranslating, let fileId = state.openedFileID else { return .none }
                state.isRetranslating = true
                return .run { [study] send in
                    do {
                        try await study.retranslateWatchTranscript(fileId)
                        let doc = try await study.watchTranscript(fileId)
                        try Task.checkCancellation()
                        await send(.loadedTranscript(doc, preserveSelection: true))
                    } catch {
                        if !Task.isCancelled { await send(.documentUnavailable(fileId)) }
                    }
                }
                .cancellable(id: CancelID.translation, cancelInFlight: true)

            case .closeTranscript:
                state.openedFileID = nil
                state.savedStudyID = nil
                state.activeTranscript = nil
                state.loadingTranscriptFileId = nil
                state.detailNotice = nil
                state.isRetranslating = false
                state.clearSelection()
                return .merge(.cancel(id: CancelID.document), .cancel(id: CancelID.translation))

            case let .loadedTranscript(doc, preserveSelection):
                guard state.openedFileID == doc.fileId else { return .none }
                if preserveSelection { state.loadingTranscriptFileId = nil }
                if state.activeTranscript?.transcriptVersion != doc.transcriptVersion {
                    state.clearSelection()
                }
                state.activeTranscript = doc
                if ["completed", "failed", "skipped"].contains(doc.translationState) {
                    state.isRetranslating = false
                }
                return .none

            case .openSavedStudy:
                guard let id = state.savedStudyID else { return .none }
                return .send(.delegate(.openStudy(id)))

            case .clearSelection:
                guard !state.isSubmitting else { return .none }
                state.clearSelection()
                return .none

            case .tapUnit(let index):
                guard !state.isSubmitting, let doc = state.activeTranscript,
                      doc.units.indices.contains(index) else { return .none }
                if let start = state.selectedStartIndex, let end = state.selectedEndIndex {
                    if start == index && end == index {
                        if state.question.nonBlank == nil {
                            state.clearSelection()
                        }
                        return .none
                    }
                    if index == end + 1 { state.selectedEndIndex = index }
                    else if index == start - 1 { state.selectedStartIndex = index }
                    else if index == end { state.selectedEndIndex = end - 1 }
                    else if index == start { state.selectedStartIndex = start + 1 }
                    else if !(start...end).contains(index) {
                        state.replacementIndex = index
                        return .none
                    }
                } else {
                    state.selectedStartIndex = index
                    state.selectedEndIndex = index
                }
                state.savedStudyID = nil
                state.applySuggestedModeIfNeeded()
                return .none

            case .cancelReplacement:
                state.replacementIndex = nil
                return .none

            case .replaceSelection:
                guard !state.isSubmitting, let index = state.replacementIndex,
                      state.activeTranscript?.units.indices.contains(index) == true else { return .none }
                state.clearSelection()
                state.selectedStartIndex = index
                state.selectedEndIndex = index
                state.applySuggestedModeIfNeeded()
                return .none

            case .submitSelection, .submitOptions:
                guard !state.isSubmitting else { return .none }
                guard let doc = state.activeTranscript,
                      let first = state.selectedUnits.first,
                      let last = state.selectedUnits.last,
                      let selectedText = state.draftSelectedTextForSubmission.nonBlank else {
                    state.error = "请先选至少一句对话。"
                    return .none
                }
                if case let .submitOptions(mode, question) = action {
                    state.hasManuallyChosenMode = true
                    state.mode = mode
                    state.question = question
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
                        await send(.selectionSubmitted(fileID: doc.fileId, studyID: eventID))
                    } catch {
                        await send(.submissionFailed(
                            fileID: doc.fileId,
                            message: shownError(error, fallback: "未能保存选中的对话。")
                        ))
                    }
                }

            case .failed(let message):
                state.isLoading = false
                state.isLoadingTranscript = false
                state.isRetranslating = false
                state.isSavingVocabulary = false
                state.error = message
                return .none

            case let .submissionFailed(fileID, message):
                state.isSubmitting = false
                if state.openedFileID == fileID { state.error = message }
                return .none

            case let .selectionSubmitted(fileID, studyID):
                state.isSubmitting = false
                if state.openedFileID == fileID {
                    state.savedStudyID = studyID
                    state.clearSelection()
                }
                return .send(.delegate(.savedWatchStudy(studyID)))

            case .delegate:
                return .none
            }
        }
    }
}
