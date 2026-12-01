import ComposableArchitecture
import SwiftUI
import TrailDomain

struct WatchRecordingsView: View {
    @Bindable var store: StoreOf<WatchRecordingsFeature>
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsOptions = false
    @State private var confirmsTranscription = false

    var body: some View {
        NavigationStack {
            List {
                if let notice = store.listNotice {
                    Button(notice) { store.send(.refresh) }.foregroundStyle(.secondary)
                }
                if store.recordings.isEmpty {
                    ContentUnavailableView {
                        Label(store.listNotice == nil ? "暂无录音" : "手机上暂无录音", systemImage: "waveform")
                    } description: {
                        Text("在手表表盘轻点「快速录音」，结束后在这里查看对话。")
                    }
                    .listRowSeparator(.hidden)
                }
                ForEach(store.recordings) { item in recordingRow(item) }
            }
            .listStyle(.plain)
            .navigationTitle("录音")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.accessibilityIdentifier("close-watch-recordings")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("日常词表", systemImage: "character.book.closed") { store.send(.openVocabulary) }
                        .accessibilityIdentifier("open-watch-vocabulary")
                }
            }
            .refreshable { await store.send(.refresh).finish() }
            .navigationDestination(isPresented: Binding(
                get: { store.openedFileID != nil },
                set: { if !$0 { store.send(.closeTranscript) } }
            )) { detail }
        }
        .task { await store.send(.task).finish() }
        .task(id: scenePhase == .active && store.hasActiveBackgroundWork) {
            guard scenePhase == .active && store.hasActiveBackgroundWork else { return }
            while !Task.isCancelled && store.hasActiveBackgroundWork {
                do { try await Task.sleep(for: .seconds(store.listNotice == nil ? 5 : 30)) }
                catch { return }
                await store.send(.refresh).finish()
            }
        }
        .sheet(isPresented: $showsOptions) { selectionOptions }
        .sheet(isPresented: $store.isVocabularyPresented) { WatchVocabularySheet(store: store) }
        .alert("录音", isPresented: Binding(
            get: { store.error != nil }, set: { if !$0 { store.send(.clearError) } }
        )) { Button("好") {} } message: { Text(store.error ?? "") }
    }

    private func recordingRow(_ item: WatchRecordingItem) -> some View {
        let date = Date(timeIntervalSince1970: Double(item.createdAtMs) / 1000)
        return Button {
            if item.canOpenTranscript { store.send(.selectRecording(item.fileId)) }
            else if item.transcriptionState == "failed" { store.send(.retryTranscription(item.fileId)) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(date, format: .dateTime.month().day().hour().minute())
                        if item.segmentEndMs > item.segmentStartMs {
                            Text(Self.time(item.segmentEndMs - item.segmentStartMs)).monospacedDigit()
                        }
                        if !item.bookmarksMs.isEmpty { Image(systemName: "bookmark.fill") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Text(item.previewText?.nonBlank ?? status(item)).font(.headline).lineLimit(2)
                    if let english = item.previewEnglish?.nonBlank {
                        Text(english).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    } else if item.previewText?.nonBlank != nil {
                        Text(status(item)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if item.canOpenTranscript { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.canOpenTranscript && item.transcriptionState != "failed")
        .accessibilityIdentifier("watch-recording-\(item.fileId)")
    }

    private func status(_ item: WatchRecordingItem) -> String {
        if item.localPendingUpload { return "已收到，待传 Mac" }
        if item.canOpenTranscript {
            switch item.translationState {
            case "running": return "正在翻译"
            case "failed": return "翻译失败，可查看原话"
            case "completed": return "双语对话"
            default: return "可查看原话"
            }
        }
        switch item.transcriptionState {
        case "running": return "正在转写"
        case "failed": return "转写失败 · 点此重试"
        default: return "等待转写"
        }
    }

    private var detail: some View {
        ScrollViewReader { proxy in
            List {
                if let notice = store.detailNotice {
                    Button(notice) {
                        if let id = store.openedFileID { store.send(.selectRecording(id)) }
                    }
                }
                if let doc = store.activeTranscript {
                    if let message = translationMessage(doc) {
                        Text(message).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if doc.units.isEmpty {
                        ContentUnavailableView("没有识别到说话声", systemImage: "waveform")
                    }
                    ForEach(doc.units) { unit in
                        transcriptRow(unit)
                            .id(unit.unitId)
                    }
                } else if store.detailNotice == nil {
                    ProgressView("读取对话").listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .navigationTitle("对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if !store.bookmarkedUnits.isEmpty {
                            Menu("跳到标记", systemImage: "bookmark") {
                                ForEach(store.bookmarkedUnits) { unit in
                                    Button("\(Self.time(unit.startMs))  \(unit.text)") {
                                        proxy.scrollTo(unit.unitId, anchor: .top)
                                    }
                                }
                            }
                        }
                        Button("日常词表", systemImage: "character.book.closed") { store.send(.openVocabulary) }
                        if store.activeTranscript?.units.isEmpty == false {
                            Button("重新翻译", systemImage: "arrow.triangle.2.circlepath") {
                                store.send(.retranslateCurrentTranscript)
                            }
                            .disabled(store.isTranslationRunning || store.isRetranslating)
                        }
                        if store.activeRecordingItem?.hasLocalFileOnMac == true {
                            Button("重新转写", systemImage: "waveform") { confirmsTranscription = true }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .confirmationDialog("重新从录音识别文字？", isPresented: $confirmsTranscription) {
                Button("重新转写") {
                    if let id = store.openedFileID { store.send(.retryTranscription(id)) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if store.selectedStartIndex != nil { selectionBar }
                else if store.savedStudyID != nil {
                    HStack {
                        Label("已加入学习", systemImage: "checkmark").font(.subheadline)
                        Spacer()
                        Button("查看讲解") { store.send(.openSavedStudy) }
                    }
                    .padding()
                    .background(.bar)
                }
            }
        }
    }

    private func translationMessage(_ doc: WatchTranscriptDocument) -> String? {
        if store.isTranslationRunning || store.isRetranslating { return "正在翻译整段对话，可以先读原话。" }
        if doc.translationState == "failed" { return "翻译失败。可在右上角重新翻译。" }
        if doc.translationState == nil, !doc.units.isEmpty { return "已转写，暂无英文。" }
        return nil
    }

    private func transcriptRow(_ unit: WatchTranscriptUnit) -> some View {
        let selected = (store.selectedStartIndex ?? Int.max) <= unit.index && unit.index <= (store.selectedEndIndex ?? -1)
        return Button {
            store.send(.tapUnit(unit.index))
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(Self.time(unit.startMs)).monospacedDigit()
                    if unit.nearBookmark { Image(systemName: "bookmark.fill") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minWidth: 34, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    if let speaker = unit.speakerLabel?.nonBlank { Text(speaker).font(.caption).foregroundStyle(.secondary) }
                    Text(unit.text).font(.body)
                    if let english = unit.idiomaticEnglish?.nonBlank, english != unit.text {
                        Text(english).font(.body.weight(.medium))
                    }
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint) }
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(selected ? Color.accentColor.opacity(0.12) : Color(uiColor: .systemBackground))
        .accessibilityIdentifier("transcript-unit-\(unit.index)")
    }

    private var selectionBar: some View {
        HStack {
            Button("取消") { store.send(.clearSelection) }
            Spacer()
            Button { showsOptions = true } label: { Image(systemName: "slider.horizontal.3") }
            Button {
                store.send(.submitSelection)
            } label: {
                if store.isSubmitting { ProgressView() }
                else { Text("讲解 \((store.selectedEndIndex ?? 0) - (store.selectedStartIndex ?? 0) + 1) 句") }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("submit-watch-selection")
        }
        .disabled(store.isSubmitting)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var selectionOptions: some View {
        NavigationStack {
            Form {
                Section("选中的原话") { Text(store.mergedSelectedText) }
                Picker("讲解方式", selection: Binding(get: { store.mode }, set: { store.send(.selectMode($0)) })) {
                    ForEach(StudyMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                TextField("想问什么？（选填）", text: $store.question, axis: .vertical)
                if let context = store.surroundingContextText {
                    DisclosureGroup("随讲解附上的对话") { Text(context) }
                }
            }
            .navigationTitle("讲解选项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { showsOptions = false } }
        }
        .presentationDetents([.medium, .large])
    }

    private static func time(_ milliseconds: Int64) -> String {
        let seconds = max(0, milliseconds / 1000)
        return String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
    }
}
