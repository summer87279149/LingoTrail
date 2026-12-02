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
    @State private var selectionNotice: String?
    @FocusState private var followUpFocused: Bool

    private var answers: [StudyMessage] {
        item.snapshot?.messages.filter { $0.role != "system" }.sorted { $0.messageIndex < $1.messageIndex } ?? []
    }

    private var canSelectTerms: Bool {
        item.revision != nil && !item.isDiscarded
            && !item.commands.contains {
                $0.draft.type == .replaceInput
                    && $0.state != "acknowledged"
                    && $0.state != "cancelled"
            }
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
                if !item.isDiscarded, !item.activeOccurrences.isEmpty {
                    addedVocabularyCard
                }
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
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(TrailStyle.paper)
        .navigationTitle("学习详情")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.send(.openCapture)
                } label: {
                    Label("再拍一张", systemImage: "camera.fill")
                }
            }
            .visibilityPriority(.high)

            ToolbarOverflowMenu {
                Button {
                    store.send(.openVocabularyLibrary)
                } label: {
                    Label("查看词库", systemImage: "books.vertical")
                }

                if !item.isDiscarded {
                    Button {
                        beginEditing()
                    } label: {
                        Label("修改原文", systemImage: "pencil")
                    }
                    .disabled(!canEditOriginal)

                    Button(role: .destructive) {
                        send(.init(type: .discard))
                    } label: {
                        Label("移到已放弃", systemImage: "eye.slash")
                    }
                }

                Button {
                    store.send(.connectAutomatically)
                    if item.revision != nil { store.send(.refresh(item.id)) }
                    store.send(.flush(force: true))
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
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
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            editOriginal = false
                        } label: {
                            Label("取消", systemImage: "xmark")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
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
                        } label: {
                            Label("保存", systemImage: "checkmark")
                        }
                        .disabled(editedOriginal.nonBlank == nil)
                    }
                }
            }
            .tint(TrailStyle.accent)
            .presentationDragIndicator(.visible)
        }
        .task(id: shouldObserveLiveStream) {
            if shouldObserveLiveStream {
                await store.send(.observe(item.id)).finish()
            }
        }
        .safeAreaInset(edge: .bottom) {
            if canContinue {
                promptBar
            }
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
        VStack(alignment: .leading, spacing: 10) {
            Label(sourceLabelText, systemImage: sourceIconName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(TrailStyle.accent)
            if let currentSelected = item.latestInput.selectedText.nonBlank, canSelectTerms {
                SelectableSourceTextView(
                    text: currentSelected,
                    style: .headline,
                    onAddSelection: { selected in
                        addFreeSelection(
                            selected,
                            originKind: "source_text",
                            anchorField: "selected_text",
                            messageId: nil
                        )
                    },
                    onAskFollowUp: { selected in
                        fillFollowUp(selected)
                    }
                )
            } else {
                Text(item.latestInput.selectedText.nonBlank ?? "等待大模型识图提取原句…")
                    .font(.system(.title2, design: .serif).weight(.medium))
                    .foregroundStyle(TrailStyle.ink)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
            }
            if let context = item.latestInput.contextText {
                DisclosureGroup("查看前后文") {
                    if canSelectTerms {
                        SelectableSourceTextView(
                            text: context,
                            style: .context,
                            onAddSelection: { selected in
                                addFreeSelection(
                                    selected,
                                    originKind: "source_text",
                                    anchorField: "context_text",
                                    messageId: nil
                                )
                            },
                            onAskFollowUp: { selected in
                                fillFollowUp(selected)
                            }
                        )
                    } else {
                        Text(context).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                .font(.subheadline)
            }
            if canSelectTerms {
                Text("长按原句或下方讲解可选词“加入学习”或“追问这词”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let notice = selectionNotice {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                    Text(notice)
                        .font(.caption)
                    Spacer()
                    Button {
                        selectionNotice = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(TrailStyle.forest)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 8))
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

    private var addedVocabularyCard: some View {
        let occurrences = item.activeOccurrences
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("已加入词库 (\(occurrences.count))", systemImage: "character.book.closed.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(TrailStyle.accent)
                Spacer()
                Button {
                    store.send(.openVocabularyLibrary)
                } label: {
                    Text("查看词库")
                        .font(.caption.weight(.medium))
                }
            }
            TrailFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(occurrences) { occ in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(occ.canonicalExpression)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(TrailStyle.forest)
                                if !occ.surfaceText.isEmpty,
                                   occ.surfaceText.normalizedLookupKey != occ.canonicalExpression.normalizedLookupKey {
                                    Text("(\(occ.surfaceText))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let meaning = (occ.senseSummary ?? occ.contextualMeaning)?.nonBlank {
                                Text(meaning)
                                    .font(.caption)
                                    .foregroundStyle(TrailStyle.ink.opacity(0.85))
                                    .lineLimit(1)
                            } else if occ.id.hasPrefix("pending:") {
                                Text("正在还原原型并配释义…")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button {
                            removeOccurrence(occ)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(TrailStyle.forest.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("移出词库 \(occ.canonicalExpression)")
                        .accessibilityIdentifier("remove-occurrence-\(occ.canonicalExpression)")
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(TrailStyle.lime, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(TrailStyle.accent.opacity(0.55), lineWidth: 1)
                    )
                }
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
                    let allowMessageSelection = canSelectTerms
                        && message.role == "assistant"
                        && ["completed", "imported"].contains(message.generationStatus)
                        && message.inputVersion == item.currentInputVersion
                    MarkdownAnswer(
                        markdown: message.contentMarkdown,
                        onAddSelection: allowMessageSelection ? { selected in
                            addFreeSelection(
                                selected,
                                originKind: "assistant_suggestion",
                                anchorField: "message",
                                messageId: message.id
                            )
                        } : nil,
                        onAskFollowUp: allowMessageSelection ? { selected in
                            fillFollowUp(selected)
                        } : nil
                    )
                }
                if message.role == "assistant",
                   !item.isDiscarded,
                   message.inputVersion == item.currentInputVersion,
                   !message.candidates.isEmpty {
                    candidatePillsSection(for: message)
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
                } else if let term = (command.draft.canonicalExpression ?? command.draft.surfaceText)?.nonBlank {
                    Text("词条：\(term)").font(.subheadline).textSelection(.enabled)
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
        case .addOccurrence, .editOccurrence:
            LabeledContent("词库变更", value: command.draft.canonicalExpression ?? command.draft.surfaceText ?? "移出词条")
        default:
            LabeledContent("Mac 上的状态", value: snapshot.event.status == "discarded" ? "已放弃" : "在学习列表中")
        }
    }

    @ViewBuilder
    private func candidatePillsSection(for message: StudyMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("待点候选（点一下加入词库，不点不入库）")
                .font(.caption)
                .foregroundStyle(.secondary)
            TrailFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(message.candidates) { cand in
                    let matchedOcc = item.matchingActiveOccurrence(for: cand)
                    let isAdded = matchedOcc != nil
                    Button {
                        if let occ = matchedOcc {
                            removeOccurrence(occ)
                        } else {
                            addCandidate(cand, message: message)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isAdded ? "checkmark.circle.fill" : "plus.circle")
                                .font(.footnote.weight(.semibold))
                            Text(cand.canonicalExpression)
                                .font(.subheadline.weight(isAdded ? .semibold : .medium))
                            if let gloss = cand.shortGloss?.nonBlank {
                                Text("· " + gloss)
                                    .font(.caption)
                                    .foregroundStyle(isAdded ? TrailStyle.forest.opacity(0.9) : .secondary)
                                    .lineLimit(1)
                            }
                            if isAdded {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(TrailStyle.forest)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            isAdded ? TrailStyle.lime : TrailStyle.paper,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isAdded ? TrailStyle.accent : Color(uiColor: .separator).opacity(0.55),
                                    lineWidth: 1
                                )
                        )
                        .foregroundStyle(isAdded ? TrailStyle.forest : TrailStyle.ink)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isAdded ? "已加入词库 \(cand.canonicalExpression)，点按移出" : "加入词库 \(cand.canonicalExpression)")
                    .accessibilityIdentifier("candidate-pill-\(cand.canonicalExpression)")
                }
            }
        }
        .padding(.top, 2)
    }

    private func addCandidate(_ cand: MessageCandidate, message: StudyMessage) {
        selectionNotice = nil
        let draft = CommandDraft(
            type: .addOccurrence,
            inputVersion: message.inputVersion,
            messageId: message.id,
            originKind: cand.originKind,
            anchorField: cand.anchorField,
            surfaceText: cand.surfaceText,
            canonicalExpression: cand.canonicalExpression,
            occurrenceKind: cand.kind,
            senseSummary: cand.shortGloss,
            contextualMeaning: cand.shortGloss
        )
        send(draft)
    }

    private func addFreeSelection(
        _ rawText: String,
        originKind: String,
        anchorField: String,
        messageId: String?
    ) {
        let cleaned = rawText.trimmed
        guard !cleaned.isEmpty else { return }
        guard cleaned.containsASCIILetter else {
            selectionNotice = "请选择英文单词或短语加入词库（中文可点“追问这词”）。"
            return
        }
        guard canSelectTerms else { return }
        let version = item.currentInputVersion
        let resolvedMessageID = messageId ?? answers.last(where: {
            $0.role == "assistant"
                && ["completed", "imported"].contains($0.generationStatus)
                && $0.inputVersion == version
        })?.id
        if originKind == "assistant_suggestion" && resolvedMessageID == nil {
            return
        }
        selectionNotice = "已将“\(cleaned)”加入词库（Mac 自动还原原型并配中文释义）"
        let draft = CommandDraft(
            type: .addOccurrence,
            inputVersion: version,
            messageId: resolvedMessageID,
            originKind: originKind,
            anchorField: anchorField,
            surfaceText: cleaned
        )
        send(draft)
    }

    private func removeOccurrence(_ occ: StudyOccurrence) {
        selectionNotice = nil
        if occ.id.hasPrefix("pending:") {
            let cmdID = String(occ.id.dropFirst("pending:".count))
            if let cmd = item.commands.first(where: { $0.id == cmdID }) {
                if cmd.state == "queued" && cmd.body == nil {
                    store.send(.cancelQueuedOccurrence(cmdID))
                } else {
                    selectionNotice = "正在与 Mac 确认这条词库变更，请几秒后再点移出。"
                    if cmd.state == "queued" {
                        store.send(.connectAutomatically)
                        store.send(.flush(force: true))
                    }
                }
                return
            }
            store.send(.cancelQueuedOccurrence(cmdID))
            return
        }
        let draft = CommandDraft(
            type: .editOccurrence,
            occurrenceId: occ.id,
            itemId: occ.itemId.nonBlank,
            senseId: occ.senseId?.nonBlank,
            occurrenceStatus: "dismissed"
        )
        send(draft)
    }

    private func fillFollowUp(_ rawText: String) {
        let word = rawText.trimmed
        guard !word.isEmpty else { return }
        if let existing = followUp.nonBlank {
            followUp = "\(existing) “\(word)”"
        } else {
            followUp = "“\(word)” 在这里怎么理解？"
        }
        followUpFocused = true
    }

    private var promptBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("接着问…", text: $followUp, axis: .vertical)
                .focused($followUpFocused)
                .lineLimit(1...4)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(TrailStyle.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color(uiColor: .separator).opacity(0.45), lineWidth: 1)
                        .allowsHitTesting(false)
                }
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
                    .font(.system(size: 30, weight: .medium))
                    .frame(width: 44, height: 44)
            }
            .disabled(followUp.nonBlank == nil || savingFollowUp)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func send(_ draft: CommandDraft) { store.send(.change(item.id, draft)) }
}
