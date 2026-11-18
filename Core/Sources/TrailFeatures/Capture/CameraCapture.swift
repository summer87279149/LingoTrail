import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

struct CameraCapture: View {
    let directModelVision: Bool
    let onToggleDirectModelVision: (Bool) -> Void
    @Binding var question: String
    let onPhoto: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var camera = StillCamera()
    @State private var ready = false
    @State private var busy = false
    @State private var problem: String?
    @State private var selected: PhotosPickerItem?
    @FocusState private var questionFocused: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: camera.session)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    questionFocused = false
                }
        }
        .safeAreaInset(edge: .top) {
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
                        Text(directModelVision ? "大模型直接识图：开" : "大模型直接识图：关")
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
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if busy { ProgressView("正在读取照片…").tint(.white) }
                if let problem {
                    Text(problem).font(.subheadline).multilineTextAlignment(.center)
                } else if !ready && !busy {
                    ProgressView("正在打开相机…").tint(.white)
                }

                Text(directModelVision
                     ? "发低清小图给大模型，一次返回原句和讲解"
                     : "手机本地免费识字，只发文字不传图")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)

                TextField(
                    "",
                    text: $question,
                    prompt: Text("想顺便问什么？（可不填，直接拍）").foregroundStyle(.white.opacity(0.5))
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
                    PhotosPicker(selection: $selected, matching: .images) {
                        Image(systemName: "photo.on.rectangle").font(.title2)
                            .frame(width: 52, height: 52)
                    }
                    .accessibilityLabel("从相册选照片")
                    .accessibilityIdentifier("pick-photo-from-album")
                    .disabled(busy)
                    Spacer()
                    Button {
                        questionFocused = false
                        busy = true
                        Task {
                            let bytes = await camera.photo(rotation: CameraRotation.angle(for: UIDevice.current.orientation))
                            finish(bytes)
                        }
                    } label: {
                        Circle().strokeBorder(.white, lineWidth: 3)
                            .overlay { Circle().fill(.white).padding(6) }
                            .frame(width: 74, height: 74)
                    }
                    .disabled(!ready || busy)
                    .opacity(ready && !busy ? 1 : 0.45)
                    .accessibilityLabel("拍照")
                    .accessibilityIdentifier("camera-shutter")
                    Spacer()
                    Color.clear.frame(width: 52, height: 52).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(.black.opacity(0.86))
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .background(Color.black)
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
                if !ready { problem = "相机暂不可用。可以从左下角选照片。" }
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
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = session
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            let angle = CameraRotation.angle(for: UIDevice.current.orientation)
            if let connection = preview.connection, connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }
}

private enum CameraRotation {
    static func angle(for orientation: UIDeviceOrientation) -> CGFloat {
        switch orientation {
        case .landscapeLeft: 0
        case .landscapeRight: 180
        case .portraitUpsideDown: 270
        default: 90
        }
    }
}

// All session changes and in-flight capture state run on this serial queue.
private final class StillCamera: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "LingoTrail.StillCamera", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var pending: CheckedContinuation<Data?, Never>?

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
                    self.session.beginConfiguration()
                    self.session.sessionPreset = .photo
                    self.session.addInput(input)
                    self.session.addOutput(self.output)
                    if self.session.canSetSessionPreset(.hd1920x1080) {
                        self.session.sessionPreset = .hd1920x1080
                    }
                    self.session.commitConfiguration()
                }
                if !self.session.isRunning { self.session.startRunning() }
                continuation.resume(returning: self.session.isRunning)
            }
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.finish(nil)
        }
    }

    func photo(rotation: CGFloat) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard self.session.isRunning, self.pending == nil else { continuation.resume(returning: nil); return }
                self.pending = continuation
                if let connection = self.output.connection(with: .video), connection.isVideoRotationAngleSupported(rotation) {
                    connection.videoRotationAngle = rotation
                }
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                settings.photoQualityPrioritization = .speed
                self.output.capturePhoto(with: settings, delegate: self)
            }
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
