import ComposableArchitecture
import TrailDomain

@Reducer
struct ConnectionFeature {
    @ObservableState
    struct State {
        var current: MacConnection?
        var code = ""
        var address = ""
        var isConnecting = false
        var error: String?
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case scanned(String)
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
            case .scanned(let text):
                state.code = text
                return .send(.connect)
            case .connect:
                guard !state.isConnecting else { return .none }
                let code = state.code.nonBlank
                let address = state.address.nonBlank
                guard code != nil || (state.current != nil && address != nil) else { return .none }
                state.isConnecting = true
                state.error = nil
                return .run { [study] send in
                    do {
                        let mac: MacConnection
                        if let code {
                            mac = try await study.pair(code, address)
                        } else if let address {
                            mac = try await study.updateAddress(address)
                        } else {
                            return
                        }
                        await send(.delegate(.connected(mac)))
                    } catch {
                        await send(.failed(shownError(error, fallback: "暂时连不上 Mac。请检查地址和配对码。")))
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
