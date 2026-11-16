import Foundation

package struct StudyClient: Sendable {
    package var list: @Sendable () async throws -> [LocalStudy]
    package var submit: @Sendable (StudyInput, Data, String?) async throws -> String
    package var enqueue: @Sendable (CommandDraft, String, Int?) async throws -> Void
    package var supplyOriginal: @Sendable (String, StudyInput) async throws -> Void
    package var flush: @Sendable (Bool) async throws -> Void
    package var refresh: @Sendable (String) async throws -> Void
    package var observe: @Sendable (String, @escaping @Sendable () async -> Void) async throws -> Void
    package var resolveConflict: @Sendable (String, String, Int, Bool) async throws -> Void
    package var cancelRejected: @Sendable (String) async throws -> Void
    package var connection: @Sendable () async throws -> MacConnection?
    package var pair: @Sendable (String, String?) async throws -> MacConnection
    package var updateAddress: @Sendable (String) async throws -> MacConnection
    package var watchNetwork: @Sendable () -> AsyncStream<Void>

    package init(
        list: @escaping @Sendable () async throws -> [LocalStudy],
        submit: @escaping @Sendable (StudyInput, Data, String?) async throws -> String,
        enqueue: @escaping @Sendable (CommandDraft, String, Int?) async throws -> Void,
        supplyOriginal: @escaping @Sendable (String, StudyInput) async throws -> Void,
        flush: @escaping @Sendable (Bool) async throws -> Void,
        refresh: @escaping @Sendable (String) async throws -> Void,
        observe: @escaping @Sendable (String, @escaping @Sendable () async -> Void) async throws -> Void,
        resolveConflict: @escaping @Sendable (String, String, Int, Bool) async throws -> Void,
        cancelRejected: @escaping @Sendable (String) async throws -> Void,
        connection: @escaping @Sendable () async throws -> MacConnection?,
        pair: @escaping @Sendable (String, String?) async throws -> MacConnection,
        updateAddress: @escaping @Sendable (String) async throws -> MacConnection,
        watchNetwork: @escaping @Sendable () -> AsyncStream<Void>
    ) {
        self.list = list
        self.submit = submit
        self.enqueue = enqueue
        self.supplyOriginal = supplyOriginal
        self.flush = flush
        self.refresh = refresh
        self.observe = observe
        self.resolveConflict = resolveConflict
        self.cancelRejected = cancelRejected
        self.connection = connection
        self.pair = pair
        self.updateAddress = updateAddress
        self.watchNetwork = watchNetwork
    }
}

package struct MacConnection: Sendable {
    package let address: String

    package init(address: String) { self.address = address }
}
