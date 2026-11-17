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
    @Bindable private var store = Self.applicationStore
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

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
        guard let item = applicationStore.studies.first(where: { $0.id == target.id && !$0.isDiscarded }) else {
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
            question: question?.nonBlank ?? item.question?.nonBlank
        )
    }

    @available(iOS 27.3, macOS 27.3, *)
    static func siriTargets(_ ids: [String]) -> [SiriStudyTarget] {
        let captureTarget: (String, SiriStudyTarget)? = applicationStore.capture.flatMap { capture in
            guard let cid = selectionID(photo: capture.requestId, text: capture.text, context: capture.context) else {
                return nil
            }
            return (cid, SiriStudyTarget(
                id: cid,
                selectedText: capture.text,
                contextText: capture.context.nonBlank,
                question: capture.question.nonBlank,
                sourceKind: "selection"
            ))
        }
        let studiesByID = Dictionary(
            uniqueKeysWithValues: applicationStore.studies.filter { !$0.isDiscarded }.map { ($0.id, $0) }
        )
        return ids.compactMap { id in
            if let captureTarget, captureTarget.0 == id {
                return captureTarget.1
            }
            guard let item = studiesByID[id] else { return nil }
            return SiriStudyTarget(
                id: item.id,
                selectedText: item.latestInput.selectedText,
                contextText: item.latestInput.contextText?.nonBlank,
                question: item.question?.nonBlank,
                sourceKind: "record"
            )
        }
    }

    private static func selectionID(photo: UUID?, text: String, context: String) -> String? {
        guard let photo, text.nonBlank != nil else { return nil }
        let bytes = Data((text + "\0" + context).utf8)
        let fingerprint = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return "selection:" + photo.uuidString + ":" + fingerprint
    }

    public var body: some View {
        NavigationStack(path: $store.navigation) {
            ScrollView {
                VStack(alignment: .leading, spacing: 25) {
                    collection
                }
                .frame(maxWidth: 650)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .background(TrailStyle.paper)
            .navigationTitle("LingoTrail")
            .safeAreaInset(edge: .bottom) {
                Button { store.send(.openCapture) } label: {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .frame(width: 68, height: 68)
                        .foregroundStyle(TrailStyle.forest)
                        .background(TrailStyle.lime, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("拍照")
                .accessibilityIdentifier("open-capture")
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        store.send(.openWatchRecordings)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "applewatch.radiowaves.left.and.right")
                            Text(store.watchRecordingCount > 0 ? "手表录音(\(store.watchRecordingCount))" : "手表录音")
                                .font(.subheadline)
                        }
                    }
                    .accessibilityIdentifier("open-watch-recordings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if store.mac == nil {
                        Button { store.send(.openConnection) } label: {
                            Label("Mac 状态", systemImage: "laptopcomputer")
                        }
                    }
                }
            }
            .navigationDestination(for: String.self) { id in
                if let item = store.studies.first(where: { $0.id == id }) {
                    if #available(iOS 27.3, macOS 27.3, *) {
                        StudyDetailView(item: item, isPaired: store.mac != nil, store: store)
                            .appEntityIdentifier(EntityIdentifier(for: SiriStudyTarget.self, identifier: item.id))
                    } else {
                        StudyDetailView(item: item, isPaired: store.mac != nil, store: store)
                    }
                }
            }
            .refreshable {
                await store.send(.flush(force: true)).finish()
                await store.send(.reload).finish()
            }
        }
        .tint(TrailStyle.accent)
        .fullScreenCover(item: $store.scope(state: \.capture, action: \.capture)) { capture in
            captureWithSiriContext(capture)
        }
        .sheet(item: $store.scope(state: \.connection, action: \.connection)) { connection in
            ConnectionView(store: connection)
        }
        .sheet(item: $store.scope(state: \.watchRecordings, action: \.watchRecordings)) { watchRecs in
            WatchRecordingsView(store: watchRecs)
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

    private var collection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(store.showDiscarded ? "已放弃" : "最近学习")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(TrailStyle.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(store.showDiscarded ? "返回学习列表" : "已放弃") {
                    store.send(.binding(.set(\.showDiscarded, !store.showDiscarded)))
                }
                .font(.subheadline)
                .frame(minHeight: 44)
            }
            let items = store.studies.filter {
                store.showDiscarded ? $0.isDiscarded : (!$0.isDiscarded && $0.snapshot?.event.status != "archived")
            }
            if store.isLoading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 80)
            } else if items.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text(store.showDiscarded ? "还没有放弃的学习" : "这里会显示你的提问")
                        .font(.headline)
                    if !store.showDiscarded {
                        Text("Mac 离线时，照片和问题会先留在手机里。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .trailCard()
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(items) { item in
                        NavigationLink(value: item.id) { studyRow(item) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func studyRow(_ item: LocalStudy) -> some View {
        let iconName: String = switch item.resolvedSource {
        case "watch": "waveform"
        case "siri": "sparkles"
        default: "text.below.photo"
        }
        return HStack(spacing: 13) {
            Image(systemName: iconName)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 40, height: 40)
                .foregroundStyle(TrailStyle.accent)
                .background(TrailStyle.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Text(item.displayText).font(.headline).foregroundStyle(TrailStyle.ink).lineLimit(2)
                if item.commands.contains(where: { $0.state == "needs_attention" }) {
                    Text("需要处理").font(.caption).foregroundStyle(.red)
                } else if item.revision == nil {
                    Text("已暂存，等待 Mac").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(Date(timeIntervalSince1970: Double(item.createdAtMs) / 1_000), format: .dateTime.month().day())
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .trailCard()
    }
}
