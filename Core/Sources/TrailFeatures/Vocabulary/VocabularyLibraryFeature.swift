import ComposableArchitecture
import Foundation
import TrailDomain

@Reducer
struct VocabularyLibraryFeature {
    @ObservableState
    struct State: Equatable {
        var items: [KnowledgeItemSummary] = []
        var searchQuery = ""
        var selectedKind = "all"
        var isLoading = true
        var selectedItemID: String?
        var selectedDetail: KnowledgeItemDetail?
        var isLoadingDetail = false
        var offlineHint: String?
        var error: String?

        var filteredItems: [KnowledgeItemSummary] {
            let needle = searchQuery.trimmed.lowercased()
            return items.filter { item in
                if selectedKind != "all" && item.kind != selectedKind {
                    return false
                }
                guard !needle.isEmpty else { return true }
                return item.canonicalExpression.lowercased().contains(needle)
                    || (item.senseSummary?.lowercased().contains(needle) == true)
            }
        }
    }

    enum Action: BindableAction, Equatable {
        case binding(BindingAction<State>)
        case start
        case reload
        case loadedItems([KnowledgeItemSummary])
        case loadFailed(String)
        case selectItem(String?)
        case loadedDetail(String, KnowledgeItemDetail)
        case failed(String)
        case clearError
        case openOccurrenceStudy(String)
        case delegate(Delegate)

        enum Delegate: Equatable {
            case openStudy(String)
        }
    }

    @Dependency(\.study) private var study

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding:
                return .none
            case .clearError:
                state.error = nil
                return .none
            case .start:
                if state.items.isEmpty {
                    let cached = study.cachedKnowledgeItems()
                    if !cached.isEmpty {
                        state.items = cached
                    }
                }
                state.offlineHint = nil
                state.isLoading = state.items.isEmpty
                return .run { [study] send in
                    do {
                        let loaded = try await study.knowledgeItems()
                        await send(.loadedItems(loaded))
                    } catch {
                        await send(.loadFailed(shownError(error, fallback: "暂时连不上 Mac。")))
                    }
                }
            case .reload:
                state.offlineHint = nil
                state.isLoading = state.items.isEmpty
                return .run { [study] send in
                    do {
                        let loaded = try await study.knowledgeItems()
                        await send(.loadedItems(loaded))
                    } catch {
                        await send(.loadFailed(shownError(error, fallback: "暂时连不上 Mac。")))
                    }
                }
            case .loadedItems(let items):
                state.items = items
                state.isLoading = false
                state.offlineHint = nil
                return .none
            case .loadFailed(let message):
                state.isLoading = false
                state.offlineHint = message
                return .none
            case .selectItem(let id):
                state.selectedItemID = id
                guard let id else {
                    state.selectedDetail = nil
                    state.isLoadingDetail = false
                    return .none
                }
                if state.selectedDetail?.item.id != id {
                    state.selectedDetail = nil
                }
                state.isLoadingDetail = true
                return .run { [study] send in
                    do {
                        let detail = try await study.knowledgeItemDetail(id)
                        await send(.loadedDetail(id, detail))
                    } catch {
                        await send(.failed(shownError(error, fallback: "未能读取该词条的关联原句。")))
                    }
                }
            case let .loadedDetail(id, detail):
                guard state.selectedItemID == id else { return .none }
                state.selectedDetail = detail
                state.isLoadingDetail = false
                return .none
            case .failed(let message):
                state.isLoading = false
                state.isLoadingDetail = false
                state.error = message
                return .none
            case .openOccurrenceStudy(let eventID):
                return .send(.delegate(.openStudy(eventID)))
            case .delegate:
                return .none
            }
        }
    }
}
