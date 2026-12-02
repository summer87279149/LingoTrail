import AppIntents
import ComposableArchitecture
import CryptoKit
import Foundation
import SwiftUI
import TrailData
import TrailDomain

@MainActor
public struct TrailRootView: View {
    private static let applicationStore = Store(initialState: LibraryFeature.State()) { LibraryFeature() }
    @Bindable private var store: StoreOf<LibraryFeature>
    @Environment(\.scenePhase) private var scenePhase

    public init() {
        self.store = Self.applicationStore
    }

    init(store: StoreOf<LibraryFeature>) {
        self.store = store
    }

    public static func activateBackgroundBridges() {
        LiveStudyClient.activateWatchBridge()
    }

    public static func askAboutSelection(question: String?) async -> String {
        await applicationStore.send(.shortcut(question)).finish()
        return applicationStore.shortcutResult ?? "请打开 LingoTrail 查看。"
    }

    public static func openSiriStudy(_ id: String) {
        applicationStore.send(.openSiriStudy(id))
    }

    @available(iOS 27.3, macOS 27.3, *)
    public static func askAboutSiriSelection(_ target: SiriStudyTarget, question: String?) async throws -> SiriStudy.Answer? {
        if target.id.hasPrefix("selection:") {
            guard let capture = applicationStore.capture, !capture.isRecognizing,
                  target.id == selectionID(photo: capture.requestId, text: capture.text, context: capture.context),
                  let original = capture.text.nonBlank else { return nil }
            return try await SiriStudy.ask(original: original, context: capture.context.nonBlank,
                                          question: question?.nonBlank ?? capture.question.nonBlank)
        }
        let diskStudies = await LiveStudyClient.siriRecentStudies(limit: 200)
        let merged = Self.mergedActiveStudies(memoryStudies: applicationStore.studies, diskStudies: diskStudies)
        guard let item = merged.first(where: { $0.id == target.id }) else {
            return nil
        }
        if let q = question?.nonBlank,
           let snapshot = item.snapshot,
           let currentVer = snapshot.currentInput?.version,
           let lastAssistant = snapshot.messages
               .filter({ $0.role == "assistant" && $0.generationStatus == "completed" && $0.inputVersion == currentVer })
               .max(by: { $0.messageIndex < $1.messageIndex }) {
            return try await SiriStudy.followUp(event: item.id, message: lastAssistant.id, question: q)
        }
        guard let original = item.latestInput.selectedText.nonBlank else { return nil }
        return try await SiriStudy.ask(
            original: original,
            context: item.latestInput.contextText?.nonBlank,
            sourceTitle: item.latestInput.sourceTitle?.nonBlank,
            question: question?.nonBlank ?? item.question?.nonBlank
        )
    }

    @available(iOS 27.3, macOS 27.3, *)
    static func siriTargets(_ ids: [String]) async -> [SiriStudyTarget] {
        let diskStudies = await LiveStudyClient.siriRecentStudies(limit: 200)
        let all = Self.resolveSiriTargets(
            capture: applicationStore.capture,
            memoryStudies: applicationStore.studies,
            diskStudies: diskStudies
        )
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    @available(iOS 27.3, macOS 27.3, *)
    static func siriMatchingTargets(_ query: String) async -> [SiriStudyTarget] {
        let diskStudies = await LiveStudyClient.siriRecentStudies(limit: 100)
        let all = Self.resolveSiriTargets(
            capture: applicationStore.capture,
            memoryStudies: applicationStore.studies,
            diskStudies: diskStudies
        )
        guard let needle = query.nonBlank?.lowercased() else {
            return Array(all.prefix(20))
        }
        return Array(all.filter { target in
            target.selectedText.lowercased().contains(needle)
                || (target.contextText?.lowercased().contains(needle) == true)
                || (target.sourceTitle?.lowercased().contains(needle) == true)
                || (target.question?.lowercased().contains(needle) == true)
        }.prefix(25))
    }

    @available(iOS 27.3, macOS 27.3, *)
    static func siriSuggestedTargets() async -> [SiriStudyTarget] {
        let diskStudies = await LiveStudyClient.siriRecentStudies(limit: 20)
        return Array(Self.resolveSiriTargets(
            capture: applicationStore.capture,
            memoryStudies: applicationStore.studies,
            diskStudies: diskStudies
        ).prefix(20))
    }

    @available(iOS 27.3, macOS 27.3, *)
    static func siriAllTargets() async -> [SiriStudyTarget] {
        let diskStudies = await LiveStudyClient.siriRecentStudies(limit: 50)
        return Array(Self.resolveSiriTargets(
            capture: applicationStore.capture,
            memoryStudies: applicationStore.studies,
            diskStudies: diskStudies
        ).prefix(50))
    }

    static func mergedActiveStudies(memoryStudies: [LocalStudy], diskStudies: [LocalStudy]) -> [LocalStudy] {
        var result: [LocalStudy] = []
        var seen: Set<String> = []
        for item in memoryStudies where !item.isDiscarded {
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        for item in diskStudies where !item.isDiscarded {
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }

    @available(iOS 27.3, macOS 27.3, *)
    static func resolveSiriTargets(
        capture: CaptureFeature.State?,
        memoryStudies: [LocalStudy],
        diskStudies: [LocalStudy]
    ) -> [SiriStudyTarget] {
        var targets: [SiriStudyTarget] = []
        if let capture,
           let cid = selectionID(photo: capture.requestId, text: capture.text, context: capture.context) {
            targets.append(SiriStudyTarget(
                id: cid,
                selectedText: capture.text,
                contextText: capture.context.nonBlank,
                sourceTitle: nil,
                question: capture.question.nonBlank,
                sourceKind: "selection"
            ))
        }
        for item in mergedActiveStudies(memoryStudies: memoryStudies, diskStudies: diskStudies) {
            targets.append(SiriStudyTarget(
                id: item.id,
                selectedText: item.latestInput.selectedText,
                contextText: item.latestInput.contextText?.nonBlank,
                sourceTitle: item.latestInput.sourceTitle?.nonBlank,
                question: item.question?.nonBlank,
                sourceKind: "record"
            ))
        }
        return targets
    }

    private static func selectionID(photo: UUID?, text: String, context: String) -> String? {
        guard let photo, text.nonBlank != nil else { return nil }
        let bytes = Data((text + "\0" + context).utf8)
        let fingerprint = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return "selection:" + photo.uuidString + ":" + fingerprint
    }

    public var body: some View {
        TabView(selection: $store.selectedTab) {
            Tab("学习", systemImage: "text.book.closed.fill", value: LibraryFeature.AppTab.studies) {
                studiesTab
            }

            Tab("录音", systemImage: "waveform", value: LibraryFeature.AppTab.recordings) {
                WatchRecordingsView(store: store.scope(state: \.watchTab, action: \.watchTab))
            }

            Tab("词库", systemImage: "books.vertical.fill", value: LibraryFeature.AppTab.vocabulary) {
                VocabularyLibraryView(store: store.scope(state: \.vocabularyTab, action: \.vocabularyTab))
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(TrailStyle.accent)
        .fullScreenCover(item: $store.scope(state: \.capture, action: \.capture)) { capture in
            captureWithSiriContext(capture)
        }
        .sheet(item: $store.scope(state: \.settings, action: \.settings)) { settingsStore in
            SettingsView(store: settingsStore)
        }
        .alert("学习记录", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.send(.clearError) } })) {
            Button("好") {}
        } message: {
            Text(store.error ?? "")
        }
        .task(id: scenePhase == .active) {
            if scenePhase == .active { await store.send(.start).finish() }
        }
    }

    private var studiesTab: some View {
        let selectionBinding = Binding<String?>(
            get: { store.selectedStudyID },
            set: { store.send(.selectStudy($0)) }
        )
        return NavigationSplitView {
            List(selection: selectionBinding) {
                if store.searchQuery.trimmed.isEmpty,
                   !store.showDiscarded,
                   let latest = store.recordingList.first {
                    Section {
                        latestRecordingCard(latest)
                    } header: {
                        Text("手表近况")
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                Section {
                    sourceFilterBar
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    let items = store.filteredStudies
                    if store.isLoading && store.studies.isEmpty {
                        ProgressView("正在读取学习记录…")
                            .frame(maxWidth: .infinity, minHeight: 88)
                            .listRowBackground(Color.clear)
                    } else if items.isEmpty {
                        emptyStudiesCard
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } else {
                        ForEach(items) { item in
                            studyRow(item)
                                .tag(item.id)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    if item.isDiscarded {
                                        Button {
                                            store.send(.change(item.id, .init(type: .restore)))
                                        } label: {
                                            Label("恢复", systemImage: "arrow.uturn.backward")
                                        }
                                        .tint(TrailStyle.accent)
                                    } else {
                                        Button(role: .destructive) {
                                            store.send(.change(item.id, .init(type: .discard)))
                                        } label: {
                                            Label("放弃", systemImage: "eye.slash")
                                        }
                                    }
                                }
                        }
                    }
                } header: {
                    Text(store.showDiscarded ? "已放弃的学习" : "最近学习")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(TrailStyle.paper)
            .navigationTitle(store.showDiscarded ? "已放弃" : "学习")
            .searchable(text: $store.searchQuery, prompt: "搜原句、来源或问题")
            .toolbar {
                if store.showDiscarded {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("返回学习列表") {
                            store.send(.binding(.set(\.showDiscarded, false)))
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.send(.openSettings)
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                    .accessibilityLabel(store.modelSettings.map { "后端设置，当前为 \($0.toolbarBadgeTitle)" } ?? "后端设置")
                    .accessibilityIdentifier("open-model-settings")
                }
                .visibilityPriority(.high)

                ToolbarOverflowMenu {
                    if !store.showDiscarded {
                        Button {
                            store.send(.binding(.set(\.showDiscarded, true)))
                        } label: {
                            Label("查看已放弃", systemImage: "eye.slash")
                        }
                    }

                    Button {
                        store.send(.connectAutomatically)
                        store.send(.flush(force: true))
                        store.send(.reload)
                    } label: {
                        Label("立即同步", systemImage: "arrow.clockwise")
                    }
                }
            }
            .refreshable {
                await store.send(.connectAutomatically).finish()
                await store.send(.reloadModelSettings).finish()
                await store.send(.flush(force: true)).finish()
                await store.send(.reload).finish()
            }
            .overlay(alignment: .bottomTrailing) {
                FloatingCameraButton {
                    store.send(.openCapture)
                }
                .padding(.trailing, 20)
                .padding(.bottom, 16)
            }
        } detail: {
            if let id = store.selectedStudyID,
               let item = store.studies.first(where: { $0.id == id && $0.isDiscarded == store.showDiscarded }) {
                if #available(iOS 27.3, macOS 27.3, *) {
                    StudyDetailView(item: item, isPaired: store.mac != nil, store: store)
                        .appEntityIdentifier(EntityIdentifier(for: SiriStudyTarget.self, identifier: item.id))
                } else {
                    StudyDetailView(item: item, isPaired: store.mac != nil, store: store)
                }
            } else {
                ContentUnavailableView {
                    Label(
                        store.filteredStudies.isEmpty
                            ? (store.showDiscarded ? "暂无可查看的记录" : "学习记录")
                            : "选择一条学习记录",
                        systemImage: "text.book.closed"
                    )
                } description: {
                    if store.filteredStudies.isEmpty {
                        if !store.searchQuery.trimmed.isEmpty || store.sourceFilter != .all {
                            Text("换个关键词，或切换来源筛选试试。")
                        } else if store.showDiscarded {
                            Text("放弃的记录会出现在这里，可以随时恢复。")
                        }
                    } else {
                        Text(store.showDiscarded ? "打开一条记录查看，也可以从列表恢复。" : "打开一条记录查看讲解。")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(TrailStyle.paper)
            }
        }
    }

    private var sourceFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LibraryFeature.StudySourceFilter.allCases) { filter in
                    let isSelected = store.sourceFilter == filter
                    Button {
                        store.send(.binding(.set(\.sourceFilter, filter)))
                    } label: {
                        Text(filter.title)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? TrailStyle.primaryActionFill : TrailStyle.surface,
                                in: Capsule()
                            )
                            .overlay {
                                if !isSelected {
                                    Capsule().strokeBorder(Color(uiColor: .separator).opacity(0.45), lineWidth: 1)
                                }
                            }
                            .foregroundStyle(isSelected ? Color.white : TrailStyle.ink)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var emptyStudiesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.searchQuery.trimmed.isEmpty || store.sourceFilter != .all {
                Text("没有匹配的学习记录")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Text("换个关键词，或切换来源筛选试试。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(store.showDiscarded ? "还没有放弃的学习" : "这里会显示你的提问")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                if !store.showDiscarded {
                    Text("Mac 离线时，照片和问题会先留在手机里。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .trailCard()
    }

    @ViewBuilder
    private func captureWithSiriContext(_ capture: StoreOf<CaptureFeature>) -> some View {
        if #available(iOS 27.3, macOS 27.3, *),
           let id = Self.selectionID(photo: capture.requestId, text: capture.text, context: capture.context) {
            CaptureView(store: capture)
                .appEntityIdentifier(EntityIdentifier(for: SiriStudyTarget.self, identifier: id))
        } else {
            CaptureView(store: capture)
        }
    }

    private func latestRecordingCard(_ latest: WatchRecordingItem) -> some View {
        Button {
            if latest.canOpenTranscript {
                store.send(.openWatchRecording(latest.fileId))
            } else {
                store.send(.openWatchRecordings)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "waveform")
                    .font(.title3.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .foregroundStyle(TrailStyle.forest)
                    .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(Date(timeIntervalSince1970: Double(latest.createdAtMs) / 1000), format: .dateTime.month().day().hour().minute())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("去录音")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(TrailStyle.accent)
                    }
                    if let chinese = latest.previewText?.nonBlank {
                        Text(chinese)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let english = latest.previewEnglish?.nonBlank {
                        Text(english)
                            .font(.headline)
                            .foregroundStyle(TrailStyle.ink)
                            .lineLimit(1)
                    } else if latest.previewText?.nonBlank == nil {
                        Text("查看最近手表录音")
                            .font(.headline)
                            .foregroundStyle(TrailStyle.ink)
                    }
                }
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailCard()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("open-latest-recording")
    }

    private func studyRow(_ item: LocalStudy) -> some View {
        let iconName: String = switch item.resolvedSource {
        case "watch": "waveform"
        case "siri": "sparkles"
        default: "text.below.photo"
        }
        let sourceTitle: String = switch item.resolvedSource {
        case "watch": "手表"
        case "siri": "Siri"
        default: "拍照"
        }
        return HStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 36, height: 36)
                .foregroundStyle(TrailStyle.forest)
                .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayText)
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(sourceTitle)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(TrailStyle.accentSoft, in: Capsule())
                        .foregroundStyle(TrailStyle.forest)

                    if item.commands.contains(where: { $0.state == "needs_attention" }) {
                        Text("需要处理").font(.caption).foregroundStyle(.red)
                    } else if item.revision == nil {
                        Text("已暂存，等待 Mac").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(Date(timeIntervalSince1970: Double(item.createdAtMs) / 1_000), format: .dateTime.month().day())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }
}

#Preview("外屏窄屏 (Compact)") {
    TrailRootView(
        store: Store(initialState: LibraryFeature.State(
            studies: [],
            isLoading: false
        )) {
            LibraryFeature()
        }
    )
    .environment(\.horizontalSizeClass, .compact)
}

#Preview("内屏宽屏 (Regular)") {
    TrailRootView(
        store: Store(initialState: LibraryFeature.State(
            studies: [],
            isLoading: false
        )) {
            LibraryFeature()
        }
    )
    .environment(\.horizontalSizeClass, .regular)
}
