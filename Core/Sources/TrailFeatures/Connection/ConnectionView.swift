import ComposableArchitecture
import SwiftUI
import VisionKit

struct ConnectionView: View {
    @Bindable var store: StoreOf<ConnectionFeature>
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var scanError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let current = store.current {
                        LabeledContent("已配对", value: current.address)
                    } else {
                        Text("在 Mac 上打开配对二维码，然后用手机扫描。")
                    }
                    Button {
                        Task {
                            if DataScannerViewController.isSupported, await CameraCapture.available(),
                               DataScannerViewController.isAvailable {
                                scanning = true
                            } else {
                                scanError = "相机不可用，可以粘贴 Mac 给出的配对码。"
                            }
                        }
                    } label: {
                        Label("扫描配对二维码", systemImage: "qrcode.viewfinder")
                    }
                    SecureField("也可以粘贴配对码", text: $store.code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("mac-pairing-code")
                }
                Section("Mac 地址") {
                    TextField("mac.local:8443（可不填）", text: $store.address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                Section {
                    Button(store.current == nil || !store.code.isEmpty ? "配对" : "更新地址") {
                        store.send(.connect)
                    }
                    .disabled(store.code.isEmpty && (store.current == nil || store.address.isEmpty))
                    .accessibilityIdentifier("mac-pair")
                    if store.isConnecting { ProgressView("正在验证 Mac…") }
                    if let problem = store.error ?? scanError {
                        Text(problem).foregroundStyle(.red)
                    }
                }
            }
            .disabled(store.isConnecting)
            .navigationTitle("连接 Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.disabled(store.isConnecting)
                }
            }
        }
        .tint(TrailStyle.accent)
        .interactiveDismissDisabled(store.isConnecting)
        .sheet(isPresented: $scanning) {
            NavigationStack {
                PairingScanner { result in
                    scanning = false
                    switch result {
                    case .success(let text): store.send(.scanned(text))
                    case .failure: scanError = "未能扫描二维码，可以粘贴 Mac 给出的配对码。"
                    }
                }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("扫描配对码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { scanning = false } }
            }
        }
    }
}
