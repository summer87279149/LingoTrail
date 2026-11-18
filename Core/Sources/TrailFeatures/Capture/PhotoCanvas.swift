import SwiftUI
import TrailDomain
import UIKit

struct PhotoCanvas: View {
    let photo: PreparedPhoto
    let selection: PhotoSelection?
    let onSelect: (Int, Int) -> Void
    @State private var dragOrigin: Int?
    @State private var cachedImage: UIImage?

    var body: some View {
        Group {
            if let image = cachedImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay {
                        GeometryReader { geometry in
                            let size = geometry.size
                            Color.clear
                                .contentShape(Rectangle())
                                .overlay {
                                    if let range = selection?.wordRange {
                                        ForEach(Array(range), id: \.self) { index in
                                            let box = photo.words[index].box.rect
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(TrailStyle.lime.opacity(0.42))
                                                .strokeBorder(TrailStyle.forest, lineWidth: 1.5)
                                                .frame(width: max(0, box.width * size.width + 4),
                                                       height: max(0, box.height * size.height + 4))
                                                .position(x: box.midX * size.width, y: box.midY * size.height)
                                        }
                                    }
                                }
                                .gesture(SpatialTapGesture().onEnded { value in
                                    if let index = index(at: value.location, size: size) { onSelect(index, index) }
                                }.simultaneously(with:
                                    DragGesture(minimumDistance: 8)
                                        .onChanged { value in
                                            if dragOrigin == nil { dragOrigin = index(at: value.startLocation, size: size) }
                                            if let dragOrigin, let end = index(at: value.location, size: size) {
                                                onSelect(dragOrigin, end)
                                            }
                                        }
                                        .onEnded { _ in dragOrigin = nil }
                                ))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 13))
                    .accessibilityLabel("已选照片")
                    .accessibilityHint("可用下方识别结果选择文字")
            }
        }
        .onChange(of: photo.jpeg, initial: true) { _, newJPEG in
            cachedImage = UIImage(data: newJPEG)
        }
    }

    private func index(at location: CGPoint, size: CGSize) -> Int? {
        guard size.width > 0, size.height > 0 else { return nil }
        return selection?.word(at: CGPoint(x: location.x / size.width, y: location.y / size.height),
                              tolerance: CGSize(width: 12 / size.width, height: 12 / size.height))
    }
}

struct CropPhotoView: View {
    @Environment(\.dismiss) private var dismiss
    let jpeg: Data
    let crop: (CGRect) -> Void
    @State private var rect: CGRect?
    @State private var cachedImage: UIImage?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("在照片上拖出要识别的范围")
                    .font(.subheadline)
                if let image = cachedImage {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .overlay {
                            GeometryReader { proxy in
                                let size = proxy.size
                                Color.clear.contentShape(Rectangle())
                                    .overlay {
                                        if let rect {
                                            Rectangle().strokeBorder(TrailStyle.lime, lineWidth: 3)
                                                .frame(width: rect.width * size.width, height: rect.height * size.height)
                                                .position(x: rect.midX * size.width, y: rect.midY * size.height)
                                        }
                                    }
                                    .gesture(DragGesture(minimumDistance: 3).onChanged { value in
                                        guard size.width > 0, size.height > 0 else { return }
                                        let a = value.startLocation
                                        let b = value.location
                                        let box = CGRect(x: min(a.x, b.x) / size.width, y: min(a.y, b.y) / size.height,
                                                         width: abs(a.x - b.x) / size.width, height: abs(a.y - b.y) / size.height)
                                        let clipped = box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                                        rect = clipped.isNull ? nil : clipped
                                    })
                            }
                        }
                }
            }
            .padding(20)
            .navigationTitle("裁剪照片")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: jpeg, initial: true) { _, newJPEG in
                cachedImage = UIImage(data: newJPEG)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用选区") {
                        if let rect { crop(rect); dismiss() }
                    }
                    .disabled((rect?.width ?? 0) < 0.02 || (rect?.height ?? 0) < 0.02)
                }
            }
        }
    }
}
