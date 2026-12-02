import ComposableArchitecture
import SwiftUI
import TrailDomain
import UniformTypeIdentifiers

struct WatchVocabularySheet: View {
    @Bindable var store: StoreOf<WatchRecordingsFeature>
    @State private var isFileImporterPresented = false
    @State private var isBulkPasteExpanded = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("词汇或家人称呼", text: $store.newVocabTerm)
                        .accessibilityIdentifier("vocab-term-field")
                    TextField("备注或英文写法（选填）", text: $store.newVocabNote)
                        .accessibilityIdentifier("vocab-note-field")
                    Button {
                        store.send(.addSingleVocabulary)
                    } label: {
                        Label("添加词汇", systemImage: "plus.circle")
                    }
                    .disabled(store.isSavingVocabulary || store.newVocabTerm.nonBlank == nil)
                    .accessibilityIdentifier("save-single-vocab")
                } footer: { Text("例如添加宝宝的小名，帮助 Mac 听准称呼。") }

                Section {
                    Button {
                        isFileImporterPresented = true
                    } label: {
                        Label("从文件导入", systemImage: "doc")
                    }
                    .accessibilityIdentifier("upload-vocab-file")
                    DisclosureGroup("粘贴多行文字", isExpanded: $isBulkPasteExpanded) {
                        TextField("每行一个词，可在冒号后写备注", text: $store.bulkVocabText, axis: .vertical)
                            .lineLimit(3...8)
                            .accessibilityIdentifier("bulk-vocab-field")
                        Button("导入") { store.send(.uploadBulkVocabulary) }
                            .disabled(store.bulkVocabText.nonBlank == nil)
                            .accessibilityIdentifier("submit-bulk-vocab")
                    }
                }
                .disabled(store.isSavingVocabulary)

                Section("已添加（\(store.vocabulary.count)）") {
                    ForEach(store.vocabulary) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.term)
                            if let note = item.note?.nonBlank { Text(note).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) { store.send(.deleteVocabulary(item.id)) }
                        }
                    }
                }
            }
            .navigationTitle("日常词汇表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        store.send(.closeVocabulary)
                    } label: {
                        Label("完成", systemImage: "checkmark")
                    }
                    .accessibilityIdentifier("close-watch-vocabulary")
                }
            }
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: [.plainText, .commaSeparatedText, .utf8TabSeparatedText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed { url.stopAccessingSecurityScopedResource() }
                    }
                    if let data = try? Data(contentsOf: url),
                       let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
                        store.send(.importVocabularyFileText(text))
                    } else {
                        store.send(.failed("无法读取所选文本文件，请保存为 UTF-8 编码的 .txt 或 .csv 文件。"))
                    }
                case .failure(let err):
                    if (err as NSError).code != NSUserCancelledError { store.send(.failed(err.localizedDescription)) }
                }
            }
        }
        .tint(TrailStyle.accent)
        .presentationDragIndicator(.visible)
    }
}
