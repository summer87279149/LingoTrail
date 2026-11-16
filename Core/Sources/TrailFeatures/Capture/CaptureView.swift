import ComposableArchitecture
import SwiftUI
import TrailDomain
import UIKit

struct CaptureView: View {
    @Bindable var store: StoreOf<CaptureFeature>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if store.source == nil {
            CameraCapture { store.send(.load($0)) }
        } else {
            processing
        }
    }

    private var processing: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if store.isRecognizing {
                        ProgressView(store.useVision ? "正在手机上识别英文…" : "正在准备照片…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let image = store.preview {
                        if store.isSaving {
                            ProgressView("正在保存照片，随后自动发到 Mac…")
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
            }
            .safeAreaInset(edge: .bottom) {
                if store.preview != nil && store.message != nil && !store.isSaving {
                    Button {
                        store.send(.submit)
                    } label: {
                        if store.isSaving {
                            ProgressView().tint(.white)
                        } else {
                            Label("重试提交", systemImage: "arrow.up")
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
            if !store.useVision {
                EmptyView()
            } else if image.words.isEmpty {
                Text(image.recognitionFailed ? "识别失败。可以手动输入原文，也可以换图重试。" : "没识别到英文。可以在下面手动输入。")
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
            TextField(store.useVision ? "选中照片里的文字，或手动输入" : "可以留空，由 Mac 上的模型读图",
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
