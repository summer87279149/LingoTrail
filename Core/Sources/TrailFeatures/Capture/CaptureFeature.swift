import ComposableArchitecture
import CoreGraphics
import Foundation
import TrailDomain

@Reducer
struct CaptureFeature {
    @ObservableState
    struct State {
        @Shared(.appStorage("captureVisionEnabled")) var useVision = true
        var cropRect: CGRect?
        var selectedByVision: String?
        var contextFromVision: String?
        var category: SceneCategory = .other
        var text = ""
        var context = ""
        var question = ""
        var source: Data?
        var preview: PreparedPhoto?
        var selection: PhotoSelection?
        var isRecognizing = false
        var isSaving = false
        var requestId: UUID?
        var message: String?
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setVision(Bool)
        case load(Data)
        case reset
        case crop(CGRect)
        case recognized(UUID, PreparedPhoto)
        case recognitionFailed(UUID, String)
        case select(Int, Int)
        case selectSentence
        case submit
        case submitFailed(String)
        case delegate(Delegate)

        @CasePathable
        enum Delegate {
            case saved(String)
        }
    }

    private enum CancelID { case recognition }

    @Dependency(\.photo) private var photo
    @Dependency(\.study) private var study
    @Dependency(\.uuid) private var uuid

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding, .delegate:
                return .none
            case .setVision(let useVision):
                guard state.useVision != useVision, !state.isSaving else { return .none }
                state.$useVision.withLock { $0 = useVision }
                if state.text == state.selectedByVision { state.text = "" }
                if state.context == state.contextFromVision { state.context = "" }
                state.preview = nil
                state.selection = nil
                if let data = state.source {
                    let crop = state.cropRect
                    return recognize(&state, data: data, crop: crop)
                }
                return .none
            case .reset:
                state = State()
                return .cancel(id: CancelID.recognition)
            case .load(let data):
                state.source = data
                state.cropRect = nil
                state.selectedByVision = nil
                state.contextFromVision = nil
                state.preview = nil
                state.selection = nil
                state.text = ""
                state.context = ""
                return recognize(&state, data: data, crop: nil)
            case .crop(let rect):
                guard let source = state.source else { return .none }
                state.cropRect = rect
                if state.text == state.selectedByVision { state.text = "" }
                if state.context == state.contextFromVision { state.context = "" }
                return recognize(&state, data: source, crop: rect)
            case let .recognized(id, image):
                guard state.requestId == id else { return .none }
                state.preview = image
                state.selection = state.useVision ? PhotoSelection(photo: image) : nil
                state.selectedByVision = nil
                state.contextFromVision = nil
                state.isRecognizing = false
                state.text = image.blocks.map(\.text).joined(separator: "\n")
                return .send(.submit)
            case let .recognitionFailed(id, error):
                guard state.requestId == id else { return .none }
                state.isRecognizing = false
                state.message = error
                return .none
            case let .select(first, last):
                state.selection?.select(first, through: last)
                state.text = state.selection?.selectedText ?? ""
                state.context = state.selection?.nearbyText ?? ""
                state.selectedByVision = state.text
                state.contextFromVision = state.context
                return .none
            case .selectSentence:
                if let sentence = state.selection?.selectSentence() {
                    state.text = sentence
                    state.context = state.selection?.nearbyText ?? ""
                    state.selectedByVision = state.text
                    state.contextFromVision = state.context
                }
                return .none
            case .submit:
                guard !state.isSaving, !state.isRecognizing, let image = state.preview else { return .none }
                let text = state.text.nonBlank ?? ""
                let engine = text.isEmpty ? "model" : (state.useVision ? "apple_vision" : "none")
                let context = PhotoContext(photoId: uuid().uuidString.lowercased(), sceneCategory: state.category,
                                           imageWidth: image.width, imageHeight: image.height, ocrEngine: engine,
                                           ocrBlocks: image.blocks, selectedBlockIds: state.selection?.selectedBlockIds ?? [])
                let input = StudyInput(selectedText: text, contextText: state.context.nonBlank, contextPayload: context)
                let question = state.question.nonBlank
                state.isSaving = true
                state.message = nil
                return .run { [study] send in
                    do {
                        let eventID = try await study.submit(input, image.jpeg, question)
                        await send(.delegate(.saved(eventID)))
                    } catch {
                        await send(.submitFailed(shownError(error, fallback: "手机未能保存这次学习，请重试。")))
                    }
                }
            case .submitFailed(let error):
                state.isSaving = false
                state.message = error
                return .none
            }
        }
    }

    private func recognize(_ state: inout State, data: Data, crop: CGRect?) -> Effect<Action> {
        let id = uuid()
        state.requestId = id
        state.isRecognizing = true
        state.message = nil
        let useVision = state.useVision
        return .run { [photo] send in
            do {
                let image = try await photo.prepare(data, crop, useVision)
                await send(.recognized(id, image))
            } catch is CancellationError {
                return
            } catch {
                await send(.recognitionFailed(id, shownError(error, fallback: "照片无法读取。")))
            }
        }
        .cancellable(id: CancelID.recognition, cancelInFlight: true)
    }
}
