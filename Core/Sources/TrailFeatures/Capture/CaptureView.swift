import ComposableArchitecture
import SwiftUI
import TrailDomain
import UIKit

struct CaptureView: View {
    @Bindable var store: StoreOf<CaptureFeature>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if store.source == nil {
            CameraCapture(
                directModelVision: store.directModelVision,
                onToggleDirectModelVision: { store.send(.setDirectModelVision($0)) },
                question: $store.question,
                onPhoto: { store.send(.load($0)) }
            )
        } else {
            processing
        }
    }

    private var processing: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if store.isRecognizing {
                        ProgressView(store.directModelVision ? "正在压缩低清小图…" : "正在手机上免费识别英文…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let image = store.preview {
                        if store.isSaving {
                            ProgressView(store.directModelVision ? "正在发送小图到大模型识图…" : "正在发送识别出的英文…")
                        } else if store.message != nil {
                            photoSection(image)
                            editor
                        }
                    }
                    if let problem = store.message {
                        Label(problem, systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: 650)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(TrailStyle.paper)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("处理照片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.message != nil ? "返回相机" : "关闭") {
                        if store.message != nil { store.send(.reset) } else { dismiss() }
                    }
                    .disabled(store.isSaving || store.isRecognizing)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(store.directModelVision ? "大模型直接识图：开" : "大模型直接识图：关") {
                        store.send(.setDirectModelVision(!store.directModelVision))
                    }
                    .font(.subheadline.weight(.semibold))
                    .disabled(store.isSaving || store.isRecognizing)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if store.preview != nil && store.message != nil && !store.isSaving {
                    Button {
                        store.send(.submit)
                    } label: {
                        if store.isSaving {
                            ProgressView().tint(.white)
                        } else {
                            Label("提交学习", systemImage: "arrow.up")
                        }
                    }
                    .buttonStyle(TrailPrimaryButton())
                    .disabled(store.isSaving || store.isRecognizing)
                    .frame(maxWidth: 650)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
                }
            }
        }
        .tint(TrailStyle.accent)
        .interactiveDismissDisabled(store.isSaving || store.isRecognizing)
    }

    private func photoSection(_ image: PreparedPhoto) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PhotoCanvas(photo: image, selection: store.selection) { first, last in store.send(.select(first, last)) }
            if store.directModelVision {
                EmptyView()
            } else if image.words.isEmpty {
                Text(image.recognitionFailed ? "本地识别失败。可手动输入原文，或点右上角开启「大模型直接识图」。" : "没识别到英文。可在下面手动输入，或点右上角开启「大模型直接识图」。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("点选单词，拖动可以多选")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("选整句") { store.send(.selectSentence) }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .disabled(store.selection?.wordRange == nil)
                }
                DisclosureGroup("识别结果") {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(image.blocks.indices, id: \.self) { index in
                            Button {
                                let words = image.words.indices.filter { image.words[$0].blockIndex == index }
                                if let first = words.first, let last = words.last { store.send(.select(first, last)) }
                            } label: {
                                Text(image.blocks[index].text)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                    }
                }
                .font(.subheadline)
            }
        }
        .disabled(store.isRecognizing || store.isSaving)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("原文").font(.headline)
            TextField(store.directModelVision ? "可留空，由大模型直接识图返回原句" : "输入照片里的英文原句",
                      text: $store.text, axis: .vertical)
                .font(.title3)
                .lineLimit(2...6)
                .accessibilityIdentifier("capture-original")
                .accessibilityLabel("原文")
            Divider()
            TextField("想问什么？可不填", text: $store.question, axis: .vertical)
                .lineLimit(2...4)
                .accessibilityLabel("想问什么")
            DisclosureGroup("前后文与来源") {
                TextField("前后文", text: $store.context, axis: .vertical)
                    .lineLimit(2...6)
                    .accessibilityLabel("前后文")
                    .padding(.vertical, 6)
                Picker("来源", selection: $store.category) {
                    ForEach(SceneCategory.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            }
            .font(.subheadline)
        }
        .trailCard()
        .disabled(store.isSaving || store.isRecognizing)
    }
}
