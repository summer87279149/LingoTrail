@preconcurrency import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

struct CameraCapture: View {
    let directModelVision: Bool
    let onToggleDirectModelVision: (Bool) -> Void
    @Binding var question: String
    let onPhoto: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var camera = StillCamera()
    @State private var ready = false
    @State private var busy = false
    @State private var problem: String?
    @State private var selected: PhotosPickerItem?
    @State private var showsQuestionSheet = false
    @FocusState private var questionFocused: Bool

    private var isCompactHeight: Bool {
        verticalSizeClass == .compact
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(camera: camera)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    questionFocused = false
                }
        }
        .safeAreaInset(edge: .top) {
            topBar
        }
        .safeAreaInset(edge: .bottom) {
            if !isCompactHeight {
                portraitBottomControls
            } else {
                compactLandscapeHintBar
            }
        }
        .safeAreaInset(edge: .trailing) {
            if isCompactHeight {
                compactLandscapeTrailingControls
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .background(Color.black)
        .sheet(isPresented: $showsQuestionSheet) {
            NavigationStack {
                Form {
                    Section("顺便提问") {
                        TextField("想问照片里的哪句或什么意思？", text: $question, axis: .vertical)
                            .lineLimit(3...6)
                    }
                    Section {
                        Toggle("大模型直接识图", isOn: Binding(
                            get: { directModelVision },
                            set: { onToggleDirectModelVision($0) }
                        ))
                    } footer: {
                        Text(directModelVision
                             ? "发低清小图给大模型，一次返回原句和讲解。"
                             : "手机本地免费识字，只发文字不传图。")
                    }
                }
                .navigationTitle("拍照设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showsQuestionSheet = false }
                    }
                }
            }
            .tint(TrailStyle.accent)
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .task {
            let allowed: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: allowed = true
            case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
            default: allowed = false
            }
            guard !Task.isCancelled else { return }
            if allowed {
                ready = await camera.start()
                if !ready { problem = "相机暂不可用。可以从相册选照片。" }
            } else {
                problem = "没有相机权限。可以从相册选图，或在 iPhone 设置中允许相机。"
            }
        }
        .onDisappear { camera.stop() }
        .task(id: selected) {
            guard let item = selected else { return }
            questionFocused = false
            busy = true
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            selected = nil
            finish(data)
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                questionFocused = false
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .accessibilityLabel("关闭相机")
            .disabled(busy)

            Spacer()

            Button {
                onToggleDirectModelVision(!directModelVision)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: directModelVision ? "sparkles" : "text.viewfinder")
                        .font(.subheadline.weight(.semibold))
                    Text(directModelVision ? "AI 识图：开" : "AI 识图：关")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .foregroundStyle(directModelVision ? TrailStyle.forest : Color.white)
                .background(
                    directModelVision ? TrailStyle.lime : Color.black.opacity(0.65),
                    in: Capsule()
                )
                .overlay {
                    if !directModelVision {
                        Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1)
                    }
                }
            }
            .accessibilityIdentifier("toggle-direct-model-vision")
            .accessibilityLabel("大模型直接识图")
            .accessibilityValue(directModelVision ? "开启" : "关闭")
            .disabled(busy)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var portraitBottomControls: some View {
        VStack(spacing: 10) {
            statusText
            TextField(
                "",
                text: $question,
                prompt: Text("想顺便问什么？（可不填，直接拍）").foregroundStyle(.white.opacity(0.55))
            )
            .focused($questionFocused)
            .submitLabel(.done)
            .onSubmit { questionFocused = false }
            .font(.subheadline)
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityIdentifier("camera-question-input")
            .accessibilityLabel("想问什么")
            .disabled(busy)

            HStack {
                albumPickerButton
                Spacer()
                shutterButton
                Spacer()
                Color.clear.frame(width: 52, height: 52).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(.black.opacity(0.82))
    }

    private var compactLandscapeHintBar: some View {
        Group {
            if busy || problem != nil || !ready {
                statusText
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(.bottom, 8)
            }
        }
    }

    private var compactLandscapeTrailingControls: some View {
        VStack(spacing: 18) {
            Button {
                showsQuestionSheet = true
            } label: {
                Image(systemName: question.nonBlank == nil ? "text.bubble" : "text.bubble.fill")
                    .font(.title3)
                    .frame(width: 48, height: 48)
                    .background(.white.opacity(0.16), in: Circle())
            }
            .accessibilityLabel("填写顺便提问")
            .disabled(busy)

            Spacer()
            shutterButton
            Spacer()
            albumPickerButton
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 14)
        .background(.black.opacity(0.75))
    }

    @ViewBuilder
    private var statusText: some View {
        if busy {
            ProgressView("正在读取照片…").tint(.white)
        } else if let problem {
            Text(problem).font(.subheadline).multilineTextAlignment(.center)
        } else if !ready {
            ProgressView("正在打开相机…").tint(.white)
        } else {
            Text(directModelVision
                 ? "发低清小图给大模型，一次返回原句和讲解"
                 : "手机本地免费识字，只发文字不传图")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center)
        }
    }

    private var albumPickerButton: some View {
        PhotosPicker(selection: $selected, matching: .images) {
            Image(systemName: "photo.on.rectangle")
                .font(.title2)
                .frame(width: 52, height: 52)
        }
        .accessibilityLabel("从相册选照片")
        .accessibilityIdentifier("pick-photo-from-album")
        .disabled(busy)
    }

    private var shutterButton: some View {
        Button {
            questionFocused = false
            busy = true
            Task {
                let bytes = await camera.photo()
                finish(bytes)
            }
        } label: {
            Circle().strokeBorder(.white, lineWidth: 3)
                .overlay { Circle().fill(.white).padding(6) }
                .frame(width: 72, height: 72)
        }
        .disabled(!ready || busy)
        .opacity(ready && !busy ? 1 : 0.45)
        .accessibilityLabel("拍照")
        .accessibilityIdentifier("camera-shutter")
    }

    private func finish(_ data: Data?) {
        if let data, !data.isEmpty {
            onPhoto(data)
        } else {
            problem = "未能读取照片，请再试一次。"
            busy = false
        }
    }
}

private struct CameraPreview: UIViewRepresentable {
    let camera: StillCamera

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = camera.session
        camera.attachPreviewLayer(view.preview)
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}

// All session changes and in-flight capture state run on this serial queue;
// preview rotation coordination stays on MainActor.
private final class StillCamera: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "LingoTrail.StillCamera", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var captureDevice: AVCaptureDevice?
    @MainActor private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewAngleObservation: NSKeyValueObservation?
    private var pending: CheckedContinuation<Data?, Never>?

    @MainActor
    func attachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        self.previewLayer = layer
        queue.async {
            if let device = self.captureDevice {
                self.configureRotationCoordinator(device: device)
            }
        }
    }

    func start() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.session.inputs.isEmpty {
                    guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                          let input = try? AVCaptureDeviceInput(device: device),
                          self.session.canAddInput(input), self.session.canAddOutput(self.output) else {
                        continuation.resume(returning: false)
                        return
                    }
                    self.captureDevice = device
                    self.session.beginConfiguration()
                    self.session.sessionPreset = .photo
                    self.session.addInput(input)
                    self.session.addOutput(self.output)
                    if self.session.canSetSessionPreset(.hd1920x1080) {
                        self.session.sessionPreset = .hd1920x1080
                    }
                    self.session.commitConfiguration()
                    self.configureRotationCoordinator(device: device)
                }
                if !self.session.isRunning { self.session.startRunning() }
                continuation.resume(returning: self.session.isRunning)
            }
        }
    }

    func stop() {
        queue.async {
            self.previewAngleObservation?.invalidate()
            self.previewAngleObservation = nil
            self.rotationCoordinator = nil
            if self.session.isRunning { self.session.stopRunning() }
            self.finish(nil)
        }
    }

    func photo() async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard self.session.isRunning, self.pending == nil else { continuation.resume(returning: nil); return }
                self.pending = continuation
                let captureAngle = self.rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
                if let connection = self.output.connection(with: .video),
                   connection.isVideoRotationAngleSupported(captureAngle) {
                    connection.videoRotationAngle = captureAngle
                }
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                settings.photoQualityPrioritization = .speed
                self.output.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    private func configureRotationCoordinator(device: AVCaptureDevice) {
        Task { @MainActor [weak self] in
            guard let self, let layer = self.previewLayer else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
            let initialAngle = coordinator.videoRotationAngleForHorizonLevelPreview
            if let connection = layer.connection, connection.isVideoRotationAngleSupported(initialAngle) {
                connection.videoRotationAngle = initialAngle
            }
            let observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] _, change in
                guard let angle = change.newValue else { return }
                Task { @MainActor [weak self] in
                    self?.applyPreviewRotation(angle)
                }
            }
            self.queue.async {
                self.rotationCoordinator = coordinator
                self.previewAngleObservation = observation
            }
        }
    }

    @MainActor
    private func applyPreviewRotation(_ angle: CGFloat) {
        if let connection = previewLayer?.connection, connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: (any Error)?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        queue.async { self.finish(data) }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: (any Error)?) {
        if error != nil { queue.async { self.finish(nil) } }
    }

    private func finish(_ data: Data?) {
        let continuation = pending
        pending = nil
        continuation?.resume(returning: data)
    }
}
