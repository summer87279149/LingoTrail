import ComposableArchitecture
import SwiftUI
import TrailDomain
import UniformTypeIdentifiers

struct WatchRecordingsView: View {
    @Bindable var store: StoreOf<WatchRecordingsFeature>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let doc = store.activeTranscript {
                        transcriptContent(doc)
                    } else {
                        recordingsList
                    }
                }
                .frame(maxWidth: 650)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(TrailStyle.paper)
            .navigationTitle(store.activeTranscript == nil ? "日常对话录音" : "双语生活对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.activeTranscript != nil {
                        Button("返回列表") {
                            store.send(.closeTranscript)
                        }
                        .accessibilityIdentifier("back-to-watch-recordings")
                    } else {
                        Button("关闭") { dismiss() }
                            .accessibilityIdentifier("close-watch-recordings")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        store.send(.openVocabulary)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "character.book.closed")
                            Text(store.vocabulary.isEmpty ? "日常词表" : "日常词表 (\(store.vocabulary.count))")
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .accessibilityIdentifier("open-watch-vocabulary")

                    if store.activeTranscript == nil {
                        Button {
                            store.send(.refresh)
                        } label: {
                            Label("刷新", systemImage: "arrow.clockwise")
                        }
                        .accessibilityIdentifier("refresh-watch-recordings")
                    }
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { store.isVocabularyPresented },
                    set: { if !$0 { store.send(.closeVocabulary) } }
                )
            ) {
                WatchVocabularySheet(store: store)
            }
            .alert(
                "日常对话录音",
                isPresented: Binding(
                    get: { store.error != nil },
                    set: { if !$0 { store.send(.clearError) } }
                )
            ) {
                Button("好") {}
            } message: {
                Text(store.error ?? "")
            }
            .task {
                await store.send(.task).finish()
            }
        }
        .tint(TrailStyle.accent)
    }

    // MARK: - Recordings List

    @ViewBuilder
    private var recordingsList: some View {
        overviewHintCard

        if store.isLoading && store.recordings.isEmpty {
            ProgressView("正在读取日常对话记录…")
                .frame(maxWidth: .infinity, minHeight: 120)
        } else if store.recordings.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("还没有收到手表日常录音")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Text("在 Apple Watch 打开 LingoTrail 点「开始录音」（几秒后自动全黑省电）。录下与家人或宝宝的日常交流后，手机会自动发给家里 Mac 结合上下文翻成地道生活英语并长期保存。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailCard()
        } else {
            LazyVStack(spacing: 12) {
                ForEach(store.recordings) { rec in
                    recordingRow(rec)
                }
            }
        }
    }

    private var overviewHintCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "person.2.wave.2.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(TrailStyle.forest)
                .frame(width: 34, height: 34)
                .background(TrailStyle.lime.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                Text("结合上下文转地道生活口语 · 整段长期保存")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(TrailStyle.ink)
                Text("可在右上角「日常词表」上传宝宝小名、家人称呼或日常词汇，减少语音听错。打开任意对话通读两行对照，点选想重点记的句子才进英语主库。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .trailCard()
    }

    private func recordingRow(_ rec: WatchRecordingItem) -> some View {
        Button {
            if rec.canOpenTranscript {
                store.send(.selectRecording(rec.fileId))
            } else if rec.transcriptionState == "failed" {
                store.send(.retryTranscription(rec.fileId))
            } else {
                store.send(.refresh)
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: rec.canOpenTranscript ? "bubble.left.and.text.bubble.right.fill" : "applewatch.radiowaves.left.and.right")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .foregroundStyle(TrailStyle.accent)
                        .background(TrailStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(Date(timeIntervalSince1970: Double(rec.createdAtMs) / 1000.0), format: .dateTime.month().day().hour().minute())
                                .font(.headline)
                                .foregroundStyle(TrailStyle.ink)
                            if !rec.bookmarksMs.isEmpty {
                                Label("\(rec.bookmarksMs.count) 个打点", systemImage: "bookmark.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                        }
                        Text(statusSubtitle(rec))
                            .font(.caption)
                            .foregroundStyle(rec.error != nil ? .red : .secondary)
                    }

                    Spacer(minLength: 8)

                    if store.loadingTranscriptFileId == rec.fileId {
                        ProgressView()
                    } else if rec.canOpenTranscript {
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }

                if let previewSource = rec.previewText?.nonBlank {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(previewSource)
                            .font(.subheadline)
                            .foregroundStyle(TrailStyle.ink)
                            .lineLimit(1)
                        if let previewEng = rec.previewEnglish?.nonBlank {
                            Text(previewEng)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(TrailStyle.forest)
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 50)
                }
            }
            .trailCard()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("watch-recording-\(rec.fileId)")
    }

    private func statusSubtitle(_ rec: WatchRecordingItem) -> String {
        if rec.localPendingUpload {
            return "已保存在手机，等待连接 Mac 转写与翻译"
        }
        if rec.canOpenTranscript {
            switch rec.translationState {
            case "running":
                return "已识别文字 · 正在结合整段上下文翻成地道生活英语…"
            case "completed":
                return "已生成两行地道口语对话（长期保留） · 点此查看"
            case "failed":
                return "已完成语音转文字（口语转译可点进重跑）"
            default:
                return "已完成转写 · 点此查看对话"
            }
        }
        switch rec.transcriptionState {
        case "queued", "running":
            return "Mac 正在用本地 Whisper 结合日常词表转写…"
        case "failed":
            return "转写未完成（\(rec.error ?? "可重试")） · 点此重新转写"
        default:
            return "已上传到 Mac，等待转写"
        }
    }

    // MARK: - Bilingual Dialogue Script & Study Selection View

    @ViewBuilder
    private func transcriptContent(_ doc: WatchTranscriptDocument) -> some View {
        if doc.units.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("这段录音没有识别出清晰的日常对话")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Text("环境静音或无语音时不会自动创建空记录。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailCard()
        } else {
            translationStatusBanner(doc)
            selectionComposerCard(doc)

            if !store.bookmarkedUnits.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label("手表打点附近优先", systemImage: "bookmark.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    ForEach(store.bookmarkedUnits) { unit in
                        unitCard(unit, inBookmarkSection: true)
                    }
                }
                .accessibilityIdentifier("bookmarked-units-section")
            }

            LazyVStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("整段生活对话（两行对照 · 点句子可选中）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                ForEach(doc.units) { unit in
                    unitCard(unit, inBookmarkSection: false)
                }
            }
        }
    }

    @ViewBuilder
    private func translationStatusBanner(_ doc: WatchTranscriptDocument) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.isTranslationRunning || store.isRetranslating {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在结合整段上下文与你的日常词表，把每句话翻成地道生活口语…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if doc.translationState == "failed" {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("上下文口语转译暂未完成（已保留语音识别原话，可点下方按钮重试）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    store.send(.retranslateCurrentTranscript)
                } label: {
                    Label("用最新词表重译口语", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .disabled(store.isRetranslating || store.isTranslationRunning)
                .accessibilityIdentifier("retranslate-watch-dialogue")

                if store.activeRecordingItem?.hasLocalFileOnMac == true {
                    Button {
                        store.send(.retryTranscription(doc.fileId))
                    } label: {
                        Label("重跑语音识别", systemImage: "waveform")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("retry-watch-asr")
                }

                Spacer()
            }
        }
    }

    private func selectionComposerCard(_ doc: WatchTranscriptDocument) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("点选句子存入英语主库深讲")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TrailStyle.accent)
                Spacer()
                Text("v\(doc.transcriptVersion) · 长期保存")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(store.mergedSelectedText.nonBlank ?? "请点选下方想深入学习的一句或多句连续对话")
                    .font(.system(.body, design: .serif).weight(.medium))
                    .foregroundStyle(TrailStyle.ink)
                    .accessibilityIdentifier("watch-selected-preview")

                if let eng = store.mergedIdiomaticEnglish, eng != store.mergedSelectedText {
                    Text(eng)
                        .font(.system(.title3, design: .serif).weight(.semibold))
                        .foregroundStyle(TrailStyle.forest)
                        .accessibilityIdentifier("watch-selected-english-preview")
                }
            }

            HStack(spacing: 10) {
                Button("+ 合并上一句") {
                    store.send(.mergePrevious)
                }
                .font(.caption.weight(.semibold))
                .disabled(!store.canMergePrevious)
                .accessibilityIdentifier("merge-prev-unit")

                Button("+ 合并下一句") {
                    store.send(.mergeNext)
                }
                .font(.caption.weight(.semibold))
                .disabled(!store.canMergeNext)
                .accessibilityIdentifier("merge-next-unit")

                if store.selectedUnits.count > 1 {
                    Button("只留首句") {
                        store.send(.resetSingleUnit)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("reset-single-unit")
                }
            }

            if let context = store.surroundingContextText {
                DisclosureGroup("自动附带相邻对话上下文") {
                    Text(context)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("学习模式")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(StudyMode.allCases) { mode in
                        Button {
                            store.send(.selectMode(mode))
                        } label: {
                            Text(mode.title)
                                .font(.subheadline.weight(store.mode == mode ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity)
                                .foregroundStyle(store.mode == mode ? .white : TrailStyle.ink)
                                .background(
                                    store.mode == mode ? TrailStyle.forest : TrailStyle.ink.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 10)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("watch-mode-\(mode.rawValue)")
                    }
                }
                Text(store.mode.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            TextField("补充你的具体问题（可不填）", text: $store.question, axis: .vertical)
                .lineLimit(1...3)
                .padding(10)
                .background(TrailStyle.paper, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("watch-question-field")

            Button {
                store.send(.submitSelection)
            } label: {
                if store.isSubmitting {
                    ProgressView()
                } else {
                    Text("存入英语主库并生成详细讲解")
                }
            }
            .buttonStyle(TrailPrimaryButton())
            .disabled(store.isSubmitting || store.mergedSelectedText.nonBlank == nil)
            .accessibilityIdentifier("submit-watch-selection")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .trailCard()
    }

    private func unitCard(_ unit: WatchTranscriptUnit, inBookmarkSection: Bool) -> some View {
        let isSelected: Bool = {
            guard let s = store.selectedStartIndex, let e = store.selectedEndIndex else { return false }
            return unit.index >= s && unit.index <= e
        }()

        return Button {
            store.send(.tapUnit(unit.index))
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(formatOffset(unit.startMs) + " – " + formatOffset(unit.endMs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if unit.nearBookmark {
                        Label("打点附近", systemImage: "bookmark.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    if let raw = unit.rawAsrText?.nonBlank, raw != unit.text {
                        Text("已纠错")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .foregroundStyle(TrailStyle.forest)
                            .background(TrailStyle.lime.opacity(0.5), in: Capsule())
                    }
                    if let speaker = unit.speakerLabel, !speaker.isEmpty {
                        Text(speaker)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(TrailStyle.accent)
                    }
                }

                // Line 1: 修好识别错字后的中文原话
                Text(unit.text)
                    .font(.body)
                    .foregroundStyle(TrailStyle.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)

                // Line 2: 结合前后文的地道生活英语
                if let eng = unit.idiomaticEnglish?.nonBlank {
                    Text(eng)
                        .font(.system(.body, design: .serif).weight(.semibold))
                        .foregroundStyle(TrailStyle.forest)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if store.isTranslationRunning {
                    Text("正在结合上下文生成地道生活英语…")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(14)
            .background(
                isSelected ? TrailStyle.lime.opacity(0.45) : TrailStyle.surface,
                in: RoundedRectangle(cornerRadius: 16)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(
                        isSelected ? TrailStyle.forest : TrailStyle.ink.opacity(0.09),
                        lineWidth: isSelected ? 2 : 1
                    )
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(
            inBookmarkSection
                ? "bookmark-unit-\(unit.index)"
                : "transcript-unit-\(unit.index)"
        )
    }

    private func formatOffset(_ ms: Int64) -> String {
        let secs = max(0, Int(ms / 1000))
        return String(format: "%02d:%02d", secs / 60, secs % 60)
    }
}

// MARK: - Daily Vocabulary Upload & Management Sheet

private struct WatchVocabularySheet: View {
    @Bindable var store: StoreOf<WatchRecordingsFeature>
    @State private var isFileImporterPresented = false
    @State private var isBulkPasteExpanded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("上传家人称呼、宝宝小名与日常词汇")
                            .font(.headline)
                            .foregroundStyle(TrailStyle.ink)
                        Text("Mac 用 Whisper 转文字时会优先匹配这些词，大模型结合上下文翻成地道英语时也会按这里的说明修正同音错字。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .trailCard()

                    // Single entry quick-add
                    VStack(alignment: .leading, spacing: 10) {
                        Text("添加单个日常词汇")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(TrailStyle.ink)

                        TextField("日常词或小名（如：兜兜、拍嗝、安抚奶嘴）", text: $store.newVocabTerm)
                            .padding(10)
                            .background(TrailStyle.paper, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityIdentifier("vocab-term-field")

                        TextField("说明或固定英文写法（可不填，如：宝宝小名，英文写 Doudou）", text: $store.newVocabNote)
                            .padding(10)
                            .background(TrailStyle.paper, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityIdentifier("vocab-note-field")

                        Button {
                            store.send(.addSingleVocabulary)
                        } label: {
                            if store.isSavingVocabulary {
                                ProgressView()
                            } else {
                                Text("保存词条")
                            }
                        }
                        .buttonStyle(TrailPrimaryButton())
                        .disabled(store.isSavingVocabulary || store.newVocabTerm.nonBlank == nil)
                        .accessibilityIdentifier("save-single-vocab")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .trailCard()

                    // File upload & multi-line bulk paste
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("批量上传日常词表")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(TrailStyle.ink)
                            Spacer()
                            Button {
                                isFileImporterPresented = true
                            } label: {
                                Label("从文件上传 (.txt/.csv)", systemImage: "square.and.arrow.up")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("upload-vocab-file")
                        }

                        DisclosureGroup("或多行批量粘贴（每行：词汇：说明）", isExpanded: $isBulkPasteExpanded) {
                            VStack(alignment: .leading, spacing: 10) {
                                TextField(
                                    "示例：\n兜兜：宝宝小名，英文写 Doudou\n拍嗝：给刚喝完奶的宝宝拍嗝\n绘本",
                                    text: $store.bulkVocabText,
                                    axis: .vertical
                                )
                                .lineLimit(4...10)
                                .padding(10)
                                .background(TrailStyle.paper, in: RoundedRectangle(cornerRadius: 10))
                                .accessibilityIdentifier("bulk-vocab-field")

                                Button("上传粘贴词表") {
                                    store.send(.uploadBulkVocabulary)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(TrailStyle.forest)
                                .disabled(store.isSavingVocabulary || store.bulkVocabText.nonBlank == nil)
                                .accessibilityIdentifier("submit-bulk-vocab")
                            }
                            .padding(.top, 8)
                        }
                        .font(.caption.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .trailCard()

                    // Existing entries list
                    VStack(alignment: .leading, spacing: 10) {
                        Text("已保存的日常词汇（\(store.vocabulary.count)）")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)

                        if store.vocabulary.isEmpty {
                            Text("还没有添加日常词汇。加上家里常说的小名、口头禅或育儿词后，后续录音识别会更准。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .trailCard()
                        } else {
                            ForEach(store.vocabulary) { item in
                                HStack(alignment: .center, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.term)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(TrailStyle.ink)
                                        if let note = item.note?.nonBlank {
                                            Text(note)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        store.send(.deleteVocabulary(item.id))
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.subheadline)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.red)
                                    .accessibilityIdentifier("delete-vocab-\(item.id)")
                                }
                                .padding(12)
                                .background(TrailStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(TrailStyle.paper)
            .navigationTitle("日常词汇表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        store.send(.closeVocabulary)
                    }
                    .accessibilityIdentifier("close-watch-vocabulary")
                }
            }
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: [.plainText, .commaSeparatedText, .utf8TabSeparatedText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed { url.stopAccessingSecurityScopedResource() }
                    }
                    if let data = try? Data(contentsOf: url),
                       let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
                        store.send(.importVocabularyFileText(text))
                    } else {
                        store.send(.failed("无法读取所选文本文件，请保存为 UTF-8 编码的 .txt 或 .csv 文件。"))
                    }
                case .failure(let err):
                    store.send(.failed(err.localizedDescription))
                }
            }
        }
    }
}
