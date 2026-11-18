import ComposableArchitecture
import SwiftUI
import TrailDomain

struct VocabularyLibraryView: View {
    @Bindable var store: StoreOf<VocabularyLibraryFeature>
    @Environment(\.dismiss) private var dismiss

    private let kindFilters: [(id: String, title: String)] = [
        ("all", "全部"),
        ("word", "单词"),
        ("phrase", "短语"),
        ("sentence", "句型"),
        ("grammar", "语法"),
        ("pronunciation", "发音")
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    filterHeader
                    if let offlineHint = store.offlineHint, !store.items.isEmpty {
                        offlineBanner(offlineHint)
                    }
                    contentList
                }
                .frame(maxWidth: 650)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .background(TrailStyle.paper)
            .navigationTitle(store.items.isEmpty ? "词库" : "词库 (\(store.items.count))")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $store.searchQuery, prompt: "搜单词、短语或中文释义")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.send(.reload)
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                }
            }
            .navigationDestination(
                item: Binding(
                    get: { store.selectedItemID },
                    set: { store.send(.selectItem($0)) }
                )
            ) { itemID in
                detailView(for: itemID)
            }
            .refreshable {
                await store.send(.reload).finish()
            }
        }
        .tint(TrailStyle.accent)
        .alert(
            "词库",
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
            await store.send(.start).finish()
        }
    }

    private var filterHeader: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(kindFilters, id: \.id) { filter in
                    let isSelected = store.selectedKind == filter.id
                    Button {
                        store.send(.binding(.set(\.selectedKind, filter.id)))
                    } label: {
                        Text(filter.title)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? TrailStyle.accent : TrailStyle.surface,
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? Color.white : TrailStyle.ink)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func offlineBanner(_ message: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(TrailStyle.accent)
            Text("当前未连上 Mac（\(message)），暂展示上次缓存。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("重试") { store.send(.reload) }
                .font(.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(TrailStyle.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var contentList: some View {
        if store.isLoading && store.items.isEmpty {
            ProgressView("正在读取词库…")
                .frame(maxWidth: .infinity, minHeight: 120)
        } else if store.items.isEmpty, let offlineHint = store.offlineHint {
            VStack(alignment: .leading, spacing: 10) {
                Text("暂时连不上 Mac")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Text(offlineHint)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("重新加载词库") {
                    store.send(.reload)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailCard()
        } else if store.items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("词库目前为空")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Text("打开任意一条学习记录，点选回答底部的候选小按钮，或者长按英文原句/讲解中的单词点“加入学习”，加入的内容就会显示在这里。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailCard()
        } else if store.filteredItems.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("没有匹配的词条")
                    .font(.headline)
                Text("换个关键词或切换上方的分类试试。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailCard()
        } else {
            LazyVStack(spacing: 10) {
                ForEach(store.filteredItems) { item in
                    Button {
                        store.send(.selectItem(item.id))
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(item.canonicalExpression)
                                    .font(.system(.title3, design: .serif).weight(.semibold))
                                    .foregroundStyle(TrailStyle.ink)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                Text(item.kindTitle)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(TrailStyle.paper, in: Capsule())
                                    .foregroundStyle(TrailStyle.accent)
                            }
                            if let summary = item.senseSummary?.nonBlank {
                                Text(summary)
                                    .font(.subheadline)
                                    .foregroundStyle(TrailStyle.ink.opacity(0.88))
                                    .multilineTextAlignment(.leading)
                            }
                            HStack(spacing: 6) {
                                Text("原句遇见 \(item.encounterCount) 次 · 关联学习 \(item.relatedEventCount) 条")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .trailCard()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("vocab-item-\(item.canonicalExpression)")
                }
            }
        }
    }

    @ViewBuilder
    private func detailView(for itemID: String) -> some View {
        let summaryItem = store.items.first(where: { $0.id == itemID })
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let detail = store.selectedDetail, detail.item.id == itemID {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(detail.item.canonicalExpression)
                                .font(.system(.title, design: .serif).weight(.bold))
                                .foregroundStyle(TrailStyle.ink)
                            Spacer()
                            Text(detail.item.kindTitle)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(TrailStyle.paper, in: Capsule())
                                .foregroundStyle(TrailStyle.accent)
                        }
                        Text("原句真实遇见 \(detail.item.encounterCount) 次 · 共关联 \(detail.item.relatedEventCount) 条学习记录")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .trailCard()

                    if !detail.senses.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("已沉淀用法 (\(detail.senses.count))")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(TrailStyle.accent)
                            ForEach(detail.senses) { sense in
                                Text(sense.senseSummary)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(TrailStyle.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(TrailStyle.paper, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .trailCard()
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("关联原句 (\(detail.occurrences.count))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(TrailStyle.accent)
                        ForEach(detail.occurrences) { occ in
                            Button {
                                store.send(.openOccurrenceStudy(occ.eventId))
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 6) {
                                        Text(occ.sourceTitle)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(TrailStyle.surface, in: Capsule())
                                            .foregroundStyle(TrailStyle.accent)
                                        Text(occ.originTitle)
                                            .font(.caption)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(TrailStyle.surface, in: Capsule())
                                            .foregroundStyle(.secondary)
                                        if let sense = occ.senseSummary?.nonBlank {
                                            Text(sense)
                                                .font(.caption)
                                                .foregroundStyle(TrailStyle.ink.opacity(0.85))
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(occ.selectedText)
                                        .font(.system(.body, design: .serif).weight(.medium))
                                        .foregroundStyle(TrailStyle.ink)
                                        .multilineTextAlignment(.leading)
                                    if occ.surfaceText.normalizedLookupKey != detail.item.canonicalExpression.normalizedLookupKey {
                                        Text("命中词形：\(occ.surfaceText)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let meaning = occ.contextualMeaning?.nonBlank,
                                       meaning != occ.senseSummary?.nonBlank {
                                        Text("本句含义：\(meaning)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(TrailStyle.paper, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("vocab-occurrence-\(occ.eventId)")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .trailCard()
                } else if store.isLoadingDetail {
                    ProgressView("正在读取关联原句…")
                        .frame(maxWidth: .infinity, minHeight: 140)
                } else if let summaryItem {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(summaryItem.canonicalExpression)
                            .font(.system(.title2, design: .serif).weight(.bold))
                        if let gloss = summaryItem.senseSummary?.nonBlank {
                            Text(gloss).font(.body)
                        }
                        Button("重试读取关联原句") {
                            store.send(.selectItem(itemID))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .trailCard()
                }
            }
            .frame(maxWidth: 650)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(TrailStyle.paper)
        .navigationTitle(summaryItem?.canonicalExpression ?? "词条详情")
        .navigationBarTitleDisplayMode(.inline)
    }
}
