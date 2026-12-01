import SwiftUI

struct QuestionNativeView: View {
    @ObservedObject var store: QuestionStore
    let onNavigate: (QANavigationIntent) -> Void
    @Environment(\.nativeContentPresentation) private var contentPresentation
    @ScaledMetric(relativeTo: .subheadline) private var detailSummaryPointSize: CGFloat = 15

    @ObservedObject private var downloadManager = OfflineDownloadManager.shared
    @State private var showsOfflineSheet = false
    @State private var isOfflineCached = false

    var body: some View {
        Group {
            if store.question != nil {
                questionContent
            } else {
                switch store.initialLoad {
                case let .failed(message):
                    QAErrorState(message: message, actionTitle: "重试") {
                        Task { await store.refresh() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.nativeSystemGroupedBackground.ignoresSafeArea())
                case .idle, .loading, .loaded:
                    VStack {
                        Spacer()
                        ProgressView("正在加载问题")
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.nativeSystemGroupedBackground.ignoresSafeArea())
                }
            }
        }
        .background(Color.nativeSystemGroupedBackground.ignoresSafeArea())
        .navigationTitle(store.question?.title.isEmpty == false ? (store.question?.title ?? "问题") : "问题")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let question = store.question {
                ToolbarItem(placement: .topBarTrailing) {
                    if downloadManager.activeQuestionID == question.id {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            showsOfflineSheet = true
                        } label: {
                            Image(systemName: isOfflineCached ? "arrow.down.circle.fill" : "arrow.down.circle")
                                .foregroundStyle(isOfflineCached ? Color.accentColor : Color.primary)
                        }
                        .accessibilityLabel(isOfflineCached ? "已离线缓存" : "离线缓存此问题")
                    }
                }
            }
        }
        .confirmationDialog("离线缓存此问题", isPresented: $showsOfflineSheet, titleVisibility: .visible) {
            ForEach(OfflineDownloadTarget.allCases) { target in
                Button(target.title) {
                    if let question = store.question {
                        downloadManager.startDownload(
                            questionID: question.id,
                            targetCount: target,
                            repository: store.repository
                        )
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将离线缓存问题详情、指定条数的高赞回答全文及配图。无网络时可在「设置 -> 离线缓存」中随时阅读。")
        }
        .task {
            await store.loadIfNeeded()
            if let question = store.question {
                isOfflineCached = await OfflineStorageService.shared.isQuestionCached(questionID: question.id)
            }
        }
        .onChange(of: downloadManager.activeQuestionID) { _, activeID in
            if activeID == nil, let qid = store.question?.id {
                Task {
                    isOfflineCached = await OfflineStorageService.shared.isQuestionCached(questionID: qid)
                }
            }
        }
        .alert(item: messageBinding) { message in
            Alert(
                title: Text("操作结果"),
                message: Text(message.text),
                dismissButton: .default(Text("知道了")) { store.dismissMessage() }
            )
        }
    }

    @ViewBuilder
    private var questionContent: some View {
        if let question = store.question {
            List {
                VStack(alignment: .leading, spacing: 14) {
                    Text(question.title)
                        .font(NativeTypography.pageTitle(scale: contentPresentation.fontScale))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    if !question.detailBlocks.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                    store.isDetailExpanded.toggle()
                                }
                            } label: {
                                HStack {
                                    Text("问题描述")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .rotationEffect(.degrees(store.isDetailExpanded ? 180 : 0))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if store.isDetailExpanded {
                                QABodyView(
                                    blocks: question.detailBlocks,
                                    segmentSubject: .question(question.id),
                                    onNavigate: onNavigate
                                )
                                .transition(.opacity)
                            } else {
                                Text(question.plainTextDetail)
                                    .font(.system(size: (detailSummaryPointSize - 1) * contentPresentation.fontScale))
                                    .lineSpacing(contentPresentation.extraLineSpacing(
                                        for: (detailSummaryPointSize - 1) * contentPresentation.fontScale
                                    ))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .transition(.opacity)
                            }
                        }
                    }

                    if !question.topics.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(question.topics) { topic in
                                    if let url = topic.url {
                                        Button(topic.name) { onNavigate(.endorsement(url)) }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                    } else {
                                        Text(topic.name)
                                            .font(.caption)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(.quaternary, in: Capsule())
                                    }
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }

                    QAQuestionStats(question: question)
                }
                .padding(.vertical, 6)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.nativeSystemGroupedBackground)

                Section {
                    if store.answers.isEmpty && store.nextPage == .loading {
                        ForEach(0..<4, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 9) {
                                    Circle().frame(width: 30, height: 30)
                                    VStack(alignment: .leading, spacing: 3) {
                                        RoundedRectangle(cornerRadius: 4).frame(width: 90, height: 14)
                                        RoundedRectangle(cornerRadius: 3).frame(width: 130, height: 10)
                                    }
                                }
                                RoundedRectangle(cornerRadius: 4).frame(height: 16)
                                RoundedRectangle(cornerRadius: 4).frame(height: 16)
                                RoundedRectangle(cornerRadius: 3).frame(width: 100, height: 12)
                            }
                            .foregroundStyle(.secondary.opacity(0.3))
                            .redacted(reason: .placeholder)
                            .nativeFeedCardItem(cornerRadius: 14)
                        }
                    } else {
                        // 通用分页骨架：回答卡片行 + 触底加载 + footer（加载/错误/空态）
                        PagingListContent(
                            source: store,
                            rowContent: { answer, _ in
                                Button {
                                    onNavigate(.answer(store.answerRoute(for: answer)))
                                } label: {
                                    QAAnswerPreviewRow(answer: answer)
                                }
                                .buttonStyle(.plain)
                                .nativeFeedCardItem(cornerRadius: 14)
                            },
                            loadingMessage: "正在加载回答",
                            footerLoadingMessage: "正在加载更多",
                            emptyMessage: "还没有回答",
                            emptySystemImage: "bubble.left",
                            showsLoadingRow: false
                        )
                    }
                } header: {
                    Picker("回答排序", selection: sortBinding) {
                        ForEach(QuestionAnswerSort.allCases) { sort in
                            Text(sort.title).tag(sort)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(Color.clear)
                    .textCase(nil)
                }

                // 底部安全空隙：为悬浮操作栏预留内容展示空间
                Color.clear
                    .frame(height: 88)
                    .listRowBackground(Color.nativeSystemGroupedBackground)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.nativeSystemGroupedBackground.ignoresSafeArea())
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .refreshable { await store.refresh() }
            .overlay(alignment: .bottom) {
                QuestionActionBar(
                    question: question,
                    followInFlight: store.isFollowMutationInFlight,
                    onFollow: { Task { await store.toggleFollowing() } },
                    onWrite: {
                        onNavigate(.writeAnswer(.init(questionID: question.id, questionTitle: question.title)))
                    },
                    onComments: {
                        onNavigate(.comments(CommentThreadRouteDTO(
                            subject: .question(question.id),
                            shareContext: CommentShareContextDTO(
                                title: question.title,
                                excerpt: QARichContentParser.plainText(question.detailHTML),
                                sourceURL: URL(string: "https://www.zhihu.com/question/\(question.id)")!
                            )
                        )))
                    },
                    onShare: {
                        if let url = URL(string: "https://www.zhihu.com/question/\(question.id)") {
                            onNavigate(.share(url))
                        }
                    }
                )
            }
        }
    }

    private var sortBinding: Binding<QuestionAnswerSort> {
        Binding(
            get: { store.sort },
            set: { value in
                Task {
                    await store.selectSort(value)
                }
            }
        )
    }

    private var messageBinding: Binding<QAUserMessage?> {
        Binding(get: { store.message }, set: { _ in store.dismissMessage() })
    }
}

private struct QAQuestionStats: View {
    let question: QuestionDTO

    var body: some View {
        HStack(spacing: 8) {
            statBadge(systemName: "doc.text", label: "回答", value: question.answerCount)
            statBadge(systemName: "eye", label: "浏览", value: question.visitCount)
            statBadge(systemName: "person.2", label: "关注", value: question.followerCount)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func statBadge(systemName: String, label: String, value: Int) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text("\(value.formatted(.number.notation(.compactName))) \(label)")
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.nativeSecondarySystemGroupedBackground, in: Capsule())
    }
}

private struct QAAnswerPreviewRow: View {
    let answer: AnswerPreviewDTO
    @Environment(\.nativeContentPresentation) private var presentation

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 10) {
                AsyncImage(url: answer.author.avatarURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "person.crop.circle.fill")
                        .resizable()
                        .foregroundStyle(.tertiary)
                }
                .frame(width: 28, height: 28)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 1) {
                    Text(answer.author.displayName)
                        .font(NativeTypography.authorName(scale: presentation.fontScale))
                        .foregroundStyle(.primary)
                    if !answer.author.headline.isEmpty {
                        Text(answer.author.headline)
                            .font(NativeTypography.footnote(scale: presentation.fontScale))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !answer.excerpt.isEmpty {
                let renderedPointSize = 13.5 * presentation.fontScale
                Text(answer.excerpt)
                    .font(NativeTypography.feedExcerpt(scale: presentation.fontScale))
                    .foregroundStyle(.secondary)
                    .lineSpacing(presentation.extraLineSpacing(for: renderedPointSize) * 0.45)
                    .lineLimit(presentation.feedExcerptLines)
            }

            HStack(spacing: 6) {
                Text("\(answer.voteUpCount) 赞同 · \(answer.commentCount) 评论")
                    .font(NativeTypography.caption(scale: presentation.fontScale))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .contentShape(Rectangle())
    }
}

private struct QuestionActionBar: View {
    let question: QuestionDTO
    let followInFlight: Bool
    let onFollow: () -> Void
    let onWrite: () -> Void
    let onComments: () -> Void
    let onShare: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            action(
                question.isFollowing ? "checkmark" : "plus",
                label: question.isFollowing ? "已关注" : "关注",
                selected: question.isFollowing,
                action: onFollow
            )
            .disabled(followInFlight)

            Button(action: onWrite) {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 14, weight: .semibold))
                    Text("写回答")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("写回答")

            action(
                "bubble.left",
                count: question.commentCount,
                selected: false,
                action: onComments
            )

            action(
                "square.and.arrow.up",
                label: "分享",
                selected: false,
                action: onShare
            )
        }
        // 悬浮液态玻璃胶囊操作栏：不再全宽铺底，彻底去掉底部白条
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .liquidGlassCapsule(ignoreToggle: true)
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.15), radius: 10, x: 0, y: 4)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private func action(
        _ systemName: String,
        count: Int? = nil,
        label: String? = nil,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: systemName)
                    .font(.system(size: 19, weight: selected ? .semibold : .regular))
                Text(label ?? count.map(String.init) ?? "")
                    .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                    .lineLimit(1)
            }
            .frame(minWidth: 44, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
    }
}

struct QAErrorState: View {
    let message: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.secondary)
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button(actionTitle, action: action).buttonStyle(.borderedProminent)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
