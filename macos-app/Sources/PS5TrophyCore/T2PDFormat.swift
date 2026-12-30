import Foundation

public struct T2TDSection: Equatable, Sendable {
    public let type: UInt32
    public let size: UInt32
    public let count: UInt32
    public let offset: Int
}

public struct T2PDTrophyState: Equatable, Identifiable, Sendable {
    public let id: Int
    public let earned: Bool
    public let flags: UInt32
    public let ticks: UInt64
    public let unlockedAt: String?
}

public struct ParsedDat: Equatable, Sendable {
    public let npwr: String
    public let uid: String
    public let catalogHash: String
    public let accountHex: String
    public let accountBase64: String
    public let blocks: Int
    public let byteCount: Int
    public let sha256: String
    public let total: Int
    public let earned: Int
    public let trophies: [T2PDTrophyState]
    public let sections: [T2TDSection]
    public let logical: Data
}

public enum T2PDFormat {
    public static let maxDatBytes = 1024 * 1024
    public static let headerSize = 64
    public static let blockPayloadSize = 1024
    public static let blockHashSize = 32
    public static let blockStride = 1056

    public static func parse(_ buf: Data) throws -> ParsedDat {
        guard buf.count >= 1120, buf.count <= maxDatBytes else {
            throw TrophySyncError.invalidDat("TRPTITLE.DAT size must be between 1120 bytes and 1 MiB")
        }
        guard String(data: buf.subdata(in: 0..<4), encoding: .ascii) == "T2PD",
              try BinaryIO.readUInt32BE(buf, at: 4) == 0x10000 else {
            throw TrophySyncError.invalidDat("Not a compatible T2PD v1 TRPTITLE.DAT")
        }
        let stride = try BinaryIO.readSafeInt64BE(buf, at: 8)
        guard stride == blockStride, (buf.count - headerSize) % blockStride == 0 else {
            throw TrophySyncError.invalidDat("Invalid T2PD block stride")
        }
        let blocks = (buf.count - headerSize) / blockStride
        let headerBlocks = try BinaryIO.readSafeInt64BE(buf, at: 32)
        guard headerBlocks == blocks else {
            throw TrophySyncError.invalidDat("Inconsistent T2PD block count")
        }

        var logical = Data(count: blocks * blockPayloadSize)
        for i in 0..<blocks {
            let p = headerSize + i * blockStride
            let blockData = buf.subdata(in: p..<(p + blockPayloadSize))
            let storedHash = buf.subdata(in: (p + blockPayloadSize)..<(p + blockStride))
            guard BinaryIO.sha256(blockData) == storedHash else {
                throw TrophySyncError.invalidDat("Invalid SHA-256 in block \(i + 1)")
            }
            logical.replaceSubrange((i * blockPayloadSize)..<((i + 1) * blockPayloadSize), with: blockData)
        }

        guard String(data: logical.subdata(in: 0..<4), encoding: .ascii) == "T2TD",
              try BinaryIO.readUInt32BE(logical, at: 4) == 0x10000,
              try BinaryIO.readUInt32BE(logical, at: 8) == 9 else {
            throw TrophySyncError.invalidDat("Unsupported T2TD structure")
        }

        var sections: [T2TDSection] = []
        sections.reserveCapacity(9)
        for i in 0..<9 {
            let p = 0x30 + i * 32
            let type = try BinaryIO.readUInt32BE(logical, at: p)
            let size = try BinaryIO.readUInt32BE(logical, at: p + 4)
            let count = try BinaryIO.readUInt32BE(logical, at: p + 12)
            let off = try BinaryIO.readSafeInt64BE(logical, at: p + 16)
            guard size > 0, count > 0, count <= 512,
                  off <= logical.count,
                  Int(count) * (Int(size) + 16) <= logical.count - off else {
                throw TrophySyncError.invalidDat("T2TD section outside file bounds")
            }
            for j in 0..<Int(count) {
                let r = off + j * (Int(size) + 16)
                guard try BinaryIO.readUInt32BE(logical, at: r) == type,
                      try BinaryIO.readUInt32BE(logical, at: r + 4) == size else {
                    throw TrophySyncError.invalidDat("Inconsistent T2TD record header")
                }
            }
            sections.append(T2TDSection(type: type, size: size, count: count, offset: off))
        }

        guard sections[2].type == 0x100,
              sections[2].offset == 0x200,
              sections[3].type == 0x300,
              sections[3].offset == 0x250 else {
            throw TrophySyncError.invalidDat("Unsupported owner/catalog layout in T2TD")
        }

        let npwrData = logical.subdata(in: 0x260..<0x26c)
        guard let npwr = String(data: npwrData, encoding: .ascii),
              TrophyIdentifiers.isValidNPWR(npwr),
              logical[0x26c] == 0 else {
            throw TrophySyncError.invalidDat("Invalid NPWR identifier in DAT")
        }

        guard let state = sections.first(where: { $0.type == 0x800 }), state.size == 80 else {
            throw TrophySyncError.invalidDat("Unsupported 0x800 progress records")
        }

        var trophies: [T2PDTrophyState] = []
        trophies.reserveCapacity(Int(state.count))
        for i in 0..<Int(state.count) {
            let p = state.offset + i * 96
            let tid = try BinaryIO.readUInt32BE(logical, at: p + 16)
            let flags = try BinaryIO.readUInt32BE(logical, at: p + 20)
            let ticks = try BinaryIO.readUInt64BE(logical, at: p + 32)
            guard Int(tid) == i else {
                throw TrophySyncError.invalidDat("Inconsistent trophy IDs in 0x800 section")
            }
            let earned = (flags & 1) != 0
            let unlockedAt = earned ? try TrophyTimestamp.isoString(fromTicks: ticks) : nil
            trophies.append(T2PDTrophyState(
                id: Int(tid),
                earned: earned,
                flags: flags,
                ticks: ticks,
                unlockedAt: unlockedAt
            ))
        }

        let accountBytes = buf.subdata(in: 0x200..<0x208)
        let uidBytes = buf.subdata(in: 0x208..<0x20c)
        let catalogHash = buf.subdata(in: 0x250..<0x264).hexString

        return ParsedDat(
            npwr: npwr,
            uid: uidBytes.hexString,
            catalogHash: catalogHash,
            accountHex: accountBytes.hexString,
            accountBase64: TrophyIdentifiers.accountBase64(fromAccountBytes: accountBytes),
            blocks: blocks,
            byteCount: buf.count,
            sha256: BinaryIO.sha256Hex(buf),
            total: trophies.count,
            earned: trophies.filter(\.earned).count,
            trophies: trophies,
            sections: sections,
            logical: logical
        )
    }

    public static func rewriteOwner(
        _ buf: Data,
        uid: String = "",
        account: String = "",
        allowUnchanged: Bool = false
    ) throws -> (bytes: Data, before: ParsedDat, after: ParsedDat, changedBytes: Int) {
        let before = try parse(buf)
        var out = buf
        let cleanUid = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUid.isEmpty || !cleanAccount.isEmpty else {
            throw TrophySyncError.invalidDat("Provide at least one new owner identifier")
        }
        if !cleanUid.isEmpty {
            guard TrophyIdentifiers.isValidLocalUserID(cleanUid),
                  let uidData = Data(hexString: cleanUid), uidData.count == 4 else {
                throw TrophySyncError.invalidDat("Local user ID must be exactly 8 hex characters")
            }
            out.replaceSubrange(0x208..<0x20c, with: uidData)
        }
        if !cleanAccount.isEmpty {
            let accountData = try TrophyIdentifiers.parseAccountBytes(cleanAccount)
            out.replaceSubrange(0x200..<0x208, with: accountData)
        }
        let block0Hash = BinaryIO.sha256(out.subdata(in: 64..<1088))
        out.replaceSubrange(0x440..<0x460, with: block0Hash)

        let after = try parse(out)
        guard before.npwr == after.npwr, before.trophies == after.trophies else {
            throw TrophySyncError.invalidDat("Trophy progress changed unexpectedly during owner rewrite")
        }
        var changed = 0
        for i in 0..<buf.count where buf[i] != out[i] {
            guard (i >= 0x200 && i < 0x20c) || (i >= 0x440 && i < 0x460) else {
                throw TrophySyncError.invalidDat("Unexpected byte modification outside identity/checksum")
            }
            changed += 1
        }
        guard changed > 0 || allowUnchanged else {
            throw TrophySyncError.invalidDat("Owner identifiers already match; nothing to export")
        }
        return (out, before, after, changed)
    }
}
