import Foundation

public enum TrophyGrade: String, Codable, CaseIterable, Sendable {
    case platinum = "P"
    case gold = "G"
    case silver = "S"
    case bronze = "B"

    public var numericCode: UInt32 {
        switch self {
        case .platinum: return 1
        case .gold: return 2
        case .silver: return 3
        case .bronze: return 4
        }
    }

    public init?(psnType: String) {
        switch psnType.lowercased() {
        case "platinum": self = .platinum
        case "gold": self = .gold
        case "silver": self = .silver
        case "bronze": self = .bronze
        default: return nil
        }
    }

    public var displayName: String {
        switch self {
        case .platinum: return "Platinum"
        case .gold: return "Gold"
        case .silver: return "Silver"
        case .bronze: return "Bronze"
        }
    }
}

public struct UCPTrophyDefinition: Equatable, Sendable {
    public let id: Int
    public let name: String
    public let description: String
    public let grade: TrophyGrade?
    public let hidden: Bool
    public let group: String
    public let unlockComparator: String?
    public let iconPNG: Data?
}

public struct ParsedUCP: Equatable, Sendable {
    public let npwr: String
    public let hash: String
    public let title: String
    public let version: String
    public let language: String
    public let trophies: [Int: UCPTrophyDefinition]
    public let titleIconPNG: Data?
    public let byteCount: Int
}

public enum UCPFormat {
    public static let maxUcpBytes = 64 * 1024 * 1024
    private static let pngSignature = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])

    public static func parse(
        _ buf: Data,
        preferredCatalogLanguages: [String] = ["en-US", "en-GB", "es-419", "es-ES"]
    ) throws -> ParsedUCP {
        guard buf.count >= 96, buf.count <= maxUcpBytes else {
            throw TrophySyncError.invalidUcp("UCP is empty or too large")
        }
        guard try BinaryIO.readUInt32BE(buf, at: 0) == 0xb228c60a,
              try BinaryIO.readUInt32BE(buf, at: 4) == 1 else {
            throw TrophySyncError.invalidUcp("Not a compatible UCP v1 file")
        }
        let declaredLen = try BinaryIO.readSafeInt64BE(buf, at: 8)
        let entrySize = try BinaryIO.readUInt32BE(buf, at: 20)
        guard declaredLen == buf.count, entrySize == 64 else {
            throw TrophySyncError.invalidUcp("Inconsistent UCP header")
        }
        let count = Int(try BinaryIO.readUInt32BE(buf, at: 16))
        guard count > 0, count <= 4096, 96 + count * 64 <= buf.count else {
            throw TrophySyncError.invalidUcp("UCP directory outside file bounds")
        }

        var zeroed = buf
        zeroed.replaceSubrange(28..<48, with: Data(count: 20))
        let storedSha1 = buf.subdata(in: 28..<48)
        guard BinaryIO.sha1(zeroed) == storedSha1 else {
            throw TrophySyncError.invalidUcp("Invalid internal SHA-1 checksum in TROPHY.UCP")
        }

        struct Entry {
            let offset: Int
            let size: Int
        }
        var entries: [String: Entry] = [:]
        entries.reserveCapacity(count)
        let dataStart = 96 + count * 64

        for i in 0..<count {
            let p = 96 + i * 64
            let nameSlice = buf.subdata(in: p..<(p + 32))
            let nullIdx = nameSlice.firstIndex(of: 0) ?? nameSlice.endIndex
            guard let name = String(data: nameSlice.subdata(in: nameSlice.startIndex..<nullIdx), encoding: .utf8) else {
                throw TrophySyncError.invalidUcp("Invalid UTF-8 UCP entry name")
            }
            let off = try BinaryIO.readSafeInt64BE(buf, at: p + 32)
            let size = try BinaryIO.readSafeInt64BE(buf, at: p + 40)
            guard off >= dataStart, size <= maxUcpBytes, off <= buf.count, size <= buf.count - off else {
                throw TrophySyncError.invalidUcp("UCP entry outside bounds")
            }
            guard entries[name] == nil else {
                throw TrophySyncError.invalidUcp("Duplicate UCP entry: \(name)")
            }
            entries[name] = Entry(offset: off, size: size)
        }

        func readJSON(_ name: String) throws -> [String: Any] {
            guard let entry = entries[name], entry.size <= 1024 * 1024 else {
                throw TrophySyncError.invalidUcp("Missing or oversized \(name)")
            }
            let slice = buf.subdata(in: entry.offset..<(entry.offset + entry.size))
            guard let obj = try JSONSerialization.jsonObject(with: slice) as? [String: Any] else {
                throw TrophySyncError.invalidUcp("Invalid JSON in \(name)")
            }
            return obj
        }

        func readPNG(_ name: String) -> Data? {
            guard let entry = entries[name], entry.size <= 2 * 1024 * 1024 else {
                return nil
            }
            let slice = buf.subdata(in: entry.offset..<(entry.offset + entry.size))
            guard slice.count >= 8, slice.prefix(8) == pngSignature else {
                return nil
            }
            return slice
        }

        let conf = try readJSON("tropconf.json")
        guard let npwr = conf["trophyNpCommId"] as? String,
              TrophyIdentifiers.isValidNPWR(npwr),
              let confTrophies = conf["trophies"] as? [[String: Any]] else {
            throw TrophySyncError.invalidUcp("Invalid tropconf.json definition")
        }

        let availableLangs = entries.keys.compactMap { name -> String? in
            guard name.hasPrefix("tropmeta_"), name.hasSuffix(".json") else { return nil }
            return String(name.dropFirst("tropmeta_".count).dropLast(".json".count))
        }.sorted()

        let selectedLang = preferredCatalogLanguages.first(where: { entries["tropmeta_\($0).json"] != nil })
            ?? availableLangs.first

        var metaTitle: String?
        var descriptions: [Int: (name: String?, detail: String?)] = [:]

        if let lang = selectedLang {
            let metaRoot = try readJSON("tropmeta_\(lang).json")
            let meta = metaRoot["metadata"] as? [String: Any] ?? [:]
            if let titleMeta = meta["titleMetadata"] as? [String: Any],
               let name = titleMeta["name"] as? String {
                metaTitle = name
            }
            if let trophyMeta = meta["trophyMetadata"] as? [[String: Any]] {
                for item in trophyMeta {
                    if let id = parseFlexibleInt(item["id"]) {
                        descriptions[id] = (
                            name: item["name"] as? String,
                            detail: item["detail"] as? String
                        )
                    }
                }
            }
        }

        var trophies: [Int: UCPTrophyDefinition] = [:]
        trophies.reserveCapacity(confTrophies.count)
        for item in confTrophies {
            guard let id = parseFlexibleInt(item["id"]) else {
                throw TrophySyncError.invalidUcp("Trophy definition missing ID")
            }
            let gradeStr = (item["grade"] as? String) ?? ""
            let grade = TrophyGrade(rawValue: gradeStr)
            let hidden = (item["hidden"] as? Bool) ?? false
            let group = (item["groupId"] as? String) ?? "0000"
            let comparator = (item["unlockCondition"] as? [String: Any])?["comparator"] as? String
            let meta = descriptions[id]
            let iconName = String(format: "trop%04d.png", id)

            trophies[id] = UCPTrophyDefinition(
                id: id,
                name: meta?.name ?? "Trophy #\(id)",
                description: meta?.detail ?? "",
                grade: grade,
                hidden: hidden,
                group: group,
                unlockComparator: comparator,
                iconPNG: readPNG(iconName)
            )
        }

        let iconCandidates = [
            selectedLang.map { "icon0_\($0).png" },
            "icon0.png",
            "icon0_en-US.png",
            "icon0_en-GB.png",
        ].compactMap { $0 } + entries.keys.filter { $0.hasPrefix("icon0_") && $0.hasSuffix(".png") }.sorted()

        let titleIcon = iconCandidates.first(where: { entries[$0] != nil }).flatMap { readPNG($0) }

        return ParsedUCP(
            npwr: npwr,
            hash: storedSha1.hexString,
            title: metaTitle ?? npwr,
            version: (conf["trophySetVersion"] as? String) ?? "?",
            language: selectedLang ?? "—",
            trophies: trophies,
            titleIconPNG: titleIcon,
            byteCount: buf.count
        )
    }

    private static func parseFlexibleInt(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let s = value as? String { return Int(s) }
        return nil
    }
}
