import SwiftUI
import UIKit

struct AnswerNativeView: View {
    @ObservedObject var store: AnswerStore
    let pinAnswerDate: Bool
    let onNavigate: (QANavigationIntent) -> Void

    @State private var showsCollections = false
    @Environment(\.nativeContentPresentation) private var contentPresentation

    var body: some View {
        Group {
            if let content = store.content {
                loaded(content)
            } else {
                switch store.loadState {
                case let .failed(message):
                    QAErrorState(message: message, actionTitle: "重试") {
                        Task { await store.retry() }
                    }
                case .idle, .loading, .loaded:
                    ProgressView("正在加载正文")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // 保留深浅色阅读器底色（nativeSystemBackground），仅向底部延伸；
                        // 顶部交给导航栏材料，避免 ignoresSafeArea 顶到导航栏下盖住高斯模糊
                        .background(Color.nativeSystemBackground.ignoresSafeArea(edges: .bottom))
                }
            }
        }
        .navigationTitle(store.initialRoute.kind == .answer ? "回答" : "文章")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.loadIfNeeded() }
        .sheet(isPresented: $showsCollections) {
            QACollectionsSheet(store: store)
        }
        .alert(item: messageBinding) { message in
            Alert(
                title: Text("操作结果"),
                message: Text(message.text),
                dismissButton: .default(Text("知道了")) { store.dismissMessage() }
            )
        }
    }

    private func loaded(_ content: AnswerDTO) -> some View {
        let metadata = QAMetadataPlacement(pinAnswerDate: pinAnswerDate)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if content.route.kind == .answer {
                    Button {
                        if let questionID = content.questionID {
                            onNavigate(.question(QuestionRouteDTO(questionID: questionID, provisionalTitle: content.title)))
                        }
                    } label: {
                        Text(content.title)
                            .font(NativeTypography.readingTitle(scale: contentPresentation.fontScale))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                            .lineSpacing(5)
                    }
                    .buttonStyle(.plain)
                    .disabled(content.questionID == nil)
                    .padding(.bottom, 2)
                } else {
                    Text(content.title)
                        .font(NativeTypography.readingTitle(scale: contentPresentation.fontScale))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .lineSpacing(5)
                        .padding(.bottom, 2)
                }

                QAAuthorRow(author: content.author) {
                    if let intent = content.author.personIntent { onNavigate(intent) }
                }
                .padding(.vertical, 2)

                if !content.endorsements.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(content.endorsements) { endorsement in
                                if let url = endorsement.actionURL {
                                    Button {
                                        onNavigate(.endorsement(url))
                                    } label: {
                                        QAEndorsementLabel(endorsement: endorsement, isActionable: true)
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    QAEndorsementLabel(endorsement: endorsement, isActionable: false)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }

                if metadata.dateEdge == .leading {
                    QADateMetadata(content: content)
                }

                if let invitation = content.invitationPreface, !invitation.isEmpty {
                    Label(invitation, systemImage: "person.crop.circle.badge.questionmark")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Divider()
                    .opacity(0.3)
                    .padding(.vertical, 4)

                QABodyView(
                    blocks: content.blocks,
                    segmentSubject: content.route.kind == .answer
                        ? .answer(content.route.contentID)
                        : .article(content.route.contentID),
                    onNavigate: onNavigate
                )
                .padding(.top, 4)

                if let attachment = content.attachment {
                    QABodyView(
                        blocks: [.video(Self.stableVideoBlockID(for: content.route.contentID), attachment)],
                        segmentSubject: content.route.kind == .answer
                            ? .answer(content.route.contentID)
                            : .article(content.route.contentID),
                        onNavigate: onNavigate
                    )
                }

                VStack(alignment: .trailing, spacing: 5) {
                    if metadata.dateEdge == .trailing { QADateMetadata(content: content) }
                    if let ip = content.ipLocation, !ip.isEmpty {
                        Text("IP属地：\(ip)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.bottom, 96)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .nativeReadableColumn()
        }
        // 整页启用系统文本选择：正文已支持，标题/元数据等 Text 一并可长按选择/复制（Apple 官方交互）
        .textSelection(.enabled)
        // 保留深浅色阅读器底色（nativeSystemBackground），仅向底部延伸；顶部交还导航栏材料，
        // 使顶栏恢复标准高斯模糊（与评论页一致），滚动时内容在模糊下穿过
        .background(Color.nativeSystemBackground.ignoresSafeArea(edges: .bottom))
        // iOS 26 标准滚动边缘效果：顶栏与底部悬浮操作栏边界均呈现柔和模糊过渡
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .overlay(alignment: .bottom) {
            AnswerActionBar(
                content: content,
                voteInFlight: store.isVoteMutationInFlight,
                onVoteUp: {
                    let target: QAVoteState = content.voteState == .up ? .neutral : .up
                    Task { await store.setVote(target) }
                },
                onVoteDown: {
                    let target: QAVoteState = content.voteState == .down ? .neutral : .down
                    Task { await store.setVote(target) }
                },
                onFavorite: {
                    showsCollections = true
                    Task { await store.loadCollections() }
                },
                onComments: {
                    let subject: CommentSubjectDTO = content.route.kind == .answer
                        ? .answer(content.route.contentID)
                        : .article(content.route.contentID)
                    onNavigate(.comments(CommentThreadRouteDTO(
                        subject: subject,
                        shareContext: CommentShareContextDTO(
                            title: content.title,
                            excerpt: commentShareExcerpt(from: content.blocks),
                            sourceURL: content.sourceURL
                        )
                    )))
                }
            )
        }
    }

    private func commentShareExcerpt(from blocks: [QABodyBlock]) -> String? {
        let text = blocks
            .compactMap(commentShareText)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !text.isEmpty else { return nil }
        let limit = text.index(text.startIndex, offsetBy: min(160, text.count))
        return String(text[..<limit])
    }

    private func commentShareText(_ block: QABodyBlock) -> String? {
        switch block {
        case let .paragraph(_, runs),
             let .heading(_, _, runs),
             let .quote(_, runs),
             let .segment(_, _, runs):
            return runs.map(\.text).joined()
        case let .list(_, _, items):
            return items.flatMap { item in
                [item.runs.map(\.text).joined()] + item.nestedLists.flatMap(commentShareListText)
            }.joined(separator: " ")
        case let .code(_, _, text), let .formula(_, text):
            return text
        case .image, .video, .divider:
            return nil
        }
    }

    private func commentShareListText(_ list: QAListGroup) -> [String] {
        list.items.flatMap { item in
            [item.runs.map(\.text).joined()] + item.nestedLists.flatMap(commentShareListText)
        }
    }

    private var messageBinding: Binding<QAUserMessage?> {
        Binding(get: { store.message }, set: { _ in store.dismissMessage() })
    }

    private static func stableVideoBlockID(for contentID: Int64) -> UUID {
        let value = UInt64(bitPattern: contentID)
        let bytes: uuid_t = (
            0x5A, 0x48, 0x56, 0x49, 0x44, 0x45, 0x4F, 0x01,
            UInt8((value >> 56) & 0xFF),
            UInt8((value >> 48) & 0xFF),
            UInt8((value >> 40) & 0xFF),
            UInt8((value >> 32) & 0xFF),
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        )
        return UUID(uuid: bytes)
    }
}

private struct QAAuthorRow: View {
    let author: QAAuthorDTO
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                AsyncImage(url: author.avatarURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.tertiary)
                }
                .frame(width: 40, height: 40)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                VStack(alignment: .leading, spacing: 3) {
                    Text(author.displayName)
                        .font(NativeTypography.authorName())
                        .foregroundStyle(.primary)
                    if !author.headline.isEmpty {
                        Text(author.headline)
                            .font(NativeTypography.footnote())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                if author.personIntent != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.nativeSecondarySystemGroupedBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(author.personIntent == nil)
        .accessibilityHint(author.personIntent == nil ? "" : "打开作者主页")
    }
}

private struct QAEndorsementLabel: View {
    let endorsement: QAEndorsementDTO
    let isActionable: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.seal")
            Text(endorsement.text)
            if isActionable { Image(systemName: "chevron.right").font(.caption2) }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(isActionable ? Color.accentColor : Color(uiColor: .secondaryLabel))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.quaternary, in: Capsule())
    }
}

private struct QADateMetadata: View {
    let content: AnswerDTO

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if content.createdTimeSeconds > 0 {
                Text("发布于 \(date(content.createdTimeSeconds))")
            }
            if content.updatedTimeSeconds > 0,
               content.updatedTimeSeconds != content.createdTimeSeconds {
                Text("编辑于 \(date(content.updatedTimeSeconds))")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func date(_ seconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(
            .dateTime.year().month().day().hour().minute()
        )
    }
}

private struct AnswerActionBar: View {
    let content: AnswerDTO
    let voteInFlight: Bool
    let onVoteUp: () -> Void
    let onVoteDown: () -> Void
    let onFavorite: () -> Void
    let onComments: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            action(
                content.voteState == .up ? "hand.thumbsup.fill" : "hand.thumbsup",
                count: content.voteUpCount,
                selected: content.voteState == .up,
                action: onVoteUp
            )
            .disabled(voteInFlight)

            action(
                content.voteState == .down ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                label: "反对",
                selected: content.voteState == .down,
                action: onVoteDown
            )
            .disabled(voteInFlight || content.route.kind == .article)

            action(
                content.favoriteState == .favorited ? "star.fill" : "star",
                count: content.favoriteCount,
                selected: content.favoriteState == .favorited,
                action: onFavorite
            )

            action(
                "bubble.left",
                count: content.commentCount,
                selected: false,
                action: onComments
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
        .frame(maxWidth: 520)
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
            .frame(maxWidth: .infinity, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
    }
}

private struct QACollectionsSheet: View {
    @ObservedObject var store: AnswerStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.collections.isEmpty {
                    switch store.collectionsState {
                    case let .failed(message):
                        QAErrorState(message: message, actionTitle: "重试") {
                            Task { await store.loadCollections(force: true) }
                        }
                    case .idle, .loading, .loaded:
                        ProgressView("正在加载收藏夹")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.nativeSystemBackground.ignoresSafeArea())
                    }
                } else {
                    List(store.collections) { collection in
                        Button {
                            Task { await store.setCollection(collection, selected: !collection.isFavorited) }
                        } label: {
                            HStack {
                                Text(collection.title).foregroundStyle(.primary)
                                Spacer()
                                if store.activeCollectionID == collection.id {
                                    ProgressView()
                                } else if collection.isFavorited {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.activeCollectionID != nil)
                    }
                    .refreshable { await store.loadCollections(force: true) }
                }
            }
            .navigationTitle("收藏到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .modifier(QACollectionSheetPresentationModifier())
    }
}

private struct QACollectionSheetPresentationModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.presentationDetents([.medium, .large])
    }
}
