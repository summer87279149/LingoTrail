import ComposableArchitecture
import SwiftUI
import TrailDomain

struct WatchRecordingsView: View {
    @Bindable var store: StoreOf<WatchRecordingsFeature>
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsOptions = false
    @State private var confirmsTranscription = false
    @State private var dismissSavedBanner = false

    private var selectedCount: Int {
        guard let start = store.selectedStartIndex,
              let end = store.selectedEndIndex,
              end >= start else {
            return 0
        }
        return end - start + 1
    }

    var body: some View {
        let selectionBinding = Binding<String?>(
            get: { store.openedFileID },
            set: { newValue in
                if let fileID = newValue {
                    if store.openedFileID != fileID {
                        store.send(.selectRecording(fileID))
                    }
                } else if store.openedFileID != nil {
                    store.send(.closeTranscript)
                }
            }
        )

        NavigationSplitView {
            List(selection: selectionBinding) {
                if let notice = store.listNotice {
                    Button {
                        store.send(.refresh)
                    } label: {
                        Label(notice, systemImage: "wifi.exclamationmark")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if store.recordings.isEmpty {
                    ContentUnavailableView {
                        Label(store.listNotice == nil ? "暂无录音" : "手机上暂无录音", systemImage: "waveform")
                    } description: {
                        Text("在手表表盘轻点「快速录音」，结束后在这里查看中英对照。")
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(store.recordings) { item in
                        recordingRow(item)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(TrailStyle.paper)
            .navigationTitle("录音")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.send(.openVocabulary)
                    } label: {
                        Label("日常词表", systemImage: "character.book.closed")
                    }
                    .accessibilityIdentifier("open-watch-vocabulary")
                }
                .visibilityPriority(.high)

                ToolbarOverflowMenu {
                    Button {
                        store.send(.refresh)
                    } label: {
                        Label("刷新列表", systemImage: "arrow.clockwise")
                    }
                }
            }
            .refreshable { await store.send(.refresh).finish() }
        } detail: {
            if store.openedFileID != nil {
                detail
            } else {
                ContentUnavailableView {
                    Label("选择一段录音", systemImage: "waveform")
                } description: {
                    Text("从左侧点选一段手表录音，对照阅读中文原话与地道生活英语，点句即可深讲。")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(TrailStyle.paper)
            }
        }
        .tint(TrailStyle.accent)
        .task { await store.send(.task).finish() }
        .task(id: scenePhase == .active && store.hasActiveBackgroundWork) {
            guard scenePhase == .active && store.hasActiveBackgroundWork else { return }
            while !Task.isCancelled && store.hasActiveBackgroundWork {
                do { try await Task.sleep(for: .seconds(store.listNotice == nil ? 5 : 30)) }
                catch { return }
                await store.send(.refresh).finish()
            }
        }
        .onChange(of: store.savedStudyID) { _, newValue in
            if newValue != nil {
                dismissSavedBanner = false
            }
        }
        .sheet(isPresented: $showsOptions) { selectionOptions }
        .sheet(isPresented: $store.isVocabularyPresented) { WatchVocabularySheet(store: store) }
        .alert("录音", isPresented: Binding(
            get: { store.error != nil }, set: { if !$0 { store.send(.clearError) } }
        )) { Button("好") {} } message: { Text(store.error ?? "") }
    }

    @ViewBuilder
    private func recordingRow(_ item: WatchRecordingItem) -> some View {
        let content = recordingRowLabel(item)
        if item.canOpenTranscript {
            content
                .tag(item.fileId)
                .accessibilityIdentifier("watch-recording-\(item.fileId)")
        } else {
            Button {
                if item.transcriptionState == "failed" {
                    store.send(.retryTranscription(item.fileId))
                }
            } label: {
                content
            }
            .buttonStyle(.plain)
            .disabled(item.transcriptionState != "failed")
            .accessibilityIdentifier("watch-recording-\(item.fileId)")
        }
    }

    private func recordingRowLabel(_ item: WatchRecordingItem) -> some View {
        let date = Date(timeIntervalSince1970: Double(item.createdAtMs) / 1000)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(date, format: .dateTime.month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if item.segmentEndMs > item.segmentStartMs {
                    Text(Self.time(item.segmentEndMs - item.segmentStartMs))
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(TrailStyle.paper, in: Capsule())
                        .foregroundStyle(.secondary)
                }
                if !item.bookmarksMs.isEmpty {
                    Image(systemName: "bookmark.fill")
                        .font(.caption2)
                        .foregroundStyle(TrailStyle.accent)
                }
                Spacer()
                Text(statusBadge(item))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(item.transcriptionState == "failed" ? Color.red : TrailStyle.forest)
            }

            if let chinese = item.previewText?.nonBlank {
                Text(chinese)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                Text(status(item))
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
            }

            if let english = item.previewEnglish?.nonBlank {
                Text(english)
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                    .lineLimit(2)
            } else if item.previewText?.nonBlank != nil {
                Text(status(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func statusBadge(_ item: WatchRecordingItem) -> String {
        if item.localPendingUpload { return "待传 Mac" }
        if item.canOpenTranscript {
            switch item.translationState {
            case "running": return "翻译中"
            case "failed": return "仅原话"
            case "completed": return "双语"
            default: return "已转写"
            }
        }
        switch item.transcriptionState {
        case "running": return "转写中"
        case "failed": return "点此重试"
        default: return "排队中"
        }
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

    private var detailTitle: String {
        guard let item = store.activeRecordingItem else {
            return "录音对话"
        }
        let date = Date(timeIntervalSince1970: Double(item.createdAtMs) / 1000)
        return date.formatted(.dateTime.month().day().hour().minute())
    }

    private var detail: some View {
        ScrollViewReader { proxy in
            List {
                if let notice = store.detailNotice {
                    Button {
                        if let id = store.openedFileID { store.send(.selectRecording(id)) }
                    } label: {
                        Label(notice, systemImage: "arrow.clockwise")
                            .font(.subheadline)
                    }
                }

                if selectedCount > 0 {
                    selectionPreviewStrip(proxy: proxy)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else if store.savedStudyID != nil, !dismissSavedBanner {
                    savedBanner
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if let doc = store.activeTranscript {
                    if max(0, doc.segmentEndMs - doc.segmentStartMs) > 0 || !doc.units.isEmpty {
                        transcriptSummaryHeader(doc)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    if let message = translationMessage(doc) {
                        Label(message, systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if doc.units.isEmpty {
                        ContentUnavailableView("没有识别到说话声", systemImage: "waveform")
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(doc.units) { unit in
                        transcriptRow(unit)
                            .id(unit.unitId)
                    }
                } else if store.detailNotice == nil {
                    ProgressView("正在读取对话…")
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(TrailStyle.paper)
            .navigationTitle(detailTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selectedCount > 0 {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            store.send(.clearSelection)
                        } label: {
                            Label("取消选句", systemImage: "xmark")
                        }
                        .disabled(store.isSubmitting)
                    }

                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showsOptions = true
                        } label: {
                            Label("讲解选项", systemImage: "slider.horizontal.3")
                        }
                        .disabled(store.isSubmitting)
                    }
                    .visibilityPriority(.high)

                    ToolbarItem(placement: .topBarPinnedTrailing) {
                        Button {
                            store.send(.submitSelection)
                        } label: {
                            if store.isSubmitting {
                                ProgressView()
                            } else {
                                Label("讲解", systemImage: "sparkles")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .badge(selectedCount)
                        .disabled(store.isSubmitting)
                        .accessibilityLabel("讲解已选的 \(selectedCount) 句")
                        .accessibilityIdentifier("submit-watch-selection")
                    }
                    .visibilityPriority(.high)
                }

                ToolbarOverflowMenu {
                    if !store.bookmarkedUnits.isEmpty {
                        Menu("跳到标记", systemImage: "bookmark") {
                            ForEach(store.bookmarkedUnits) { unit in
                                Button("\(Self.time(unit.startMs))  \(unit.text)") {
                                    proxy.scrollTo(unit.unitId, anchor: .top)
                                }
                            }
                        }
                    }

                    Button {
                        store.send(.openVocabulary)
                    } label: {
                        Label("日常词表", systemImage: "character.book.closed")
                    }

                    if store.activeTranscript?.units.isEmpty == false {
                        Button {
                            store.send(.retranslateCurrentTranscript)
                        } label: {
                            Label("重新翻译", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(store.isTranslationRunning || store.isRetranslating)
                    }

                    if store.activeRecordingItem?.hasLocalFileOnMac == true {
                        Button {
                            confirmsTranscription = true
                        } label: {
                            Label("重新转写", systemImage: "waveform")
                        }
                    }
                }
            }
            .confirmationDialog("重新从录音识别文字？", isPresented: $confirmsTranscription) {
                Button("重新转写") {
                    if let id = store.openedFileID { store.send(.retryTranscription(id)) }
                }
            }
        }
    }

    @ViewBuilder
    private func transcriptSummaryHeader(_ doc: WatchTranscriptDocument) -> some View {
        let durationMs = max(0, doc.segmentEndMs - doc.segmentStartMs)
        let unitCount = doc.units.count
        if durationMs > 0 || unitCount > 0 {
            HStack(spacing: 8) {
                if durationMs > 0 {
                    Label(Self.time(durationMs), systemImage: "clock")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if unitCount > 0 {
                    Text("共 \(unitCount) 句 · 点句可选，点相邻句可连选")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private func selectionPreviewStrip(proxy: ScrollViewProxy) -> some View {
        let first = store.selectedUnits.first
        let previewText = store.mergedIdiomaticEnglish ?? store.mergedSelectedText
        return Button {
            if let unitId = first?.unitId {
                withAnimation {
                    proxy.scrollTo(unitId, anchor: .center)
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(TrailStyle.accent)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("已选 \(selectedCount) 句")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TrailStyle.forest)
                        if let first {
                            Text(Self.time(first.startMs))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text("点此处定位 · 点相邻句可连选")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !previewText.isEmpty {
                        Text(previewText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(TrailStyle.ink)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.and.down.text.horizontal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(TrailStyle.accent.opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
    }

    private var savedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(TrailStyle.forest)
            Text("已加入学习列表")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(TrailStyle.ink)
            Spacer()
            Button("查看讲解") {
                store.send(.openSavedStudy)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            Button {
                dismissSavedBanner = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func translationMessage(_ doc: WatchTranscriptDocument) -> String? {
        if store.isTranslationRunning || store.isRetranslating { return "正在翻译整段对话，可以先读原话。" }
        if doc.translationState == "failed" { return "翻译失败。可在右上角菜单重新翻译。" }
        if doc.translationState == nil, !doc.units.isEmpty { return "已转写，暂无英文。" }
        return nil
    }

    private func transcriptRow(_ unit: WatchTranscriptUnit) -> some View {
        let selected = (store.selectedStartIndex ?? Int.max) <= unit.index && unit.index <= (store.selectedEndIndex ?? -1)
        let hasEnglish = (unit.idiomaticEnglish?.nonBlank != nil) && unit.idiomaticEnglish != unit.text
        return Button {
            store.send(.tapUnit(unit.index))
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .center, spacing: 6) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(selected ? TrailStyle.accent : Color.secondary.opacity(0.42))
                    Text(Self.time(unit.startMs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if unit.nearBookmark {
                        Image(systemName: "bookmark.fill")
                            .font(.caption2)
                            .foregroundStyle(TrailStyle.accent)
                    }
                }
                .frame(width: 42)

                VStack(alignment: .leading, spacing: 5) {
                    if let speaker = unit.speakerLabel?.nonBlank {
                        Text(speaker)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(TrailStyle.accent)
                    }

                    Text(unit.text)
                        .font(hasEnglish ? .subheadline : .body)
                        .foregroundStyle(hasEnglish ? .secondary : TrailStyle.ink)
                        .multilineTextAlignment(.leading)

                    if let english = unit.idiomaticEnglish?.nonBlank, english != unit.text {
                        Text(english)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(TrailStyle.ink)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(
            ZStack(alignment: .leading) {
                selected ? TrailStyle.selectionFill : TrailStyle.surface
                if selected {
                    Rectangle()
                        .fill(TrailStyle.accent)
                        .frame(width: 4)
                }
            }
        )
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("transcript-unit-\(unit.index)")
    }

    private var selectionOptions: some View {
        NavigationStack {
            Form {
                Section("选中的原话") {
                    Text(store.mergedSelectedText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let english = store.mergedIdiomaticEnglish {
                        Text(english)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(TrailStyle.ink)
                    }
                }
                Picker("讲解方式", selection: Binding(get: { store.mode }, set: { store.send(.selectMode($0)) })) {
                    ForEach(StudyMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                TextField("想问什么？（选填）", text: $store.question, axis: .vertical)
                    .lineLimit(2...5)
                if let context = store.surroundingContextText {
                    DisclosureGroup("随讲解附上的对话") { Text(context).font(.subheadline) }
                }
            }
            .navigationTitle("讲解选项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        showsOptions = false
                    } label: {
                        Label("完成", systemImage: "checkmark")
                    }
                }
            }
        }
        .tint(TrailStyle.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private static func time(_ milliseconds: Int64) -> String {
        let seconds = max(0, milliseconds / 1000)
        return String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
    }
}

#Preview("对话外屏 (Compact)") {
    let units = [
        WatchTranscriptUnit(unitId: "u1", index: 0, startMs: 0, endMs: 4000, text: "这是什么呀？", idiomaticEnglish: "What's this?", speakerLabel: nil, engineScore: nil, nearBookmark: false),
        WatchTranscriptUnit(unitId: "u2", index: 1, startMs: 31000, endMs: 34000, text: "这个是正方形，Square。", idiomaticEnglish: "It's a square. Square.", speakerLabel: nil, engineScore: nil, nearBookmark: true),
        WatchTranscriptUnit(unitId: "u3", index: 2, startMs: 34000, endMs: 37000, text: "Square，你会说的吧？", idiomaticEnglish: "You can say 'square,' can't you?", speakerLabel: nil, engineScore: nil, nearBookmark: false),
    ]
    let item = WatchRecordingItem(
        fileId: "demo-1", sessionId: "s1", byteCount: 12000, createdAtMs: 1_796_182_440_000,
        segmentStartMs: 0, segmentEndMs: 42000, bookmarksMs: [31000], localPendingUpload: false,
        hasLocalFileOnMac: true, macState: "completed", transcriptionState: "completed",
        translationState: "completed", latestTranscriptVersion: 1,
        previewText: "这个是正方形，Square。", previewEnglish: "It's a square. Square.", error: nil
    )
    let doc = WatchTranscriptDocument(
        fileId: "demo-1", transcriptVersion: 1, recordingSessionId: "s1",
        segmentStartMs: 0, segmentEndMs: 42000, bookmarksMs: [31000],
        asrEngine: "whisper", asrVersion: "1", translationState: "completed", units: units
    )
    return WatchRecordingsView(
        store: Store(initialState: WatchRecordingsFeature.State(
            recordings: [item],
            openedFileID: "demo-1",
            activeTranscript: doc,
            selectedStartIndex: 1,
            selectedEndIndex: 1
        )) {
            WatchRecordingsFeature()
        }
    )
    .environment(\.horizontalSizeClass, .compact)
}

#Preview("对话内屏分栏 (Regular)") {
    let units = [
        WatchTranscriptUnit(unitId: "u1", index: 0, startMs: 0, endMs: 4000, text: "这是什么呀？", idiomaticEnglish: "What's this?", speakerLabel: nil, engineScore: nil, nearBookmark: false),
        WatchTranscriptUnit(unitId: "u2", index: 1, startMs: 31000, endMs: 34000, text: "这个是正方形，Square。", idiomaticEnglish: "It's a square. Square.", speakerLabel: nil, engineScore: nil, nearBookmark: true),
    ]
    let item = WatchRecordingItem(
        fileId: "demo-1", sessionId: "s1", byteCount: 12000, createdAtMs: 1_796_182_440_000,
        segmentStartMs: 0, segmentEndMs: 42000, bookmarksMs: [31000], localPendingUpload: false,
        hasLocalFileOnMac: true, macState: "completed", transcriptionState: "completed",
        translationState: "completed", latestTranscriptVersion: 1,
        previewText: "这个是正方形，Square。", previewEnglish: "It's a square. Square.", error: nil
    )
    let doc = WatchTranscriptDocument(
        fileId: "demo-1", transcriptVersion: 1, recordingSessionId: "s1",
        segmentStartMs: 0, segmentEndMs: 42000, bookmarksMs: [31000],
        asrEngine: "whisper", asrVersion: "1", translationState: "completed", units: units
    )
    return WatchRecordingsView(
        store: Store(initialState: WatchRecordingsFeature.State(
            recordings: [item],
            openedFileID: "demo-1",
            activeTranscript: doc,
            selectedStartIndex: 1,
            selectedEndIndex: 1
        )) {
            WatchRecordingsFeature()
        }
    )
    .environment(\.horizontalSizeClass, .regular)
}
