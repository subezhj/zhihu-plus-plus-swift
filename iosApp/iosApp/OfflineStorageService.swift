import Foundation
import CryptoKit

struct OfflineQuestionManifest: Codable, Identifiable, Hashable, Sendable {
    let questionID: Int64
    let title: String
    let answerCount: Int
    let cachedAnswerCount: Int
    let totalByteSize: Int64
    let cachedAt: Date

    var id: Int64 { questionID }
}

struct OfflineQuestionPackage: Codable, Sendable {
    let manifest: OfflineQuestionManifest
    let question: QuestionDTO
    let answers: [AnswerDTO]
    let comments: [Int64: [CommentDTO]] // answerID -> 热门评论列表

    init(
        manifest: OfflineQuestionManifest,
        question: QuestionDTO,
        answers: [AnswerDTO],
        comments: [Int64: [CommentDTO]] = [:]
    ) {
        self.manifest = manifest
        self.question = question
        self.answers = answers
        self.comments = comments
    }

    enum CodingKeys: String, CodingKey {
        case manifest
        case question
        case answers
        case comments
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        manifest = try container.decode(OfflineQuestionManifest.self, forKey: .manifest)
        question = try container.decode(QuestionDTO.self, forKey: .question)
        answers = try container.decode([AnswerDTO].self, forKey: .answers)
        comments = try container.decodeIfPresent([Int64: [CommentDTO]].self, forKey: .comments) ?? [:]
    }
}

actor OfflineStorageService {
    static let shared = OfflineStorageService()

    private let baseDirectory: URL
    private let indexFileURL: URL

    init(rootURL: URL? = nil) {
        let fm = FileManager.default
        let root = rootURL
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        self.baseDirectory = root.appendingPathComponent("OfflineCache", isDirectory: true)
        self.indexFileURL = baseDirectory.appendingPathComponent("index.json")
        Self.ensureBaseDirectoriesExist(at: baseDirectory)
    }

    private static func ensureBaseDirectoriesExist(at baseDirectory: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        var directoryURL = baseDirectory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directoryURL.setResourceValues(values)

        let questionsDir = baseDirectory.appendingPathComponent("questions", isDirectory: true)
        try? fm.createDirectory(at: questionsDir, withIntermediateDirectories: true)
        let imagesDir = baseDirectory.appendingPathComponent("images", isDirectory: true)
        try? fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
    }

    // MARK: - Manifest / Index Management

    func allManifests() -> [OfflineQuestionManifest] {
        if let data = try? Data(contentsOf: indexFileURL),
           let manifests = try? JSONDecoder().decode([OfflineQuestionManifest].self, from: data) {
            return manifests.sorted { $0.cachedAt > $1.cachedAt }
        }
        let rebuilt = rebuildManifestsFromDisk()
        if !rebuilt.isEmpty {
            try? saveManifests(rebuilt)
        }
        return rebuilt.sorted { $0.cachedAt > $1.cachedAt }
    }

    private func rebuildManifestsFromDisk() -> [OfflineQuestionManifest] {
        let fm = FileManager.default
        let questionsDir = baseDirectory.appendingPathComponent("questions", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: questionsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let decoder = JSONDecoder()
        var manifests: [OfflineQuestionManifest] = []
        for dir in entries {
            let packageURL = dir.appendingPathComponent("package.json")
            if let data = try? Data(contentsOf: packageURL),
               let package = try? decoder.decode(OfflineQuestionPackage.self, from: data) {
                manifests.append(package.manifest)
            }
        }
        return manifests
    }

    private func saveManifests(_ manifests: [OfflineQuestionManifest]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifests)
        try data.write(to: indexFileURL, options: .atomic)
    }

    func isQuestionCached(questionID: Int64) -> Bool {
        allManifests().contains { $0.questionID == questionID }
    }

    // MARK: - Package Read & Write

    private func questionDirectory(for questionID: Int64) -> URL {
        baseDirectory
            .appendingPathComponent("questions", isDirectory: true)
            .appendingPathComponent(String(questionID), isDirectory: true)
    }

    func save(package: OfflineQuestionPackage) throws {
        let fm = FileManager.default
        let dir = questionDirectory(for: package.manifest.questionID)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        let packageURL = dir.appendingPathComponent("package.json")
        let data = try encoder.encode(package)
        try data.write(to: packageURL, options: .atomic)

        // 更新索引（损坏时先自动重建，避免覆盖丢失既有缓存）
        var manifests = allManifests()
        manifests.removeAll { $0.questionID == package.manifest.questionID }
        manifests.append(package.manifest)
        try saveManifests(manifests)
    }

    func loadPackage(questionID: Int64) -> OfflineQuestionPackage? {
        let packageURL = questionDirectory(for: questionID).appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: packageURL),
              let package = try? JSONDecoder().decode(OfflineQuestionPackage.self, from: data)
        else {
            return nil
        }
        return package
    }

    func deleteQuestion(questionID: Int64) {
        let fm = FileManager.default
        let dir = questionDirectory(for: questionID)
        try? fm.removeItem(at: dir)

        var manifests = allManifests()
        manifests.removeAll { $0.questionID == questionID }
        try? saveManifests(manifests)
        pruneOrphanedImages(remainingManifests: manifests)
    }

    private func pruneOrphanedImages(remainingManifests: [OfflineQuestionManifest]) {
        let fm = FileManager.default
        let imagesDir = baseDirectory.appendingPathComponent("images", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(
            at: imagesDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ), !files.isEmpty else { return }

        var referencedFilenames = Set<String>()
        for manifest in remainingManifests {
            guard let package = loadPackage(questionID: manifest.questionID) else { continue }
            for block in package.question.detailBlocks {
                if case let .image(img) = block {
                    referencedFilenames.insert(Self.imageFilename(for: img.url))
                }
            }
            for answer in package.answers {
                for block in answer.blocks {
                    if case let .image(img) = block {
                        referencedFilenames.insert(Self.imageFilename(for: img.url))
                    }
                }
            }
        }

        for fileURL in files where !referencedFilenames.contains(fileURL.lastPathComponent) {
            try? fm.removeItem(at: fileURL)
        }
    }

    func deleteAll() {
        let fm = FileManager.default
        let questionsDir = baseDirectory.appendingPathComponent("questions", isDirectory: true)
        try? fm.removeItem(at: questionsDir)
        let imagesDir = baseDirectory.appendingPathComponent("images", isDirectory: true)
        try? fm.removeItem(at: imagesDir)
        try? fm.removeItem(at: indexFileURL)
        Self.ensureBaseDirectoriesExist(at: baseDirectory)
    }

    // MARK: - Offline Images Management

    private static func imageFilename(for url: URL) -> String {
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hashString = hash.compactMap { String(format: "%02x", $0) }.joined()
        let ext = url.pathExtension.isEmpty ? "bin" : url.pathExtension
        return "\(hashString).\(ext)"
    }

    func offlineImageFileURL(for url: URL) -> URL {
        baseDirectory
            .appendingPathComponent("images", isDirectory: true)
            .appendingPathComponent(Self.imageFilename(for: url))
    }

    func hasCachedImage(for url: URL) -> Bool {
        let fileURL = offlineImageFileURL(for: url)
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    func cachedImageData(for url: URL) -> Data? {
        let fileURL = offlineImageFileURL(for: url)
        return try? Data(contentsOf: fileURL)
    }

    func saveImageData(_ data: Data, for url: URL) {
        let fileURL = offlineImageFileURL(for: url)
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - Total Cache Size

    func calculateTotalCacheSize() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var totalSize: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let resourceValues = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = resourceValues.fileSize {
                totalSize += Int64(size)
            }
        }
        return totalSize
    }
}
