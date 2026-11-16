import AppIntents
import ComposableArchitecture
import CryptoKit
import Foundation
import SwiftUI
import TrailDomain

@MainActor
public struct TrailRootView: View {
    private static let applicationStore = Store(initialState: LibraryFeature.State()) { LibraryFeature() }
    @Bindable private var store = Self.applicationStore
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public static func askAboutSelection(question: String?) async -> String {
        await applicationStore.send(.shortcut(question)).finish()
        return applicationStore.shortcutResult ?? "请打开 LingoTrail 查看。"
    }

    public static func openSiriStudy(_ id: String) {
        applicationStore.send(.openSiriStudy(id))
    }

    public static func askAboutSiriSelection(_ target: SiriStudyTarget, question: String?) async throws -> SiriStudy.Answer? {
        guard let capture = applicationStore.capture, !capture.isRecognizing,
              target.id == selectionID(photo: capture.requestId, text: capture.text, context: capture.context),
              let original = capture.text.nonBlank else { return nil }
        return try await SiriStudy.ask(original: original, context: capture.context.nonBlank,
                                      question: question?.nonBlank ?? capture.question.nonBlank)
    }

    static func siriTargets(_ ids: [String]) -> [SiriStudyTarget] {
        let captureID = applicationStore.capture.flatMap { selectionID(photo: $0.requestId, text: $0.text, context: $0.context) }
        let records = Set(applicationStore.studies.filter { !$0.isDiscarded }.map(\.id))
        return ids.filter { $0 == captureID || records.contains($0) }.map(SiriStudyTarget.init(id:))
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
                    hero
                    collection
                }
                .frame(maxWidth: 650)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .background(TrailStyle.paper)
            .navigationTitle("LingoTrail")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.send(.openConnection)
                    } label: {
                        Label("连接 Mac", systemImage: store.mac == nil ? "laptopcomputer" : "laptopcomputer.and.arrow.down")
                    }
                    .accessibilityLabel("连接 Mac")
                }
            }
            .navigationDestination(for: String.self) { id in
                if let item = store.studies.first(where: { $0.id == id }) {
                    StudyDetailView(item: item, isPaired: store.mac != nil, store: store)
                        .appEntityIdentifier(EntityIdentifier(for: SiriStudyTarget.self, identifier: item.id))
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
        if let id = Self.selectionID(photo: capture.requestId, text: capture.text, context: capture.context) {
            CaptureView(store: capture)
                .appEntityIdentifier(EntityIdentifier(for: SiriStudyTarget.self, identifier: id))
        } else {
            CaptureView(store: capture)
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("拍照学英语", systemImage: "viewfinder")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TrailStyle.lime)
            Text("拍下想弄懂的英文")
                .font(.system(.largeTitle, design: .serif).weight(.semibold))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Text("拍书页、游戏画面或路牌，选一句原文，再接着问。")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.83))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                store.send(.openCapture)
            } label: {
                Label("拍照或选图", systemImage: "camera.fill")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 18)
                    .frame(minHeight: 48)
                    .foregroundStyle(TrailStyle.forest)
                    .background(TrailStyle.lime, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .accessibilityIdentifier("open-capture")
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 25)
                .fill(TrailStyle.forest)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 118, weight: .ultraLight))
                        .foregroundStyle(.white.opacity(0.08))
                        .rotationEffect(.degrees(-9))
                        .padding(-7)
                        .accessibilityHidden(true)
                }
                .clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: 25))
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
        HStack(spacing: 13) {
            Image(systemName: "text.below.photo")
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
