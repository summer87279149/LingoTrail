import ComposableArchitecture
import PhotosUI
import SwiftUI
import TrailDomain
import UIKit

struct CaptureView: View {
    @Bindable var store: StoreOf<CaptureFeature>
    @Environment(\.dismiss) private var dismiss
    @State private var item: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showCrop = false
    @State private var photoError: String?
    @State private var originalPreview: Data?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    photoActions
                    visionOption
                    if store.isRecognizing {
                        ProgressView(store.useVision ? "正在手机上识别英文…" : "正在准备照片…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let image = store.preview {
                        photoSection(image)
                        editor
                    } else if !store.isRecognizing {
                        ContentUnavailableView("选一张包含英文的照片", systemImage: "text.viewfinder",
                                               description: Text("书页、游戏画面和路牌都可以。"))
                    }
                    if let problem = photoError ?? store.message {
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
            .navigationTitle("选一句英文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(store.isSaving)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if store.preview != nil {
                    Button {
                        store.send(.submit)
                    } label: {
                        if store.isSaving {
                            ProgressView().tint(.white)
                        } else {
                            Label(store.useVision ? "讲解这句" : "用照片提问", systemImage: "arrow.up")
                        }
                    }
                    .buttonStyle(TrailPrimaryButton())
                    .disabled((store.useVision && store.text.nonBlank == nil) || store.isSaving || store.isRecognizing)
                    .frame(maxWidth: 650)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
                }
            }
        }
        .tint(TrailStyle.accent)
        .interactiveDismissDisabled(store.isSaving)
        .fullScreenCover(isPresented: $showCamera) {
            CameraCapture { data in
                showCamera = false
                if let data { load(data) }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showCrop) {
            if let originalPreview {
                CropPhotoView(jpeg: originalPreview) { store.send(.crop($0)) }
            }
        }
        .task(id: item) {
            guard let item else { return }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw TrailError.message("这张照片打不开，请换一张。")
                }
                try Task.checkCancellation()
                load(data)
            } catch is CancellationError {
                return
            } catch {
                photoError = shownError(error, fallback: "未能读取相册里的照片。")
            }
            self.item = nil
        }
    }

    private var photoActions: some View {
        HStack {
            Button {
                Task {
                    if await CameraCapture.available() {
                        showCamera = true
                    } else {
                        photoError = "相机不可用。可以从相册选图，或在设置里允许使用相机。"
                    }
                }
            } label: {
                Label("拍照", systemImage: "camera").frame(minHeight: 32)
            }
            .buttonStyle(.bordered)
            PhotosPicker(selection: $item, matching: .images) {
                Label("从相册选", systemImage: "photo.on.rectangle").frame(minHeight: 32)
            }
            .buttonStyle(.bordered)
            Spacer(minLength: 0)
            if let photo = store.preview {
                Button {
                    if originalPreview == nil { originalPreview = photo.jpeg }
                    showCrop = true
                } label: {
                    Label("裁剪", systemImage: "crop").labelStyle(.iconOnly).frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("裁剪照片")
            }
        }
        .disabled(store.isSaving || store.isRecognizing)
    }

    private var visionOption: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(isOn: Binding(get: { store.useVision }, set: { store.send(.setVision($0)) })) {
                Label("用手机识别文字（Vision）", systemImage: "text.viewfinder")
                    .font(.subheadline.weight(.medium))
            }
            .accessibilityIdentifier("capture-vision-toggle")
            .disabled(store.isSaving)
            Text(store.useVision ? "可以在照片上点词或选整句。" : "照片会发给 Mac。原文留空时，由多模态模型读图。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .trailCard()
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

    private func load(_ data: Data) {
        photoError = nil
        originalPreview = nil
        store.send(.load(data))
    }
}
