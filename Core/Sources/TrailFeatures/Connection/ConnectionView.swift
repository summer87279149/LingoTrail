import ComposableArchitecture
import SwiftUI

struct ConnectionView: View {
    @Bindable var store: StoreOf<ConnectionFeature>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let current = store.current {
                        LabeledContent("Mac 地址", value: current.address)
                    }
                    Text("打开 Surge 的 Ponte，即可连接这台 Mac。")
                    Button(store.current == nil ? "连接 Mac" : "检查连接") {
                        store.send(.connect)
                    }
                    if store.isConnecting { ProgressView("正在连接 Mac…") }
                    if let problem = store.error {
                        Text(problem).foregroundStyle(.red)
                    }
                }
            }
            .disabled(store.isConnecting)
            .navigationTitle("连接 Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .tint(TrailStyle.accent)
    }
}
