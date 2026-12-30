import Foundation

public enum PSNBackupCodec {
    public static let singleSchema = "kik-trophy.psn-backup"
    public static let multiSchema = "ps5-trophy-sync.psn-export"

    public static func normalizeVersion(_ version: String) throws -> String {
        guard version.range(of: #"^\d{1,4}(?:\.\d{1,4}){0,3}$"#, options: .regularExpression) != nil else {
            throw TrophySyncError.invalidPsnBackup("Missing or unsupported trophy-set version: \(version)")
        }
        var parts = version.split(separator: ".").map { Int($0) ?? 0 }
        while parts.count > 1 && parts.last == 0 {
            parts.removeLast()
        }
        return parts.map(String.init).joined(separator: ".")
    }

    public static func validateSingleSnapshot(_ snapshot: PSNTitleSnapshot) throws -> PSNTitleSnapshot {
        guard snapshot.schema == singleSchema, snapshot.version == 1 else {
            throw TrophySyncError.invalidPsnBackup("Unsupported PSN backup schema")
        }
        let accHex = try TrophyIdentifiers.accountHex(fromDecimalAccountID: snapshot.account.accountId)
        guard TrophyIdentifiers.isValidNPWR(snapshot.title.npCommunicationId) else {
            throw TrophySyncError.invalidPsnBackup("Invalid NPWR ID: \(snapshot.title.npCommunicationId)")
        }
        guard ["trophy", "trophy2"].contains(snapshot.title.npServiceName) else {
            throw TrophySyncError.invalidPsnBackup("Unsupported npServiceName: \(snapshot.title.npServiceName)")
        }
        _ = try normalizeVersion(snapshot.title.trophySetVersion)
        guard !snapshot.trophies.isEmpty, snapshot.trophies.count <= 1024 else {
            throw TrophySyncError.invalidPsnBackup("Invalid trophy count (\(snapshot.trophies.count))")
        }

        let normalizedDownloadDate = try TrophyTimestamp.normalizeISOString(snapshot.downloadedAt)
        var seenIDs = Set<Int>()
        var normalizedTrophies: [PSNSnapshotTrophy] = []
        normalizedTrophies.reserveCapacity(snapshot.trophies.count)

        for t in snapshot.trophies {
            guard t.id >= 0, t.id < 1024, !seenIDs.contains(t.id) else {
                throw TrophySyncError.invalidPsnBackup("Duplicate or invalid trophy ID \(t.id)")
            }
            seenIDs.insert(t.id)
            let earnedDate: String?
            if t.earned {
                guard let rawDate = t.earnedDateTime else {
                    throw TrophySyncError.invalidPsnBackup("Earned trophy #\(t.id) in \(snapshot.title.npCommunicationId) has no timestamp")
                }
                earnedDate = try TrophyTimestamp.normalizeISOString(rawDate)
            } else {
                earnedDate = nil
            }
            normalizedTrophies.append(PSNSnapshotTrophy(
                id: t.id,
                grade: t.grade,
                earned: t.earned,
                earnedDateTime: earnedDate,
                name: String(t.name.prefix(1000)),
                description: String(t.description.prefix(4000)),
                hidden: t.hidden,
                iconUrl: t.iconUrl
            ))
        }
        normalizedTrophies.sort { $0.id < $1.id }

        return PSNTitleSnapshot(
            schema: singleSchema,
            version: 1,
            downloadedAt: normalizedDownloadDate,
            account: PSNAccountInfo(
                accountId: snapshot.account.accountId,
                accountHex: accHex,
                onlineId: String(snapshot.account.onlineId.prefix(64))
            ),
            title: PSNTitleMetadataInfo(
                npCommunicationId: snapshot.title.npCommunicationId,
                name: String(snapshot.title.name.prefix(1000)),
                platform: String(snapshot.title.platform.prefix(64)),
                npServiceName: snapshot.title.npServiceName,
                trophySetVersion: snapshot.title.trophySetVersion,
                iconUrl: snapshot.title.iconUrl
            ),
            trophies: normalizedTrophies
        )
    }

    public static func encodeFullExport(_ export: PSNFullExport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(export)
    }

    public static func encodeSingleSnapshot(_ snapshot: PSNTitleSnapshot) throws -> Data {
        let validated = try validateSingleSnapshot(snapshot)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(validated)
    }

    /// Parses either `ps5-trophy-sync.psn-export` v1 (multi-game), `kik-trophy.psn-backup` v1 (single-game),
    /// or a JSON array of single-game `kik-trophy.psn-backup` snapshots.
    public static func decodeImportedJSON(_ data: Data) throws -> PSNLoadedLibrary {
        guard data.count <= 64 * 1024 * 1024 else {
            throw TrophySyncError.invalidPsnBackup("PSN JSON file exceeds 64 MiB limit")
        }
        guard let rawObject = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if let array = try? JSONDecoder().decode([PSNTitleSnapshot].self, from: data), !array.isEmpty {
                return try validateMultiSnapshots(array, exportedAt: array[0].downloadedAt)
            }
            throw TrophySyncError.invalidPsnBackup("Unsupported PSN JSON root structure")
        }

        let schema = rawObject["schema"] as? String
        if schema == multiSchema {
            let full = try JSONDecoder().decode(PSNFullExport.self, from: data)
            guard full.version == 1 else {
                throw TrophySyncError.invalidPsnBackup("Unsupported PSN export version \(full.version)")
            }
            let accHex = try TrophyIdentifiers.accountHex(fromDecimalAccountID: full.account.accountId)
            let normalizedAccount = PSNAccountInfo(
                accountId: full.account.accountId,
                accountHex: accHex,
                onlineId: String(full.account.onlineId.prefix(64))
            )
            let normalizedExportedAt = try TrophyTimestamp.normalizeISOString(full.exportedAt)
            var validatedSnapshots: [PSNTitleSnapshot] = []
            var seenKeys = Set<String>()
            for item in full.titles {
                let valid = try validateSingleSnapshot(item)
                guard valid.account.accountHex == accHex else {
                    throw TrophySyncError.invalidPsnBackup("Title \(valid.title.npCommunicationId) account ID does not match export account")
                }
                guard !seenKeys.contains(valid.id) else {
                    throw TrophySyncError.invalidPsnBackup("Duplicate title \(valid.title.npCommunicationId) in PSN export")
                }
                seenKeys.insert(valid.id)
                validatedSnapshots.append(valid)
            }
            return PSNLoadedLibrary(
                source: .importedJSON,
                exportedAt: normalizedExportedAt,
                account: normalizedAccount,
                snapshots: validatedSnapshots,
                skippedTitles: full.skippedTitles ?? []
            )
        }

        if schema == singleSchema {
            let single = try validateSingleSnapshot(try JSONDecoder().decode(PSNTitleSnapshot.self, from: data))
            return PSNLoadedLibrary(
                source: .importedJSON,
                exportedAt: single.downloadedAt,
                account: single.account,
                snapshots: [single]
            )
        }

        throw TrophySyncError.invalidPsnBackup("Unrecognized PSN JSON schema (expected \(multiSchema) or \(singleSchema))")
    }

    private static func validateMultiSnapshots(_ list: [PSNTitleSnapshot], exportedAt: String) throws -> PSNLoadedLibrary {
        let validated = try list.map { try validateSingleSnapshot($0) }
        guard let first = validated.first else {
            throw TrophySyncError.invalidPsnBackup("PSN backup list is empty")
        }
        var seenKeys = Set<String>()
        for item in validated {
            guard item.account.accountHex == first.account.accountHex else {
                throw TrophySyncError.invalidPsnBackup("Snapshots in array belong to different PSN accounts")
            }
            guard !seenKeys.contains(item.id) else {
                throw TrophySyncError.invalidPsnBackup("Duplicate title \(item.title.npCommunicationId) in JSON array")
            }
            seenKeys.insert(item.id)
        }
        return PSNLoadedLibrary(
            source: .importedJSON,
            exportedAt: try TrophyTimestamp.normalizeISOString(exportedAt),
            account: first.account,
            snapshots: validated
        )
    }

    public static func buildSnapshot(
        account: PSNAccountInfo,
        title: PSNTitleSummary,
        metaSetVersion: String,
        metadataTrophies: [PSNAPIMetadataTrophy],
        earnedSetVersion: String,
        earnedTrophies: [PSNAPIEarnedTrophy],
        downloadedAt: String
    ) throws -> PSNTitleSnapshot {
        guard try normalizeVersion(metaSetVersion) == normalizeVersion(earnedSetVersion) else {
            throw TrophySyncError.psnNetwork(.changedDuringDownload)
        }
        guard metadataTrophies.count == earnedTrophies.count else {
            throw TrophySyncError.invalidPsnBackup("PSN returned an incomplete trophy list for \(title.npCommunicationId)")
        }
        var earnedByID: [Int: PSNAPIEarnedTrophy] = [:]
        earnedByID.reserveCapacity(earnedTrophies.count)
        for e in earnedTrophies {
            guard earnedByID[e.trophyId] == nil else {
                throw TrophySyncError.invalidPsnBackup("PSN returned duplicate trophy IDs")
            }
            earnedByID[e.trophyId] = e
        }

        var merged: [PSNSnapshotTrophy] = []
        merged.reserveCapacity(metadataTrophies.count)
        for m in metadataTrophies {
            guard let e = earnedByID[m.trophyId],
                  e.trophyType == m.trophyType,
                  let grade = TrophyGrade(psnType: m.trophyType) else {
                throw TrophySyncError.invalidPsnBackup("PSN trophy IDs or grades mismatched during download")
            }
            merged.append(PSNSnapshotTrophy(
                id: m.trophyId,
                grade: grade,
                earned: e.earned,
                earnedDateTime: e.earned ? e.earnedDateTime : nil,
                name: m.trophyName ?? "Trophy #\(m.trophyId)",
                description: m.trophyDetail ?? "",
                hidden: m.trophyHidden ?? false,
                iconUrl: m.trophyIconUrl
            ))
        }

        let raw = PSNTitleSnapshot(
            schema: singleSchema,
            version: 1,
            downloadedAt: downloadedAt,
            account: account,
            title: PSNTitleMetadataInfo(
                npCommunicationId: title.npCommunicationId,
                name: title.name,
                platform: title.platform,
                npServiceName: title.npServiceName,
                trophySetVersion: metaSetVersion,
                iconUrl: title.iconUrl
            ),
            trophies: merged
        )
        return try validateSingleSnapshot(raw)
    }
}

public struct PSNAPIMetadataTrophy: Decodable, Sendable {
    public let trophyId: Int
    public let trophyHidden: Bool?
    public let trophyType: String
    public let trophyName: String?
    public let trophyDetail: String?
    public let trophyIconUrl: String?
}

public struct PSNAPIEarnedTrophy: Decodable, Sendable {
    public let trophyId: Int
    public let trophyType: String
    public let earned: Bool
    public let earnedDateTime: String?
}
