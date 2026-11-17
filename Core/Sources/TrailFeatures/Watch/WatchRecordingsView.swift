import ComposableArchitecture
import SwiftUI
import TrailDomain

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
            .navigationTitle(store.activeTranscript == nil ? "手表录音" : "选择对话片段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.activeTranscript != nil {
                        Button("返回录音列表") {
                            store.send(.closeTranscript)
                        }
                        .accessibilityIdentifier("back-to-watch-recordings")
                    } else {
                        Button("关闭") { dismiss() }
                            .accessibilityIdentifier("close-watch-recordings")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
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
            .alert(
                "手表录音",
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
        if store.isLoading && store.recordings.isEmpty {
            ProgressView("正在检查手表录音…")
                .frame(maxWidth: .infinity, minHeight: 120)
        } else if store.recordings.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("还没有收到手表录音")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Text("在 Apple Watch 打开 LingoTrail 点「开始」录下对话。手机收到录音后会自动发给 Mac 用本地 Whisper 转写。")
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
            HStack(spacing: 12) {
                Image(systemName: rec.canOpenTranscript ? "waveform.badge.checkmark" : "applewatch.radiowaves.left.and.right")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .foregroundStyle(TrailStyle.accent)
                    .background(TrailStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 5) {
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

                if store.isLoadingTranscript {
                    ProgressView()
                } else if rec.canOpenTranscript {
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .trailCard()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("watch-recording-\(rec.fileId)")
    }

    private func statusSubtitle(_ rec: WatchRecordingItem) -> String {
        if rec.localPendingUpload {
            return "已保存在手机，等待连接 Mac 上传转写"
        }
        if rec.canOpenTranscript {
            return "Mac 已完成转写 · 点此挑选对话生成讲解"
        }
        switch rec.transcriptionState {
        case "queued", "running":
            return "Mac 正在用本地 Whisper 转写…"
        case "failed":
            return "转写未完成（\(rec.error ?? "可重试")） · 点此重新转写"
        default:
            return "已上传到 Mac，等待转写"
        }
    }

    // MARK: - Transcript Selection View

    @ViewBuilder
    private func transcriptContent(_ doc: WatchTranscriptDocument) -> some View {
        if doc.units.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("这段录音没有识别出清晰的英文或中文对话")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Text("环境静音或无语音时不会自动创建空记录。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailCard()
        } else {
            selectionComposerCard(doc)

            if !store.bookmarkedUnits.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label("打点附近优先", systemImage: "bookmark.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    ForEach(store.bookmarkedUnits) { unit in
                        unitCard(unit, inBookmarkSection: true)
                    }
                }
                .accessibilityIdentifier("bookmarked-units-section")
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("全部对话片段（点相邻句可合并）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(doc.units) { unit in
                    unitCard(unit, inBookmarkSection: false)
                }
            }
        }
    }

    private func selectionComposerCard(_ doc: WatchTranscriptDocument) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("已选对话")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TrailStyle.accent)
                Spacer()
                Text("版本 v\(doc.transcriptVersion) · \(doc.asrEngine)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text(store.mergedSelectedText.nonBlank ?? "请点选下方一句或多句连续对话")
                .font(.system(.title3, design: .serif).weight(.medium))
                .foregroundStyle(TrailStyle.ink)
                .accessibilityIdentifier("watch-selected-preview")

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
                DisclosureGroup("自动附带相邻前后文") {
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
                    Text("生成讲解并保存")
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
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(formatOffset(unit.startMs) + " – " + formatOffset(unit.endMs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if unit.nearBookmark {
                        Label("打点附近", systemImage: "bookmark.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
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
                Text(unit.text)
                    .font(.body)
                    .foregroundStyle(TrailStyle.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
