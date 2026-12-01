import Foundation
import Combine

enum OfflineDownloadTarget: Int, CaseIterable, Identifiable {
    case ten = 10
    case twenty = 20
    case fifty = 50

    var id: Int { rawValue }
    var title: String { "前 \(rawValue) 条回答" }
}

enum OfflineDownloadState: Equatable {
    case idle
    case downloading(questionID: Int64, progress: Double, message: String)
    case completed(questionID: Int64, count: Int)
    case failed(questionID: Int64, message: String)
}

@MainActor
final class OfflineDownloadManager: ObservableObject {
    static let shared = OfflineDownloadManager()

    @Published private(set) var state: OfflineDownloadState = .idle
    @Published private(set) var activeQuestionID: Int64?

    private let storage: OfflineStorageService
    private let imageSession: URLSession
    private var downloadTask: Task<Void, Never>?
    private var activeDownloadID: UInt64 = 0

    init(
        storage: OfflineStorageService = .shared,
        imageSession: URLSession = .shared
    ) {
        self.storage = storage
        self.imageSession = imageSession
    }

    var isDownloading: Bool {
        activeQuestionID != nil
    }

    func cancel() {
        activeDownloadID &+= 1
        downloadTask?.cancel()
        downloadTask = nil
        if activeQuestionID != nil {
            state = .idle
            activeQuestionID = nil
        }
    }

    func startDownload(
        questionID: Int64,
        targetCount: OfflineDownloadTarget,
        repository: QuestionAnswerRepository
    ) {
        guard !isDownloading else { return }

        activeDownloadID &+= 1
        let currentDownloadID = activeDownloadID
        activeQuestionID = questionID
        state = .downloading(questionID: questionID, progress: 0.05, message: "正在获取问题详情...")

        let storage = self.storage
        let imageSession = self.imageSession

        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                // 1. 获取问题详情
                let route = QuestionRouteDTO(questionID: questionID)
                let question = try await repository.fetchQuestion(route)
                try Task.checkCancellation()
                guard self.activeDownloadID == currentDownloadID else { return }

                self.state = .downloading(questionID: questionID, progress: 0.15, message: "正在获取回答列表...")

                // 2. 分页获取 AnswerPreviewDTO 列表直到达到 targetCount
                var previews: [AnswerPreviewDTO] = []
                var nextURL: URL? = nil
                while previews.count < targetCount.rawValue {
                    try Task.checkCancellation()
                    let page = try await repository.fetchQuestionAnswers(
                        questionID: questionID,
                        sort: .default,
                        after: nextURL
                    )
                    previews.append(contentsOf: page.items)
                    nextURL = page.nextURL
                    if page.isEnd || page.nextURL == nil || previews.count >= targetCount.rawValue {
                        break
                    }
                }

                let targetPreviews = Array(previews.prefix(targetCount.rawValue))
                guard !targetPreviews.isEmpty else {
                    throw NSError(domain: "OfflineDownload", code: -1, userInfo: [NSLocalizedDescriptionKey: "该问题暂无回答可供缓存"])
                }

                // 3. 逐条拉取完整 AnswerDTO
                var answers: [AnswerDTO] = []
                var imageURLsToDownload: Set<URL> = []

                for block in question.detailBlocks {
                    if case let .image(img) = block {
                        imageURLsToDownload.insert(img.url)
                    }
                }

                let totalAnswers = targetPreviews.count
                for (index, preview) in targetPreviews.enumerated() {
                    try Task.checkCancellation()
                    guard self.activeDownloadID == currentDownloadID else { return }
                    let progress = 0.15 + (0.55 * Double(index) / Double(totalAnswers))
                    self.state = .downloading(
                        questionID: questionID,
                        progress: progress,
                        message: "正在下载回答全文 (\(index + 1)/\(totalAnswers))..."
                    )

                    let answerRoute = AnswerRouteDTO(
                        contentID: preview.answerID,
                        kind: .answer,
                        questionID: questionID,
                        provisionalTitle: preview.questionTitle
                    )
                    let fullAnswer = try await repository.fetchAnswer(answerRoute)
                    answers.append(fullAnswer)

                    for block in fullAnswer.blocks {
                        if case let .image(img) = block {
                            imageURLsToDownload.insert(img.url)
                        }
                    }
                }

                // 4. 有界并发下载图片资源（最多 4 并发）
                let imageList = Array(imageURLsToDownload)
                let totalImages = imageList.count
                if totalImages > 0 {
                    var completedImages = 0
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        let maxConcurrency = 4
                        var iterator = imageList.makeIterator()
                        for _ in 0..<min(maxConcurrency, totalImages) {
                            if let url = iterator.next() {
                                group.addTask {
                                    try await Self.downloadImageIfNeeded(url, storage: storage, session: imageSession)
                                }
                            }
                        }
                        while try await group.next() != nil {
                            try Task.checkCancellation()
                            completedImages += 1
                            guard self.activeDownloadID == currentDownloadID else {
                                group.cancelAll()
                                return
                            }
                            let progress = 0.70 + (0.15 * Double(completedImages) / Double(totalImages))
                            self.state = .downloading(
                                questionID: questionID,
                                progress: progress,
                                message: "正在缓存正文配图 (\(completedImages)/\(totalImages))..."
                            )
                            if let nextURL = iterator.next() {
                                group.addTask {
                                    try await Self.downloadImageIfNeeded(nextURL, storage: storage, session: imageSession)
                                }
                            }
                        }
                    }
                }

                // 5. 缓存回答热门评论 (每篇前 10 条热门评论)
                var answerComments: [Int64: [CommentDTO]] = [:]
                for (cIndex, answer) in answers.enumerated() {
                    try Task.checkCancellation()
                    guard self.activeDownloadID == currentDownloadID else { return }
                    let progress = 0.85 + (0.12 * Double(cIndex) / Double(answers.count))
                    self.state = .downloading(
                        questionID: questionID,
                        progress: progress,
                        message: "正在缓存热门评论 (\(cIndex + 1)/\(answers.count))..."
                    )
                    do {
                        let comments = try await repository.fetchAnswerComments(answerID: answer.route.contentID, limit: 10)
                        if !comments.isEmpty {
                            answerComments[answer.route.contentID] = comments
                        }
                    } catch {
                        if error.isNativeRequestCancellation { throw CancellationError() }
                    }
                }

                // 6. 打包并保存
                try Task.checkCancellation()
                guard self.activeDownloadID == currentDownloadID else { return }
                self.state = .downloading(questionID: questionID, progress: 0.98, message: "正在写入本地存储...")

                let manifest = OfflineQuestionManifest(
                    questionID: questionID,
                    title: question.title,
                    answerCount: question.answerCount,
                    cachedAnswerCount: answers.count,
                    totalByteSize: 0,
                    cachedAt: Date()
                )
                let package = OfflineQuestionPackage(
                    manifest: manifest,
                    question: question,
                    answers: answers,
                    comments: answerComments
                )
                try await storage.save(package: package)

                guard self.activeDownloadID == currentDownloadID else { return }
                self.activeQuestionID = nil
                self.state = .completed(questionID: questionID, count: answers.count)
            } catch where error.isNativeRequestCancellation {
                guard self.activeDownloadID == currentDownloadID else { return }
                self.activeQuestionID = nil
                self.state = .idle
            } catch {
                guard self.activeDownloadID == currentDownloadID else { return }
                self.activeQuestionID = nil
                self.state = .failed(questionID: questionID, message: error.localizedDescription)
            }
        }
    }

    nonisolated private static func downloadImageIfNeeded(
        _ url: URL,
        storage: OfflineStorageService,
        session: URLSession
    ) async throws {
        try Task.checkCancellation()
        if await storage.hasCachedImage(for: url) { return }
        do {
            let (data, response) = try await session.data(from: url)
            try Task.checkCancellation()
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                await storage.saveImageData(data, for: url)
            }
        } catch {
            if error.isNativeRequestCancellation { throw CancellationError() }
        }
    }
}
