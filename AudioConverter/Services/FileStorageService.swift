import Foundation

actor FileStorageService {
    private let exportsDir: URL
    private let tempDir: URL
    private let historyFileURL: URL

    init(
        exportsDirectory: URL? = nil,
        tempDirectory: URL? = nil,
        historyFileURL: URL? = nil
    ) {
        let fm = FileManager.default
        let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let appSupportDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory

        self.exportsDir = exportsDirectory
            ?? docsDir.appendingPathComponent(AppConstants.exportsDirectoryName, isDirectory: true)
        self.tempDir = tempDirectory
            ?? fm.temporaryDirectory.appendingPathComponent(AppConstants.tempDirectoryName, isDirectory: true)
        self.historyFileURL = historyFileURL
            ?? appSupportDir
                .appendingPathComponent("AudioConverter", isDirectory: true)
                .appendingPathComponent("conversion_history.json")
    }

    func exportsDirectoryURL() throws -> URL {
        try ensureDirectory(exportsDir)
        return exportsDir
    }

    func loadHistory() -> [ConversionRecord] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: historyFileURL.path),
              let data = try? Data(contentsOf: historyFileURL) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([ConversionRecord].self, from: data) else {
            return []
        }

        let validRecords = decoded
            .filter { fm.fileExists(atPath: $0.outputURL.path) }
            .sorted { $0.createdAt > $1.createdAt }

        if validRecords.count != decoded.count {
            try? persistHistory(validRecords)
        }
        return validRecords
    }

    func saveRecord(_ record: ConversionRecord) throws {
        var records = loadHistory()
        records.removeAll { $0.id == record.id || $0.outputURL == record.outputURL }
        records.insert(record, at: 0)
        try persistHistory(records)
    }

    func deleteRecord(_ record: ConversionRecord) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: record.outputURL.path) {
            do {
                try fm.removeItem(at: record.outputURL)
            } catch {
                throw ConversionError.writeFailed(detail: "删除导出文件失败：\(error.localizedDescription)")
            }
        }
        var records = loadHistory()
        records.removeAll { $0.id == record.id || $0.outputURL == record.outputURL }
        try persistHistory(records)
    }

    func clearAllExports() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: exportsDir.path) {
            let items = try fm.contentsOfDirectory(
                at: exportsDir,
                includingPropertiesForKeys: nil,
                options: []
            )
            for item in items {
                try fm.removeItem(at: item)
            }
        }
        try persistHistory([])
    }

    @discardableResult
    func cleanupTemporaryFiles() -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: tempDir.path),
              let items = try? fm.contentsOfDirectory(
                  at: tempDir,
                  includingPropertiesForKeys: nil,
                  options: []
              ) else {
            return 0
        }

        var removedCount = 0
        for item in items {
            if (try? fm.removeItem(at: item)) != nil {
                removedCount += 1
            }
        }
        return removedCount
    }

    func importExternalFile(from sourceURL: URL) throws -> URL {
        let didStartAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let fm = FileManager.default
        let fileName = sourceURL.lastPathComponent
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw ConversionError.fileNotFound(fileName: fileName)
        }
        guard fm.isReadableFile(atPath: sourceURL.path) else {
            throw ConversionError.fileAccessDenied(fileName: fileName)
        }

        let importFolder = tempDir
            .appendingPathComponent("Imports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try ensureDirectory(importFolder)

        let destinationURL = importFolder.appendingPathComponent(fileName)
        do {
            try fm.copyItem(at: sourceURL, to: destinationURL)
            return destinationURL
        } catch {
            try? fm.removeItem(at: importFolder)
            throw ConversionError.writeFailed(detail: "导入文件“\(fileName)”失败：\(error.localizedDescription)")
        }
    }

    func totalExportsSizeBytes() -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: exportsDir.path),
              let enumerator = fm.enumerator(
                  at: exportsDir,
                  includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }

    // MARK: - Helpers

    private func ensureDirectory(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                throw ConversionError.writeFailed(
                    detail: "无法创建目录“\(url.lastPathComponent)”：\(error.localizedDescription)"
                )
            }
        }
    }

    private func persistHistory(_ records: [ConversionRecord]) throws {
        let parent = historyFileURL.deletingLastPathComponent()
        try ensureDirectory(parent)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(records)
            try data.write(to: historyFileURL, options: .atomic)
        } catch {
            throw ConversionError.writeFailed(detail: "保存历史记录失败：\(error.localizedDescription)")
        }
    }
}
