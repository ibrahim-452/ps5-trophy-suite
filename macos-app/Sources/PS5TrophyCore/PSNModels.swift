import Foundation

public struct PSNEarnedCounts: Codable, Equatable, Sendable {
    public let platinum: Int
    public let gold: Int
    public let silver: Int
    public let bronze: Int

    public init(platinum: Int = 0, gold: Int = 0, silver: Int = 0, bronze: Int = 0) {
        self.platinum = platinum
        self.gold = gold
        self.silver = silver
        self.bronze = bronze
    }
}

public struct PSNAccountInfo: Codable, Equatable, Sendable {
    public let accountId: String
    public let accountHex: String
    public let onlineId: String

    public init(accountId: String, accountHex: String, onlineId: String) {
        self.accountId = accountId
        self.accountHex = accountHex
        self.onlineId = onlineId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .accountId)
        self.accountId = id
        self.accountHex = try c.decodeIfPresent(String.self, forKey: .accountHex)
            ?? (try TrophyIdentifiers.accountHex(fromDecimalAccountID: id))
        self.onlineId = try c.decodeIfPresent(String.self, forKey: .onlineId) ?? ""
    }
}

public struct PSNProfileSummary: Codable, Equatable, Sendable {
    public let account: PSNAccountInfo
    public let level: Int?
    public let earnedTrophies: PSNEarnedCounts
}

public struct PSNTitleSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    public let npCommunicationId: String
    public let npServiceName: String
    public let name: String
    public let platform: String
    public let progress: Int
    public let trophySetVersion: String
    public let earnedTrophies: PSNEarnedCounts
    public let iconUrl: String?

    public init(
        key: String,
        npCommunicationId: String,
        npServiceName: String,
        name: String,
        platform: String,
        progress: Int,
        trophySetVersion: String,
        earnedTrophies: PSNEarnedCounts,
        iconUrl: String? = nil
    ) {
        self.key = key
        self.npCommunicationId = npCommunicationId
        self.npServiceName = npServiceName
        self.name = name
        self.platform = platform
        self.progress = progress
        self.trophySetVersion = trophySetVersion
        self.earnedTrophies = earnedTrophies
        self.iconUrl = iconUrl
    }

    public var isPS5: Bool {
        npServiceName == "trophy2" && platform.split(separator: ",").contains("PS5")
    }
}

public struct PSNTitleMetadataInfo: Codable, Equatable, Sendable {
    public let npCommunicationId: String
    public let name: String
    public let platform: String
    public let npServiceName: String
    public let trophySetVersion: String
    public let iconUrl: String?

    public init(
        npCommunicationId: String,
        name: String,
        platform: String,
        npServiceName: String,
        trophySetVersion: String,
        iconUrl: String? = nil
    ) {
        self.npCommunicationId = npCommunicationId
        self.name = name
        self.platform = platform
        self.npServiceName = npServiceName
        self.trophySetVersion = trophySetVersion
        self.iconUrl = iconUrl
    }
}

public struct PSNSnapshotTrophy: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let grade: TrophyGrade
    public let earned: Bool
    public let earnedDateTime: String?
    public let name: String
    public let description: String
    public let hidden: Bool
    public let iconUrl: String?

    public init(
        id: Int,
        grade: TrophyGrade,
        earned: Bool,
        earnedDateTime: String?,
        name: String,
        description: String,
        hidden: Bool,
        iconUrl: String? = nil
    ) {
        self.id = id
        self.grade = grade
        self.earned = earned
        self.earnedDateTime = earnedDateTime
        self.name = name
        self.description = description
        self.hidden = hidden
        self.iconUrl = iconUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(Int.self, forKey: .id)
        self.grade = try c.decode(TrophyGrade.self, forKey: .grade)
        self.earned = try c.decode(Bool.self, forKey: .earned)
        self.earnedDateTime = try c.decodeIfPresent(String.self, forKey: .earnedDateTime)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        self.iconUrl = try c.decodeIfPresent(String.self, forKey: .iconUrl)
    }
}

/// Compatible with KIK-Trophy `kik-trophy.psn-backup` v1 schema.
public struct PSNTitleSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(title.npServiceName):\(title.npCommunicationId)" }
    public let schema: String
    public let version: Int
    public let downloadedAt: String
    public let account: PSNAccountInfo
    public let title: PSNTitleMetadataInfo
    public let trophies: [PSNSnapshotTrophy]

    public var earnedCount: Int { trophies.filter(\.earned).count }
    public var isPS5: Bool {
        title.npServiceName == "trophy2" && title.platform.split(separator: ",").contains("PS5")
    }
}

/// Full-account multi-game PSN trophy export schema (`ps5-trophy-sync.psn-export` v1).
public struct PSNFullExport: Codable, Equatable, Sendable {
    public let schema: String
    public let version: Int
    public let exportedAt: String
    public let account: PSNAccountInfo
    public let titles: [PSNTitleSnapshot]
    public let skippedTitles: [PSNSkippedTitleNotice]?

    public init(
        schema: String = "ps5-trophy-sync.psn-export",
        version: Int = 1,
        exportedAt: String,
        account: PSNAccountInfo,
        titles: [PSNTitleSnapshot],
        skippedTitles: [PSNSkippedTitleNotice]? = nil
    ) {
        self.schema = schema
        self.version = version
        self.exportedAt = exportedAt
        self.account = account
        self.titles = titles
        self.skippedTitles = skippedTitles
    }
}

public struct PSNSkippedTitleNotice: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(npServiceName):\(npCommunicationId)" }
    public let npCommunicationId: String
    public let npServiceName: String
    public let name: String
    public let platform: String
    public let reason: String
}

public enum PSNSourceOrigin: String, Codable, Sendable {
    case authenticatedSession = "authenticated-psn-session"
    case importedJSON = "imported-psn-json"
}

public struct PSNLoadedLibrary: Equatable, Sendable {
    public let source: PSNSourceOrigin
    public let exportedAt: String
    public let account: PSNAccountInfo
    public let snapshots: [PSNTitleSnapshot]
    public let skippedTitles: [PSNSkippedTitleNotice]

    public init(
        source: PSNSourceOrigin,
        exportedAt: String,
        account: PSNAccountInfo,
        snapshots: [PSNTitleSnapshot],
        skippedTitles: [PSNSkippedTitleNotice] = []
    ) {
        self.source = source
        self.exportedAt = exportedAt
        self.account = account
        self.snapshots = snapshots
        self.skippedTitles = skippedTitles
    }
}
