import Foundation

public struct SafeExportReportFile: Codable, Equatable, Sendable {
    public let npwr: String
    public let titleName: String
    public let consolePath: String
    public let originalSha256: String
    public let exportedSha256: String
    public let localUserId: String
    public let accountHex: String
    public let accountBase64: String
    public let changedBytes: Int
    public let verifiedBlocks: Int
    public let earnedBefore: Int
    public let earnedAfter: Int
    public let totalTrophies: Int
    public let merge: TrophyMergeMetadata
}

public struct SafeExportSkippedEntry: Codable, Equatable, Sendable {
    public let npwr: String
    public let titleName: String
    public let platform: String
    public let status: MergeItemStatus
    public let reason: String
}

public struct SafeExportReport: Codable, Equatable, Sendable {
    public let app: String
    public let version: String
    public let exportedAt: String
    public let localUserId: String
    public let accountHex: String
    public let psnAccountId: String
    public let psnOnlineId: String
    public let datePolicy: MergeDatePolicy
    public let backupCount: Int
    public let modifiedCount: Int
    public let modifiedFiles: [SafeExportReportFile]
    public let skippedOrUnchanged: [SafeExportSkippedEntry]
}

public struct SafeExportSummary: Equatable, Sendable {
    public let rootDirectory: URL
    public let backupDirectory: URL
    public let modifiedDirectory: URL
    public let reportURL: URL
    public let backupCount: Int
    public let modifiedCount: Int
}

public enum SafeExporter {
    public static func export(
        plan: ProfileMergePlan,
        allProfileRecords: [LocalDatRecord],
        into parentDirectory: URL
    ) throws -> SafeExportSummary {
        let mergeable = plan.mergeableItems
        guard !mergeable.isEmpty else {
            throw TrophySyncError.exportFailed("There are no games with new trophies or timestamp updates to export.")
        }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: parentDirectory.path, isDirectory: &isDir), isDir.boolValue else {
            throw TrophySyncError.exportFailed("Choose an existing destination folder.")
        }

        // Guard against duplicate destination paths in modified set.
        var seenDest = Set<String>()
        for item in mergeable {
            guard let local = item.localRecord else { continue }
            let rel = local.consoleRelativePath
            guard !seenDest.contains(rel) else {
                throw TrophySyncError.exportFailed("Duplicate export path detected: \(rel)")
            }
            seenDest.insert(rel)
        }

        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let stamp = TrophyTimestamp.formatISO(Date(), includeMillis: true)
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        let stagingURL = parentDirectory.appendingPathComponent(".ps5-trophy-sync-staging-\(shortID)", isDirectory: true)
        let finalURL = parentDirectory.appendingPathComponent("PS5-Trophy-Merge-\(stamp)-\(shortID)", isDirectory: true)

        guard !fm.fileExists(atPath: finalURL.path) else {
            throw TrophySyncError.exportFailed("Output directory already exists")
        }

        try fm.createDirectory(at: stagingURL, withIntermediateDirectories: false)
        do {
            let backupDir = stagingURL.appendingPathComponent("backup", isDirectory: true)
            let modifiedDir = stagingURL.appendingPathComponent("modified", isDirectory: true)
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: false)
            try fm.createDirectory(at: modifiedDir, withIntermediateDirectories: false)

            // 1. Export exact byte-for-byte backup of all DATs in this profile
            var backedUpPaths = Set<String>()
            for record in allProfileRecords {
                let rel = record.consoleRelativePath
                if backedUpPaths.contains(rel) { continue }
                backedUpPaths.insert(rel)
                let dest = backupDir.appendingPathComponent(rel)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try writeVerifiedFile(record.bytes, to: dest)
            }

            // 2. Export separate modified DAT files
            var reportFiles: [SafeExportReportFile] = []
            for item in mergeable {
                guard let local = item.localRecord, let result = item.mergeResult else { continue }
                let rel = local.consoleRelativePath
                let dest = modifiedDir.appendingPathComponent(rel)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try writeVerifiedFile(result.bytes, to: dest)

                reportFiles.append(SafeExportReportFile(
                    npwr: local.dat.npwr,
                    titleName: item.titleName,
                    consolePath: "/" + rel,
                    originalSha256: local.dat.sha256,
                    exportedSha256: result.after.sha256,
                    localUserId: result.after.uid,
                    accountHex: result.after.accountHex,
                    accountBase64: result.after.accountBase64,
                    changedBytes: result.changedBytes,
                    verifiedBlocks: result.after.blocks,
                    earnedBefore: result.before.earned,
                    earnedAfter: result.after.earned,
                    totalTrophies: result.after.total,
                    merge: result.metadata
                ))
            }

            // 3. Write complete merge report
            let skippedEntries = plan.items
                .filter { $0.status != .readyToMerge }
                .map {
                    SafeExportSkippedEntry(
                        npwr: $0.npwr,
                        titleName: $0.titleName,
                        platform: $0.platform,
                        status: $0.status,
                        reason: $0.detailMessage
                    )
                }

            let report = SafeExportReport(
                app: "PS5 Trophy Sync (macOS ARM64)",
                version: "1.0.0",
                exportedAt: TrophyTimestamp.formatISO(Date(), includeMillis: true),
                localUserId: plan.profile.uid,
                accountHex: plan.profile.accountHex,
                psnAccountId: plan.psnAccount.accountId,
                psnOnlineId: plan.psnAccount.onlineId,
                datePolicy: plan.datePolicy,
                backupCount: backedUpPaths.count,
                modifiedCount: reportFiles.count,
                modifiedFiles: reportFiles,
                skippedOrUnchanged: skippedEntries
            )

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let reportBytes = try encoder.encode(report)
            let reportURL = stagingURL.appendingPathComponent("merge-report.json")
            try writeExclusiveSynced(reportBytes, to: reportURL)

            guard !fm.fileExists(atPath: finalURL.path) else {
                throw TrophySyncError.exportFailed("Output directory collision detected")
            }
            try fm.moveItem(at: stagingURL, to: finalURL)

            return SafeExportSummary(
                rootDirectory: finalURL,
                backupDirectory: finalURL.appendingPathComponent("backup", isDirectory: true),
                modifiedDirectory: finalURL.appendingPathComponent("modified", isDirectory: true),
                reportURL: finalURL.appendingPathComponent("merge-report.json"),
                backupCount: backedUpPaths.count,
                modifiedCount: reportFiles.count
            )
        } catch {
            try? fm.removeItem(at: stagingURL)
            throw error
        }
    }

    private static func writeVerifiedFile(_ bytes: Data, to url: URL) throws {
        try writeExclusiveSynced(bytes, to: url)
        let saved = try Data(contentsOf: url)
        guard saved == bytes else {
            throw TrophySyncError.exportFailed("Export byte-verification failed for \(url.lastPathComponent)")
        }
        _ = try T2PDFormat.parse(saved)
    }

    public static func writeExclusiveSynced(_ bytes: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else {
            throw TrophySyncError.exportFailed("Could not create exclusive file \(url.lastPathComponent): errno \(errno)")
        }
        defer { close(fd) }

        try bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < bytes.count {
                let n = write(fd, base.advanced(by: written), bytes.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw TrophySyncError.exportFailed("Write failed for \(url.lastPathComponent): errno \(errno)")
                }
                written += n
            }
        }
        guard fsync(fd) == 0 else {
            throw TrophySyncError.exportFailed("fsync failed for \(url.lastPathComponent): errno \(errno)")
        }
    }
}
