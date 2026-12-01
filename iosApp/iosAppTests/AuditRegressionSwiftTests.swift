import Foundation
import Testing
@testable import iosApp

@Suite("Offline Storage & Audit Regression Tests")
struct AuditRegressionSwiftTests {
    @Test("OfflineStorageService rebuilds index when index.json is corrupted")
    func offlineStorageRebuildsCorruptedIndex() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("zhihu-offline-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let service = OfflineStorageService(rootURL: tempRoot)
        let question = QuestionDTO(
            id: 42,
            title: "测试离线问题",
            detailHTML: "",
            detailBlocks: [],
            answerCount: 1,
            visitCount: 100,
            commentCount: 0,
            followerCount: 10,
            isFollowing: false,
            author: nil,
            topics: []
        )
        let manifest = OfflineQuestionManifest(
            questionID: 42,
            title: question.title,
            answerCount: 1,
            cachedAnswerCount: 0,
            totalByteSize: 0,
            cachedAt: Date()
        )
        let package = OfflineQuestionPackage(
            manifest: manifest,
            question: question,
            answers: [],
            comments: [:]
        )
        try await service.save(package: package)

        // Corrupt index.json
        let indexURL = tempRoot
            .appendingPathComponent("OfflineCache", isDirectory: true)
            .appendingPathComponent("index.json")
        try Data("not-valid-json".utf8).write(to: indexURL, options: .atomic)

        let manifests = await service.allManifests()
        #expect(manifests.count == 1)
        #expect(manifests.first?.questionID == 42)
    }

    @Test("OfflineStorageService prunes orphaned images when deleting question")
    func offlineStoragePrunesOrphanedImages() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("zhihu-offline-prune-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let service = OfflineStorageService(rootURL: tempRoot)
        let imageURL = try #require(URL(string: "https://picx.zhimg.com/v2-test-image.jpg"))
        await service.saveImageData(Data([0xFF, 0xD8, 0xFF]), for: imageURL)
        #expect(await service.hasCachedImage(for: imageURL))

        await service.deleteQuestion(questionID: 999)
        #expect(await service.hasCachedImage(for: imageURL) == false)
    }

    @Test("UserDefaultsAnswerOpenedHistory enforces question LRU cap")
    func answerOpenedHistoryRespectsCap() async {
        let suiteName = "audit.opened.history.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let history = UserDefaultsAnswerOpenedHistory(defaults: defaults)
        for qid in Int64(1)...Int64(205) {
            await history.markOpened(answerID: qid * 10, questionID: qid)
        }
        // Oldest questions (1..5) should have been evicted
        let evicted = await history.openedAnswerIDs(questionID: 1)
        let retained = await history.openedAnswerIDs(questionID: 205)
        #expect(evicted.isEmpty)
        #expect(retained.contains(2050))
    }
}
