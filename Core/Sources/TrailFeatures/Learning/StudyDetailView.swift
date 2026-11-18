import ComposableArchitecture
import SwiftUI
import TrailDomain

struct StudyDetailView: View {
    let item: LocalStudy
    let isPaired: Bool
    let store: StoreOf<LibraryFeature>
    @Environment(\.scenePhase) private var scenePhase
    @State private var followUp = ""
    @State private var savingFollowUp = false
    @State private var editOriginal = false
    @State private var editedOriginal = ""
    @State private var editedContext = ""

    private var answers: [StudyMessage] {
        item.snapshot?.messages.filter { $0.role != "system" }.sorted { $0.messageIndex < $1.messageIndex } ?? []
    }

    private var canContinue: Bool {
        item.revision != nil && item.snapshot?.currentInput != nil && !item.isDiscarded
            && !answers.contains(where: \.isRunning)
            && !item.commands.contains { [.replaceInput, .ask, .regenerate].contains($0.draft.type) && $0.state != "acknowledged" }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sourceCard
                if let command = item.commands.first(where: { $0.state == "needs_attention" }) {
                    rejected(command)
                }
                conversation
                if !item.isDiscarded, answers.contains(where: { $0.canFavorite }) {
                    DisclosureGroup("学习标记") { metadata }
                }
                if item.isDiscarded {
                    Button("恢复到学习列表") { send(.init(type: .restore)) }
                        .buttonStyle(TrailPrimaryButton())
                        .disabled(item.commands.last?.draft.type == .restore)
                }
            }
            .frame(maxWidth: 650)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(TrailStyle.paper)
        .navigationTitle("这次学习")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !item.isDiscarded {
                        Button("修改原文", systemImage: "pencil") { beginEditing() }
                            .disabled(!canEditOriginal)
                        Button("移到已放弃", systemImage: "eye.slash") { send(.init(type: .discard)) }
                    }
                    Button("刷新", systemImage: "arrow.clockwise") {
                        store.send(.connectAutomatically)
                        if item.revision != nil { store.send(.refresh(item.id)) }
                        store.send(.flush(force: true))
                    }
                } label: {
                    Label("学习操作", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $editOriginal) {
            NavigationStack {
                Form {
                    TextField("原文", text: $editedOriginal, axis: .vertical).lineLimit(3...8)
                    TextField("前后文", text: $editedContext, axis: .vertical).lineLimit(3...8)
                }
                .navigationTitle("修改原文")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { editOriginal = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            guard let text = editedOriginal.nonBlank else { return }
                            var input = item.latestInput
                            input.selectedText = text
                            input.contextText = editedContext.nonBlank
                            if item.revision == nil {
                                store.send(.supplyOriginal(item.id, input))
                            } else {
                                send(.init(type: .replaceInput, input: input))
                            }
                            editOriginal = false
                        }
                        .disabled(editedOriginal.nonBlank == nil)
                    }
                }
            }
        }
        .task(id: shouldObserveLiveStream) {
            if shouldObserveLiveStream {
                await store.send(.observe(item.id)).finish()
            }
        }
        .safeAreaInset(edge: .bottom) {
            bottomActions
        }
        .refreshable {
            await store.send(.connectAutomatically).finish()
            if item.revision != nil { await store.send(.refresh(item.id)).finish() }
            await store.send(.flush(force: true)).finish()
        }
    }

    private var shouldObserveLiveStream: Bool {
        guard scenePhase == .active, isPaired, item.revision != nil, !item.isDiscarded else { return false }
        if item.snapshot == nil || answers.isEmpty { return true }
        if answers.contains(where: \.isRunning) { return true }
        if item.commands.contains(where: { $0.state != "acknowledged" && $0.state != "cancelled" }) { return true }
        return false
    }

    private var canEditOriginal: Bool {
        if item.revision != nil { return canContinue }
        return item.commands.contains {
            $0.draft.type == .createEvent && $0.body == nil
                && $0.state != "sending" && $0.errorCode != "reading_photo"
        }
    }

    private func beginEditing() {
        editedOriginal = item.latestInput.selectedText
        editedContext = item.latestInput.contextText ?? ""
        editOriginal = true
    }

    private var sourceLabelText: String {
        if item.resolvedSource == "watch" {
            return "手表对话 · " + item.resolvedMode.title
        }
        if let photo = item.input.contextPayload {
            return photo.sceneCategory == .other ? "照片原文" : photo.sceneCategory.title
        }
        return item.input.selectedText.isEmpty ? "仅提问" : "Siri 提问"
    }

    private var sourceIconName: String {
        switch item.resolvedSource {
        case "watch": "waveform"
        case "siri": "sparkles"
        default: "text.below.photo"
        }
    }

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(sourceLabelText, systemImage: sourceIconName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(TrailStyle.accent)
            Text(item.latestInput.selectedText.nonBlank ?? "等待大模型识图提取原句…")
                .font(.system(.title2, design: .serif).weight(.medium))
                .foregroundStyle(TrailStyle.ink)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            if let context = item.latestInput.contextText {
                DisclosureGroup("查看前后文") {
                    Text(context).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .font(.subheadline)
            }
            if item.revision == nil {
                if let failure = item.commands.first(where: { $0.state == "queued" && $0.lastError != nil })?.lastError {
                    Label(failure, systemImage: "clock").font(.subheadline)
                    Button("立即重试") {
                        store.send(.connectAutomatically)
                        store.send(.flush(force: true))
                    }
                } else if !isPaired {
                    Label("已保存在手机，连上 Mac 后自动发送", systemImage: "clock")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else if !item.commands.contains(where: { $0.state == "needs_attention" }) {
                    let progressTitle: String = if item.resolvedSource == "watch" {
                        "正在发送到 Mac…"
                    } else if item.input.contextPayload?.ocrEngine == "model" && item.latestInput.selectedText.nonBlank == nil {
                        "正在由大模型识图并生成讲解…"
                    } else {
                        "正在发送到 Mac 生成讲解…"
                    }
                    ProgressView(progressTitle).font(.subheadline)
                }
            } else if item.commands.contains(where: { ["queued", "sending"].contains($0.state) }) {
                Label("有修改等待发送", systemImage: "clock")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .trailCard()
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("熟悉度") {
                Picker("熟悉度", selection: Binding(get: { item.rating }, set: { send(.init(type: .rate, masteryRating: $0)) })) {
                    ForEach(0...5, id: \.self) { Text(String($0)).tag($0) }
                }
                .labelsHidden()
            }
            Divider()
            LabeledContent("学习原因") {
                Picker("学习原因", selection: Binding(get: { item.reason }, set: { send(.init(type: .setReason, learningReason: $0)) })) {
                    Text("未填写").tag(LearningReason?.none)
                    ForEach(LearningReason.allCases) { reason in Text(reason.title).tag(Optional(reason)) }
                }
                .labelsHidden()
            }
        }
        .trailCard()
    }

    @ViewBuilder private var conversation: some View {
        if answers.isEmpty {
            if let question = item.question, !question.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("你的问题").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(question).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .trailCard()
            }
            if item.revision != nil, !item.isDiscarded {
                ProgressView("正在取回讲解…").frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        ForEach(answers) { message in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(message.role == "user" ? "你的问题" : "讲解")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(TrailStyle.accent)
                    if let current = item.snapshot?.currentInput?.version, current != message.inputVersion {
                        Text("依据旧原文").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if message.canFavorite && !item.isDiscarded {
                        Button {
                            send(.init(type: .favorite, messageId: message.id, value: !item.favorited(message)))
                        } label: {
                            Label(item.favorited(message) ? "取消收藏" : "收藏",
                                  systemImage: item.favorited(message) ? "bookmark.fill" : "bookmark")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                    }
                }
                if !message.contentMarkdown.isEmpty {
                    MarkdownAnswer(markdown: message.contentMarkdown)
                        .textSelection(.enabled)
                }
                if message.isRunning {
                    ProgressView("正在生成讲解…").font(.subheadline)
                }
                if ["failed", "interrupted"].contains(message.generationStatus) {
                    Text(message.generationStatus == "failed" ? "讲解未完成，可以重新试一次。" : "讲解中断，已有的内容还在。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        if message.generationInputKind == "photo" && message.generationStatus == "failed" {
                            Button("带图重新讲解") {
                                if let version = item.snapshot?.currentInput?.version {
                                    send(.init(type: .regenerate, inputVersion: version, replyToMessageId: message.id, usePhoto: true))
                                }
                            }
                            .disabled(!canContinue || item.isDiscarded)
                        }
                        Button(message.generationInputKind == "photo" && message.generationStatus == "failed" ? "仅按文字重讲" : "重新讲解") {
                            if let version = item.snapshot?.currentInput?.version {
                                send(.init(type: .regenerate, inputVersion: version, replyToMessageId: message.id, usePhoto: false))
                            }
                        }
                        .disabled(!canContinue || item.isDiscarded)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailCard()
        }
        ForEach(item.commands.filter { $0.draft.type == .ask && $0.state != "needs_attention" }) { queued in
            if let question = queued.draft.question {
                VStack(alignment: .leading, spacing: 6) {
                    Text("你的追问").font(.subheadline.weight(.semibold)).foregroundStyle(TrailStyle.accent)
                    Text(question).textSelection(.enabled)
                    Text(queued.state == "acknowledged" ? "已发到 Mac，正在取回记录" : "已暂存，等待 Mac")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .trailCard()
            }
        }
    }

    private func rejected(_ command: QueuedCommand) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(command.lastError ?? "这次修改需要处理。", systemImage: "exclamationmark.circle")
                .font(.subheadline).foregroundStyle(.red)
            if command.errorCode == "unpaired" {
                Button("重试自动连接 Mac") {
                    store.send(.connectAutomatically)
                    store.send(.flush(force: true))
                }
            } else if command.errorCode == "revision_conflict", let snapshot = item.snapshot {
                conflictDetails(command, snapshot)
                Button("用我的修改") { store.send(.resolve(command.id, item.id, snapshot.event.revision, true)) }
                Button("保留 Mac 上的内容") { store.send(.resolve(command.id, item.id, snapshot.event.revision, false)) }
            } else if command.draft.type == .createEvent && canEditOriginal {
                Button("补上或修改原文") { beginEditing() }
            } else if command.draft.type != .createEvent {
                if let question = command.draft.question {
                    Text(question).font(.subheadline).textSelection(.enabled)
                }
                Button("撤回这次修改", role: .destructive) { store.send(.cancelRejected(command.id)) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .trailCard()
    }

    @ViewBuilder private func conflictDetails(_ command: QueuedCommand, _ snapshot: EventSnapshot) -> some View {
        switch command.draft.type {
        case .replaceInput:
            LabeledContent("Mac 上的原文", value: snapshot.currentInput?.selectedText ?? "")
            LabeledContent("我要改成", value: command.draft.input?.selectedText ?? "")
        case .rate:
            LabeledContent("Mac 上的熟悉度", value: String(snapshot.event.masteryRating))
            LabeledContent("我要改成", value: String(command.draft.masteryRating ?? 0))
        case .setReason:
            LabeledContent("Mac 上的原因", value: snapshot.event.learningReason?.title ?? "未填写")
            LabeledContent("我要改成", value: command.draft.learningReason?.title ?? "未填写")
        case .favorite:
            let favorited = snapshot.messages.first(where: { $0.id == command.draft.messageId })?.favoritedAtMs != nil
            LabeledContent("Mac 上的收藏", value: favorited ? "已收藏" : "未收藏")
            LabeledContent("我要改成", value: command.draft.value == true ? "已收藏" : "未收藏")
        case .ask:
            Text(command.draft.question ?? "").textSelection(.enabled)
        default:
            LabeledContent("Mac 上的状态", value: snapshot.event.status == "discarded" ? "已放弃" : "在学习列表中")
        }
    }

    private var bottomActions: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Button { store.send(.openCapture) } label: {
                Image(systemName: "camera.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 50, height: 50)
                    .foregroundStyle(TrailStyle.forest)
                    .background(TrailStyle.lime, in: Circle())
            }
            .accessibilityLabel("再拍一张")
            .buttonStyle(.plain)
            if canContinue {
                prompt
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: 650)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var prompt: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("接着问…", text: $followUp, axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(TrailStyle.surface, in: RoundedRectangle(cornerRadius: 12))
            Button {
                if let question = followUp.nonBlank, let version = item.snapshot?.currentInput?.version {
                    let last = answers.last(where: { $0.role == "assistant" && $0.inputVersion == version })
                    let draft = CommandDraft(type: .ask, question: question, inputVersion: version, replyToMessageId: last?.id)
                    savingFollowUp = true
                    Task {
                        await store.send(.change(item.id, draft)).finish()
                        if store.error == nil && followUp.nonBlank == question { followUp = "" }
                        savingFollowUp = false
                    }
                }
            } label: {
                Label("发送追问", systemImage: "arrow.up.circle.fill")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 28, weight: .medium))
                    .frame(width: 44, height: 44)
            }
            .disabled(followUp.nonBlank == nil || savingFollowUp)
        }

    }

    private func send(_ draft: CommandDraft) { store.send(.change(item.id, draft)) }
}
