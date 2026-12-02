import ComposableArchitecture
import SwiftUI
import TrailDomain

struct SettingsView: View {
    @Bindable var store: StoreOf<SettingsFeature>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let notice = store.notice {
                        statusBanner(text: notice, symbol: "checkmark.circle.fill", tint: TrailStyle.forest)
                    }
                    if let offlineHint = store.offlineHint {
                        statusBanner(text: offlineHint, symbol: "wifi.exclamationmark", tint: .secondary)
                    }

                    if let settings = store.settings {
                        routineSection(settings)
                        siriSection(settings)
                        syncFootnoteCard(settings)
                    } else if store.isLoading {
                        ProgressView("正在读取家里 Mac 已配置的模型…")
                            .frame(maxWidth: .infinity, minHeight: 140)
                    } else {
                        emptyRetryCard
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(TrailStyle.paper)
            .navigationTitle("后端模型设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Label("关闭", systemImage: "xmark")
                    }
                    .accessibilityIdentifier("close-model-settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.send(.refresh)
                    } label: {
                        if store.isLoading {
                            ProgressView()
                        } else {
                            Label("刷新", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(store.isBusy)
                    .accessibilityIdentifier("refresh-model-settings")
                }
            }
            .alert(
                "后端模型设置",
                isPresented: Binding(
                    get: { store.error != nil },
                    set: { if !$0 { store.send(.clearError) } }
                )
            ) {
                Button("好") {}
            } message: {
                Text(store.error ?? "")
            }
            .task {
                await store.send(.task).finish()
            }
        }
        .tint(TrailStyle.accent)
        .presentationDragIndicator(.visible)
    }

    private func statusBanner(text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.subheadline.weight(.semibold))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(TrailStyle.ink)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 14))
    }

    private func routineSection(_ settings: RemoteModelSettings) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("日常学习请求走哪里")
                .font(.headline)
                .foregroundStyle(TrailStyle.ink)
                .accessibilityAddTraits(.isHeader)

            Text("控制拍照讲解、继续追问、手表日常对话转英语和词条整理。点选后立即在家里 Mac 生效。")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            VStack(spacing: 10) {
                ForEach(settings.options) { option in
                    routineOptionButton(option, isSelected: settings.english == option.alias)
                }
            }
        }
    }

    private func routineOptionButton(_ option: RemoteModelOption, isSelected: Bool) -> some View {
        let isSavingThis = store.savingEnglishAlias == option.alias
        return Button {
            store.send(.selectEnglish(option.alias))
        } label: {
            HStack(alignment: .center, spacing: 13) {
                Image(systemName: vendorSymbol(for: option.vendor))
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .foregroundStyle(isSelected ? TrailStyle.forest : TrailStyle.accent)
                    .background(
                        isSelected ? TrailStyle.lime : TrailStyle.accentSoft,
                        in: RoundedRectangle(cornerRadius: 12)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text(option.displayName)
                        .font(.headline)
                        .foregroundStyle(TrailStyle.ink)
                    Text(option.capabilitySummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 8)

                if isSavingThis {
                    ProgressView()
                } else {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? TrailStyle.accent : .secondary.opacity(0.45))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .padding(14)
            .background(TrailStyle.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(
                        isSelected ? TrailStyle.accent : Color(uiColor: .separator).opacity(0.45),
                        lineWidth: isSelected ? 2 : 1
                    )
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .disabled(store.savingEnglishAlias != nil || store.isSavingSiri)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("select-english-\(option.alias)")
    }

    private func siriSection(_ settings: RemoteModelSettings) -> some View {
        let currentSiriLabel: String = if settings.siriFollowsEnglish {
            "跟随日常学习模型（当前：\(settings.activeEnglishOption?.displayName ?? settings.english)）"
        } else {
            settings.activeSiriOption?.displayName ?? settings.siri
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Siri 语音问答通道")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if store.isSavingSiri {
                    ProgressView()
                }
            }

            Text("看网页唤起 Siri 提问时使用。建议保持响应快的接口模型，避免语音等待超时。")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Menu {
                Button {
                    store.send(.selectSiri(""))
                } label: {
                    if settings.siriFollowsEnglish {
                        Label("跟随日常学习模型", systemImage: "checkmark")
                    } else {
                        Text("跟随日常学习模型")
                    }
                }

                Divider()

                ForEach(settings.options) { option in
                    Button {
                        store.send(.selectSiri(option.alias))
                    } label: {
                        let chosen = !settings.siriFollowsEnglish && settings.siri == option.alias
                        if chosen {
                            Label(option.displayName, systemImage: "checkmark")
                        } else {
                            Text(option.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .foregroundStyle(TrailStyle.forest)
                        .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("当前 Siri 通道")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(currentSiriLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(TrailStyle.ink)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .trailCard()
            }
            .disabled(store.savingEnglishAlias != nil || store.isSavingSiri)
            .accessibilityIdentifier("select-siri-model-menu")
        }
    }

    private func syncFootnoteCard(_ settings: RemoteModelSettings) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("自动同步家里 Mac 已配好的模型", systemImage: "macmini")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TrailStyle.ink)
            Text(
                settings.hasGeminiOption
                    ? "以后在电脑后台新增或修改模型后，点右上角「刷新」就会自动出现在这里。"
                    : "目前电脑上已配好上方列表中的模型。想加 Gemini 等新模型时，在电脑后台网页填一次密钥并保存，点右上角「刷新」就会自动出现。"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .trailCard()
    }

    private var emptyRetryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("还没有读到家里 Mac 的模型列表")
                .font(.headline)
                .foregroundStyle(TrailStyle.ink)
            Text("请确认手机 Surge 的 Ponte 已开启，并且家里 Mac 在线。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                store.send(.refresh)
            } label: {
                Label("重新读取", systemImage: "arrow.clockwise")
            }
            .buttonStyle(TrailPrimaryButton())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .trailCard()
    }

    private func vendorSymbol(for vendor: String) -> String {
        switch vendor {
        case "chatgpt-web": "globe"
        case "deepseek": "bolt.fill"
        case "gemini": "sparkles"
        case "anthropic": "text.bubble.fill"
        case "openai": "cpu"
        default: "server.rack"
        }
    }
}
