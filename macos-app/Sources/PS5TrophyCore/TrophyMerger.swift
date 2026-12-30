import Foundation

public enum MergeDatePolicy: String, Codable, CaseIterable, Sendable {
    case keepLocal = "local"
    case usePSN = "psn"

    public var displayTitle: String {
        switch self {
        case .keepLocal: return "Keep local dates (Recommended)"
        case .usePSN: return "Use PSN dates for shared trophies"
        }
    }

    public var reportPolicyName: String {
        switch self {
        case .keepLocal: return "union-preserve-local-timestamps"
        case .usePSN: return "union-prefer-psn-timestamps"
        }
    }
}

public struct MergedAddedTrophy: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let grade: TrophyGrade
    public let earnedDateTime: String
    public let group: Int
}

public struct MergedDateReplacement: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let grade: TrophyGrade
    public let localDateTime: String?
    public let psnDateTime: String
    public let group: Int
}

public struct TrophyMergeMetadata: Codable, Equatable, Sendable {
    public let psnAccountId: String
    public let snapshotDownloadedAt: String
    public let catalogVersions: [String: String]
    public let added: [MergedAddedTrophy]
    public let keptLocal: Int
    public let datePolicy: MergeDatePolicy
    public let datesUpdated: [MergedDateReplacement]
    public let localOnly: [Int]
    public let conflictsPreserved: [Int]
    public let changedBlocks: Int
    public let policy: String
    public let source: PSNSourceOrigin
}

public struct TrophyMergeResult: Equatable, Sendable {
    public let bytes: Data
    public let before: ParsedDat
    public let after: ParsedDat
    public let changedBytes: Int
    public let metadata: TrophyMergeMetadata
}

public enum TrophyMerger {
    public static func merge(
        datBytes: Data,
        snapshot: PSNTitleSnapshot,
        catalog: ParsedUCP,
        datePolicy: MergeDatePolicy = .keepLocal,
        source: PSNSourceOrigin = .importedJSON
    ) throws -> TrophyMergeResult {
        let before = try T2PDFormat.parse(datBytes)
        var logical = before.logical

        guard snapshot.schema == PSNBackupCodec.singleSchema, snapshot.version == 1 else {
            throw TrophySyncError.mergeRejected("Unsupported PSN backup schema")
        }
        guard snapshot.isPS5 else {
            throw TrophySyncError.mergeRejected("DAT merging supports PS5 trophy sets only")
        }
        guard snapshot.title.npCommunicationId == before.npwr else {
            throw TrophySyncError.mergeRejected("PSN trophy set (\(snapshot.title.npCommunicationId)) does not match DAT (\(before.npwr))")
        }
        let snapshotAccountHex = try TrophyIdentifiers.accountHex(fromDecimalAccountID: snapshot.account.accountId)
        guard snapshotAccountHex == before.accountHex else {
            throw TrophySyncError.mergeRejected("Account ID mismatch: PSN (\(snapshotAccountHex)) vs DAT (\(before.accountHex))")
        }
        guard catalog.npwr == before.npwr, catalog.hash == before.catalogHash else {
            throw TrophySyncError.mergeRejected("Missing matching TROPHY.UCP for \(before.npwr)")
        }
        guard snapshot.trophies.count == before.total, catalog.trophies.count == before.total else {
            throw TrophySyncError.mergeRejected("PSN (\(snapshot.trophies.count)), catalog (\(catalog.trophies.count)), and DAT (\(before.total)) trophy counts differ")
        }

        var sectionsByType: [UInt32: T2TDSection] = [:]
        for sec in before.sections {
            guard sectionsByType[sec.type] == nil else {
                throw TrophySyncError.mergeRejected("Duplicate DAT sections are unsupported")
            }
            sectionsByType[sec.type] = sec
        }
        let sortedRanges = before.sections
            .map { ($0.offset, $0.offset + Int($0.count) * (Int($0.size) + 16)) }
            .sorted { $0.0 < $1.0 }
        for (idx, r) in sortedRanges.enumerated() {
            guard r.0 >= 0x150, (idx == 0 || r.0 >= sortedRanges[idx - 1].1) else {
                throw TrophySyncError.mergeRejected("Overlapping DAT sections are unsupported")
            }
        }

        guard let defs = sectionsByType[0x500], defs.size == 0xc0, Int(defs.count) == before.total,
              let state = sectionsByType[0x800], state.size == 0x50,
              let summary = sectionsByType[0x600], summary.size == 0x1f0, summary.count == 1,
              let groups = sectionsByType[0x700], groups.size == 0xb0,
              let groupDefs = sectionsByType[0x400], groupDefs.size == 0x90,
              groups.count == groupDefs.count else {
            throw TrophySyncError.mergeRejected("Unsupported DAT progress layout")
        }

        let sp = summary.offset + 16
        var groupMap: [Int: (p: Int, dp: Int)] = [:]
        for i in 0..<Int(groups.count) {
            let p = groups.offset + i * 0xc0 + 16
            let dp = groupDefs.offset + i * 0xa0 + 16
            let gid = Int(try BinaryIO.readUInt32BE(logical, at: p))
            guard Int(try BinaryIO.readUInt32BE(logical, at: dp)) == gid, groupMap[gid] == nil else {
                throw TrophySyncError.mergeRejected("Invalid DAT trophy groups")
            }
            groupMap[gid] = (p, dp)
        }

        var snapshotByID: [Int: PSNSnapshotTrophy] = [:]
        for t in snapshot.trophies {
            guard t.id >= 0, t.id < before.total, snapshotByID[t.id] == nil else {
                throw TrophySyncError.mergeRejected("Invalid or duplicate PSN trophy ID \(t.id)")
            }
            if t.earned {
                guard let dt = t.earnedDateTime else {
                    throw TrophySyncError.mergeRejected("Earned trophy #\(t.id) has no UTC timestamp")
                }
                _ = try TrophyTimestamp.ticks(fromISOString: dt)
            }
            snapshotByID[t.id] = t
        }

        var added: [MergedAddedTrophy] = []
        var conflicts: [Int] = []
        var datesUpdated: [MergedDateReplacement] = []
        var dateGroups = Set<Int>()
        var localOnly: [Int] = []
        var allowedBytes = Set<Int>()
        var groupLast: [Int: UInt64] = [:]
        var overallLast: UInt64 = 0

        func bitmap(_ start: Int, _ id: Int) -> Bool {
            (logical[start + (id >> 3)] & (1 << (id & 7))) != 0
        }
        func mark(_ start: Int, _ id: Int) {
            logical[start + (id >> 3)] |= (1 << (id & 7))
            allowedBytes.insert(start + (id >> 3))
        }
        func allowRange(_ start: Int, count: Int) {
            for i in start..<(start + count) { allowedBytes.insert(i) }
        }

        for old in before.trophies {
            guard let t = snapshotByID[old.id],
                  let meta = catalog.trophies[old.id],
                  let metaGrade = meta.grade,
                  t.grade == metaGrade else {
                throw TrophySyncError.mergeRejected("Trophy IDs or grades do not match the local catalog")
            }
            let p = state.offset + old.id * 96
            let dp = defs.offset + old.id * 208
            guard Int(try BinaryIO.readUInt32BE(logical, at: dp + 16)) == old.id,
                  try BinaryIO.readUInt32BE(logical, at: dp + 20) == metaGrade.numericCode else {
                throw TrophySyncError.mergeRejected("Trophy definition mismatch at ID #\(old.id)")
            }
            guard let group = Int(meta.group), let g = groupMap[group], bitmap(g.dp + 0x10, old.id) else {
                throw TrophySyncError.mergeRejected("Trophy group membership mismatch at ID #\(old.id)")
            }
            guard bitmap(sp + 0x70, old.id) == old.earned, bitmap(g.p + 0x30, old.id) == old.earned else {
                throw TrophySyncError.mergeRejected("Inconsistent earned-trophy bitmaps in local DAT")
            }

            if old.earned {
                var ticks = old.ticks
                if !t.earned {
                    localOnly.append(old.id)
                } else if let psnDate = t.earnedDateTime {
                    let psnTicks = try TrophyTimestamp.ticks(fromISOString: psnDate)
                    if ticks != psnTicks {
                        if datePolicy == .keepLocal {
                            conflicts.append(old.id)
                        } else {
                            ticks = psnTicks
                            BinaryIO.writeUInt64BE(ticks, into: &logical, at: p + 32)
                            allowRange(p + 32, count: 8)
                            BinaryIO.writeUInt64BE(ticks, into: &logical, at: p + 48)
                            allowRange(p + 48, count: 8)
                            dateGroups.insert(group)
                            datesUpdated.append(MergedDateReplacement(
                                id: old.id,
                                name: meta.name,
                                grade: metaGrade,
                                localDateTime: old.unlockedAt,
                                psnDateTime: psnDate,
                                group: group
                            ))
                        }
                    }
                }
                if ticks > overallLast { overallLast = ticks }
                if ticks > (groupLast[group] ?? 0) { groupLast[group] = ticks }
                continue
            }

            guard t.earned, let psnDate = t.earnedDateTime else { continue }
            guard (old.flags & ~0x10) == 0 else {
                throw TrophySyncError.mergeRejected("Unsupported locked-trophy flags at ID #\(old.id)")
            }

            let ticks = try TrophyTimestamp.ticks(fromISOString: psnDate)
            let isPlatinum = (metaGrade == .platinum)
            if !isPlatinum {
                guard meta.unlockComparator == "ge" else {
                    throw TrophySyncError.mergeRejected("Unsupported local unlock comparator for trophy #\(old.id)")
                }
                let kind = logical[dp + 64]
                let size = try BinaryIO.readUInt32BE(logical, at: dp + 68)
                guard (kind == 0x75 && size == 4) || (kind == 0x55 && size == 8) else {
                    throw TrophySyncError.mergeRejected("Unsupported progress target value type at ID #\(old.id)")
                }
                guard logical[dp + 65] == 0, logical[dp + 66] == 0, logical[dp + 67] == 0 else {
                    throw TrophySyncError.mergeRejected("Unsupported progress target value encoding at ID #\(old.id)")
                }
                let targetSlice = logical.subdata(in: (dp + 64)..<(dp + 80))
                logical.replaceSubrange((p + 64)..<(p + 80), with: targetSlice)
                allowRange(p + 64, count: 16)
            }

            let newFlags = old.flags | (isPlatinum ? 1 : 0x11)
            BinaryIO.writeUInt32BE(newFlags, into: &logical, at: p + 20)
            allowedBytes.insert(p + 23)
            if !isPlatinum {
                let prev24 = try BinaryIO.readUInt32BE(logical, at: p + 24)
                BinaryIO.writeUInt32BE(prev24 | 0x2000, into: &logical, at: p + 24)
                allowRange(p + 24, count: 4)
            }
            BinaryIO.writeUInt64BE(ticks, into: &logical, at: p + 32)
            allowRange(p + 32, count: 8)
            BinaryIO.writeUInt64BE(ticks, into: &logical, at: p + 48)
            allowRange(p + 48, count: 8)

            mark(sp + 0x70, old.id)
            mark(sp + 0x170, old.id)
            mark(g.p + 0x30, old.id)

            if ticks > overallLast { overallLast = ticks }
            if ticks > (groupLast[group] ?? 0) { groupLast[group] = ticks }

            added.append(MergedAddedTrophy(
                id: old.id,
                name: meta.name,
                grade: metaGrade,
                earnedDateTime: psnDate,
                group: group
            ))
        }

        // Platinum dependency check: all dependent trophies must now be earned.
        for item in added where item.grade == .platinum {
            let dp = defs.offset + item.id * 208
            var depCount = 0
            for depID in 0..<1024 where bitmap(dp + 80, depID) {
                guard depID < before.total else {
                    throw TrophySyncError.mergeRejected("Platinum depends on out-of-range trophy #\(depID)")
                }
                let depFlags = try BinaryIO.readUInt32BE(logical, at: state.offset + depID * 96 + 20)
                guard (depFlags & 1) != 0 else {
                    throw TrophySyncError.mergeRejected("Platinum depends on unearned trophy #\(depID)")
                }
                depCount += 1
            }
            guard depCount > 0 else {
                throw TrophySyncError.mergeRejected("Platinum dependency map is missing")
            }
        }

        if !added.isEmpty || !datesUpdated.isEmpty {
            for off in [sp + 0x30, sp + 0x60] {
                let existing = try BinaryIO.readUInt64BE(logical, at: off)
                if (!datesUpdated.isEmpty && overallLast != existing) || overallLast > existing {
                    BinaryIO.writeUInt64BE(overallLast, into: &logical, at: off)
                    allowRange(off, count: 8)
                }
            }
            for (gid, ticks) in groupLast {
                guard let g = groupMap[gid] else { continue }
                let off = g.p + 0x10
                let existing = try BinaryIO.readUInt64BE(logical, at: off)
                if (dateGroups.contains(gid) && ticks != existing) || ticks > existing {
                    BinaryIO.writeUInt64BE(ticks, into: &logical, at: off)
                    allowRange(off, count: 8)
                }
            }
        }

        for i in 0..<logical.count where logical[i] != before.logical[i] {
            guard allowedBytes.contains(i) else {
                throw TrophySyncError.mergeRejected("Unexpected change outside allowed progress fields at offset \(i)")
            }
        }

        var out = datBytes
        var changedBlocks = 0
        for i in 0..<before.blocks {
            let lRange = (i * T2PDFormat.blockPayloadSize)..<((i + 1) * T2PDFormat.blockPayloadSize)
            let blockSlice = logical.subdata(in: lRange)
            if blockSlice != before.logical.subdata(in: lRange) {
                let p = T2PDFormat.headerSize + i * T2PDFormat.blockStride
                out.replaceSubrange(p..<(p + T2PDFormat.blockPayloadSize), with: blockSlice)
                out.replaceSubrange((p + T2PDFormat.blockPayloadSize)..<(p + T2PDFormat.blockStride), with: BinaryIO.sha256(blockSlice))
                changedBlocks += 1
            }
        }

        let after = try T2PDFormat.parse(out)
        guard after.uid == before.uid,
              after.accountHex == before.accountHex,
              after.npwr == before.npwr,
              after.catalogHash == before.catalogHash,
              after.total == before.total else {
            throw TrophySyncError.mergeRejected("DAT identity or catalog changed unexpectedly")
        }

        let updatedByID = Dictionary(uniqueKeysWithValues: datesUpdated.map { ($0.id, $0) })
        for old in before.trophies {
            let now = after.trophies[old.id]
            if old.earned {
                let expectedTicks = try updatedByID[old.id].map { try TrophyTimestamp.ticks(fromISOString: $0.psnDateTime) } ?? old.ticks
                guard now.earned, now.ticks == expectedTicks, now.flags == old.flags else {
                    throw TrophySyncError.mergeRejected("Existing local trophy #\(old.id) changed unexpectedly")
                }
                let p = state.offset + old.id * 96
                for off in 0..<96 {
                    let isTimestampByte = (off >= 32 && off < 40) || (off >= 48 && off < 56)
                    if updatedByID[old.id] == nil || !isTimestampByte {
                        guard logical[p + off] == before.logical[p + off] else {
                            throw TrophySyncError.mergeRejected("Local trophy #\(old.id) changed outside timestamps")
                        }
                    }
                }
            }
        }

        var changedBytes = 0
        for i in 0..<out.count where out[i] != datBytes[i] {
            changedBytes += 1
        }

        let metadata = TrophyMergeMetadata(
            psnAccountId: snapshot.account.accountId,
            snapshotDownloadedAt: snapshot.downloadedAt,
            catalogVersions: ["local": catalog.version, "psn": snapshot.title.trophySetVersion],
            added: added,
            keptLocal: before.earned - datesUpdated.count,
            datePolicy: datePolicy,
            datesUpdated: datesUpdated,
            localOnly: localOnly,
            conflictsPreserved: conflicts,
            changedBlocks: changedBlocks,
            policy: datePolicy.reportPolicyName,
            source: source
        )

        return TrophyMergeResult(
            bytes: out,
            before: before,
            after: after,
            changedBytes: changedBytes,
            metadata: metadata
        )
    }
}
