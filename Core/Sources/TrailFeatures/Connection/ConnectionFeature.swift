import ComposableArchitecture
import TrailDomain

@Reducer
struct ConnectionFeature {
    @ObservableState
    struct State {
        var current: MacConnection?
        var isConnecting = false
        var error: String?
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case connect
        case failed(String)
        case delegate(Delegate)

        @CasePathable
        enum Delegate { case connected(MacConnection) }
    }

    @Dependency(\.study) private var study

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding, .delegate:
                return .none
            case .connect:
                guard !state.isConnecting else { return .none }
                state.isConnecting = true
                state.error = nil
                return .run { [study] send in
                    do {
                        let mac = try await study.connect()
                        await send(.delegate(.connected(mac)))
                    } catch {
                        await send(.failed(shownError(error, fallback: "通过 Ponte 连不上 Mac。请检查 Surge 是否开启。")))
                    }
                }
            case .failed(let error):
                state.isConnecting = false
                state.error = error
                return .none
            }
        }
    }
}
