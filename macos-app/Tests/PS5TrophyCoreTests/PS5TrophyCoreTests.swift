import Compression
import CryptoKit
import Foundation
@testable import PS5TrophyCore
import XCTest

final class PS5TrophyCoreTests: XCTestCase {
    private let oldUID = "11223344"
    private let newUID = "55667788"
    private let oldAccountHex = "1020304050607080"
    private let oldAccountDec = "1161981756646125696"
    private let newAccountHex = "0123456789abcdef"

    // MARK: - Test Fixture Builders

    private func makeUCP(npwr: String, count: Int = 4) throws -> Data {
        let trophies: [[String: Any]] = (0..<count).map { i in
            let grade = i == 0 ? "P" : (i == 1 ? "G" : (i == 2 ? "S" : "B"))
            var obj: [String: Any] = [
                "id": String(format: "%04d", i),
                "grade": grade,
                "hidden": i == 2,
                "groupId": "0000",
            ]
            if i != 0 {
                obj["unlockCondition"] = ["comparator": "ge"]
            }
            return obj
        }
        let conf: [String: Any] = [
            "trophyNpCommId": npwr,
            "trophySetVersion": "1.0",
            "trophies": trophies,
        ]
        let meta: [String: Any] = [
            "metadata": [
                "titleMetadata": ["name": "Synthetic Game \(npwr)"],
                "trophyMetadata": (0..<count).map { i in
                    [
                        "id": String(format: "%04d", i),
                        "name": "Trophy \(i)",
                        "detail": "Description \(i)",
                    ]
                },
            ]
        ]
        let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d])
        let entries: [(String, Data)] = [
            ("tropconf.json", try JSONSerialization.data(withJSONObject: conf)),
            ("tropmeta_en-US.json", try JSONSerialization.data(withJSONObject: meta)),
            ("icon0_en-US.png", png),
        ]

        var dataOffset = 96 + entries.count * 64
        var positions: [(name: String, data: Data, offset: Int)] = []
        for (name, data) in entries {
            positions.append((name, data, dataOffset))
            dataOffset += data.count
        }
        var out = Data(count: dataOffset)
        writeBE32(0xb228_c60a, into: &out, at: 0)
        writeBE32(1, into: &out, at: 4)
        writeBE64(UInt64(out.count), into: &out, at: 8)
        writeBE32(UInt32(entries.count), into: &out, at: 16)
        writeBE32(64, into: &out, at: 20)

        for (idx, pos) in positions.enumerated() {
            let p = 96 + idx * 64
            let nameData = pos.name.data(using: .utf8)!
            out.replaceSubrange(p..<(p + min(32, nameData.count)), with: nameData.prefix(32))
            writeBE64(UInt64(pos.offset), into: &out, at: p + 32)
            writeBE64(UInt64(pos.data.count), into: &out, at: p + 40)
            out.replaceSubrange(pos.offset..<(pos.offset + pos.data.count), with: pos.data)
        }
        let sha1 = Data(Insecure.SHA1.hash(data: out))
        out.replaceSubrange(28..<48, with: sha1)
        return out
    }

    private func makeDat(
        npwr: String,
        ucp: Data,
        uid: String = "11223344",
        accountHex: String = "1020304050607080",
        count: Int = 4,
        earned: [Int] = [1],
        u64Target: Bool = false,
        dlc: Bool = false
    ) throws -> (bytes: Data, catalog: ParsedUCP) {
        let groupCount = dlc ? 2 : 1
        let catalog0 = try UCPFormat.parse(ucp)
        // Build customized catalog with groups if dlc
        var customTrophies = catalog0.trophies
        for i in 0..<count {
            let grp = (dlc && i >= count / 2) ? "0001" : "0000"
            if let t = customTrophies[i] {
                customTrophies[i] = UCPTrophyDefinition(
                    id: t.id,
                    name: t.name,
                    description: t.description,
                    grade: t.grade,
                    hidden: t.hidden,
                    group: grp,
                    unlockComparator: t.unlockComparator,
                    iconPNG: t.iconPNG
                )
            }
        }
        let catalog = ParsedUCP(
            npwr: catalog0.npwr,
            hash: catalog0.hash,
            title: catalog0.title,
            version: catalog0.version,
            language: catalog0.language,
            trophies: customTrophies,
            titleIconPNG: catalog0.titleIconPNG,
            byteCount: catalog0.byteCount
        )

        let defs: [(type: UInt32, size: Int, count: Int)] = [
            (1, 0x30, 1),
            (2, 0x60, 1),
            (0x100, 0x40, 1),
            (0x300, 0x480, 1),
            (0x400, 0x90, groupCount),
            (0x500, 0xc0, count),
            (0x600, 0x1f0, 1),
            (0x700, 0xb0, groupCount),
            (0x800, 0x50, count),
        ]
        var off = 0x150
        var sections: [(type: UInt32, size: Int, count: Int, off: Int)] = []
        for d in defs {
            sections.append((d.type, d.size, d.count, off))
            off += d.count * (d.size + 16)
        }
        let blocks = (off + 1023) / 1024
        var d = Data(count: blocks * 1024)
        d.replaceSubrange(0..<4, with: "T2TD".data(using: .ascii)!)
        writeBE32(0x10000, into: &d, at: 4)
        writeBE32(9, into: &d, at: 8)

        for (i, s) in sections.enumerated() {
            let p = 0x30 + i * 32
            writeBE32(s.type, into: &d, at: p)
            writeBE32(UInt32(s.size), into: &d, at: p + 4)
            writeBE32(1, into: &d, at: p + 8)
            writeBE32(UInt32(s.count), into: &d, at: p + 12)
            writeBE64(UInt64(s.off), into: &d, at: p + 16)
            for j in 0..<s.count {
                let r = s.off + j * (s.size + 16)
                writeBE32(s.type, into: &d, at: r)
                writeBE32(UInt32(s.size), into: &d, at: r + 4)
                if s.type == 0x500 || s.type == 0x800 {
                    writeBE32(UInt32(j), into: &d, at: r + 16)
                }
            }
        }

        d.replaceSubrange(0x1c0..<0x1c8, with: Data(hexString: accountHex)!)
        d.replaceSubrange(0x1c8..<0x1cc, with: Data(hexString: uid)!)
        d.replaceSubrange(0x210..<0x224, with: ucp.subdata(in: 28..<48))
        d.replaceSubrange(0x260..<0x26c, with: npwr.data(using: .ascii)!)

        let secByType = Dictionary(uniqueKeysWithValues: sections.map { ($0.type, $0) })
        let s400 = secByType[0x400]!
        let s500 = secByType[0x500]!
        let s600 = secByType[0x600]!
        let s700 = secByType[0x700]!
        let s800 = secByType[0x800]!

        if dlc {
            writeBE32(1, into: &d, at: s400.off + 0xa0 + 16)
            writeBE32(1, into: &d, at: s700.off + 0xc0 + 16)
        }

        let baseTicks = try TrophyTimestamp.ticks(fromISOString: "2020-01-02T03:04:05.000Z")
        for i in 0..<count {
            let grp = (dlc && i >= count / 2) ? 1 : 0
            let dp = s500.off + i * 208
            let p = s800.off + i * 96
            let grade = catalog.trophies[i]!.grade!
            writeBE32(grade.numericCode, into: &d, at: dp + 20)
            if i != 0 {
                d[dp + 64] = u64Target ? 0x55 : 0x75
                writeBE32(u64Target ? 8 : 4, into: &d, at: dp + 68)
                if u64Target {
                    writeBE64(5_000_000_000 + UInt64(i), into: &d, at: dp + 72)
                } else {
                    writeBE32(UInt32(50 + i), into: &d, at: dp + 72)
                }
            } else {
                for j in 1..<count {
                    d[dp + 80 + (j >> 3)] |= UInt8(1 << (j & 7))
                }
            }
            d[s400.off + grp * 0xa0 + 16 + 0x10 + (i >> 3)] |= UInt8(1 << (i & 7))
            if earned.contains(i) {
                let ticks = baseTicks + UInt64(i) * 1_000_000
                writeBE32(grade == .platinum ? 0x01 : 0x11, into: &d, at: p + 20)
                if grade != .platinum {
                    writeBE32(0x2000, into: &d, at: p + 24)
                    d.replaceSubrange((p + 64)..<(p + 80), with: d.subdata(in: (dp + 64)..<(dp + 80)))
                }
                writeBE64(ticks, into: &d, at: p + 32)
                writeBE64(ticks, into: &d, at: p + 48)
                for start in [s600.off + 16 + 0x70, s600.off + 16 + 0x170, s700.off + grp * 0xc0 + 16 + 0x30] {
                    d[start + (i >> 3)] |= UInt8(1 << (i & 7))
                }
            }
        }

        var out = Data(count: 64 + blocks * 1056)
        out.replaceSubrange(0..<4, with: "T2PD".data(using: .ascii)!)
        writeBE32(0x10000, into: &out, at: 4)
        writeBE64(1056, into: &out, at: 8)
        writeBE64(UInt64(blocks), into: &out, at: 32)
        for i in 0..<blocks {
            let block = d.subdata(in: (i * 1024)..<((i + 1) * 1024))
            let p = 64 + i * 1056
            out.replaceSubrange(p..<(p + 1024), with: block)
            out.replaceSubrange((p + 1024)..<(p + 1056), with: Data(SHA256.hash(data: block)))
        }
        return (out, catalog)
    }

    private func makeSnapshot(npwr: String, catalog: ParsedUCP, earnedIDs: [Int], date: String = "2025-01-02T03:04:05.123Z", platform: String = "PS5", service: String = "trophy2") -> PSNTitleSnapshot {
        let trophies = (0..<catalog.trophies.count).map { id in
            let def = catalog.trophies[id]!
            let isEarned = earnedIDs.contains(id)
            return PSNSnapshotTrophy(
                id: id,
                grade: def.grade!,
                earned: isEarned,
                earnedDateTime: isEarned ? date : nil,
                name: def.name,
                description: def.description,
                hidden: def.hidden
            )
        }
        return PSNTitleSnapshot(
            schema: PSNBackupCodec.singleSchema,
            version: 1,
            downloadedAt: "2026-10-30T00:00:00Z",
            account: PSNAccountInfo(accountId: oldAccountDec, accountHex: oldAccountHex, onlineId: "tester"),
            title: PSNTitleMetadataInfo(
                npCommunicationId: npwr,
                name: catalog.title,
                platform: platform,
                npServiceName: service,
                trophySetVersion: "01.00"
            ),
            trophies: trophies
        )
    }

    private func writeBE32(_ v: UInt32, into data: inout Data, at offset: Int) {
        data[offset] = UInt8((v >> 24) & 0xff)
        data[offset + 1] = UInt8((v >> 16) & 0xff)
        data[offset + 2] = UInt8((v >> 8) & 0xff)
        data[offset + 3] = UInt8(v & 0xff)
    }

    private func writeBE64(_ v: UInt64, into data: inout Data, at offset: Int) {
        writeBE32(UInt32((v >> 32) & 0xffff_ffff), into: &data, at: offset)
        writeBE32(UInt32(v & 0xffff_ffff), into: &data, at: offset + 4)
    }

    private func writeLE16(_ v: UInt16, into data: inout Data, at offset: Int) {
        data[offset] = UInt8(v & 0xff)
        data[offset + 1] = UInt8((v >> 8) & 0xff)
    }

    private func writeLE32(_ v: UInt32, into data: inout Data, at offset: Int) {
        data[offset] = UInt8(v & 0xff)
        data[offset + 1] = UInt8((v >> 8) & 0xff)
        data[offset + 2] = UInt8((v >> 16) & 0xff)
        data[offset + 3] = UInt8((v >> 24) & 0xff)
    }

    private func makeZip(entries: [(String, Data, Bool)]) -> Data {
        var localBlob = Data()
        var centralBlob = Data()
        for (name, rawData, deflate) in entries {
            let nameBytes = name.data(using: .utf8)!
            let crc = ZipReader.crc32(rawData)
            let payload: Data
            let method: UInt16
            if deflate {
                var dst = Data(count: rawData.count + 64)
                let compCount = dst.withUnsafeMutableBytes { dstBuf in
                    rawData.withUnsafeBytes { srcBuf in
                        compression_encode_buffer(
                            dstBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                            rawData.count + 64,
                            srcBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                            rawData.count,
                            nil,
                            COMPRESSION_ZLIB
                        )
                    }
                }
                payload = dst.prefix(compCount)
                method = 8
            } else {
                payload = rawData
                method = 0
            }

            let localOffset = UInt32(localBlob.count)
            var h = Data(count: 30)
            writeLE32(0x0403_4b50, into: &h, at: 0)
            writeLE16(20, into: &h, at: 4)
            writeLE16(method, into: &h, at: 8)
            writeLE32(crc, into: &h, at: 14)
            writeLE32(UInt32(payload.count), into: &h, at: 18)
            writeLE32(UInt32(rawData.count), into: &h, at: 22)
            writeLE16(UInt16(nameBytes.count), into: &h, at: 26)
            localBlob.append(h)
            localBlob.append(nameBytes)
            localBlob.append(payload)

            var c = Data(count: 46)
            writeLE32(0x0201_4b50, into: &c, at: 0)
            writeLE16(20, into: &c, at: 4)
            writeLE16(20, into: &c, at: 6)
            writeLE16(method, into: &c, at: 10)
            writeLE32(crc, into: &c, at: 16)
            writeLE32(UInt32(payload.count), into: &c, at: 20)
            writeLE32(UInt32(rawData.count), into: &c, at: 24)
            writeLE16(UInt16(nameBytes.count), into: &c, at: 28)
            writeLE32(localOffset, into: &c, at: 42)
            centralBlob.append(c)
            centralBlob.append(nameBytes)
        }
        var eocd = Data(count: 22)
        writeLE32(0x0605_4b50, into: &eocd, at: 0)
        writeLE16(UInt16(entries.count), into: &eocd, at: 8)
        writeLE16(UInt16(entries.count), into: &eocd, at: 10)
        writeLE32(UInt32(centralBlob.count), into: &eocd, at: 12)
        writeLE32(UInt32(localBlob.count), into: &eocd, at: 16)
        return localBlob + centralBlob + eocd
    }

    // MARK: - Tests

    func testT2PDParseCorruptionAndOwnerRewrite() throws {
        let ucp = try makeUCP(npwr: "NPWR00001_00")
        let (dat, _) = try makeDat(npwr: "NPWR00001_00", ucp: ucp)
        let parsed = try T2PDFormat.parse(dat)
        XCTAssertEqual(parsed.npwr, "NPWR00001_00")
        XCTAssertEqual(parsed.uid, oldUID)
        XCTAssertEqual(parsed.accountHex, oldAccountHex)
        XCTAssertEqual(parsed.earned, 1)
        XCTAssertEqual(parsed.total, 4)

        // Corrupt a payload byte and verify SHA-256 check fails
        var corrupted = dat
        corrupted[100] ^= 0xff
        XCTAssertThrowsError(try T2PDFormat.parse(corrupted))

        // Rewrite owner and verify trophies stay intact
        let rewritten = try T2PDFormat.rewriteOwner(dat, uid: newUID, account: newAccountHex)
        XCTAssertEqual(rewritten.after.uid, newUID)
        XCTAssertEqual(rewritten.after.accountHex, newAccountHex)
        XCTAssertEqual(rewritten.before.trophies, rewritten.after.trophies)
    }

    func testUCPParseAndTamperRejection() throws {
        let ucp = try makeUCP(npwr: "NPWR00002_00", count: 5)
        let parsed = try UCPFormat.parse(ucp)
        XCTAssertEqual(parsed.npwr, "NPWR00002_00")
        XCTAssertEqual(parsed.trophies.count, 5)
        XCTAssertNotNil(parsed.titleIconPNG)

        var tampered = ucp
        tampered[tampered.count - 5] ^= 0x01
        XCTAssertThrowsError(try UCPFormat.parse(tampered))
    }

    func testZipReaderStoreAndDeflate() throws {
        let ucp = try makeUCP(npwr: "NPWR00001_00")
        let (dat, _) = try makeDat(npwr: "NPWR00001_00", ucp: ucp)
        let zipBytes = makeZip(entries: [
            ("user/home/\(oldUID)/trophy2/nobackup/data/NPWR00001_00/TRPTITLE.DAT", dat, true),
            ("user/trophy2/nobackup/conf/NPWR00001_00/TROPHY.UCP", ucp, false),
            ("ignored.txt", Data("hello".utf8), true),
        ])
        let extracted = try ZipReader.extractTrophyEntries(from: zipBytes)
        XCTAssertEqual(extracted.count, 2)
        XCTAssertEqual(extracted[0].data, dat)
        XCTAssertEqual(extracted[1].data, ucp)
    }

    func testTrophyMergerUnionU32U64DLCPlatinumAndDatePolicies() throws {
        for u64 in [false, true] {
            let ucp = try makeUCP(npwr: "NPWR00001_00", count: 6)
            let (dat, catalog) = try makeDat(npwr: "NPWR00001_00", ucp: ucp, count: 6, earned: [1], u64Target: u64, dlc: true)
            let snap = makeSnapshot(npwr: "NPWR00001_00", catalog: catalog, earnedIDs: [0, 1, 2, 3, 4, 5])

            // Keep local dates
            let mergedLocal = try TrophyMerger.merge(datBytes: dat, snapshot: snap, catalog: catalog, datePolicy: .keepLocal)
            XCTAssertEqual(mergedLocal.before.earned, 1)
            XCTAssertEqual(mergedLocal.after.earned, 6)
            XCTAssertEqual(mergedLocal.metadata.added.count, 5)
            XCTAssertEqual(mergedLocal.metadata.conflictsPreserved, [1])
            XCTAssertEqual(mergedLocal.after.trophies[1].ticks, mergedLocal.before.trophies[1].ticks)
            XCTAssertEqual(mergedLocal.after.trophies[0].flags, 0x01) // Platinum flag

            // Idempotent repeat
            let repeatLocal = try TrophyMerger.merge(datBytes: mergedLocal.bytes, snapshot: snap, catalog: catalog, datePolicy: .keepLocal)
            XCTAssertEqual(repeatLocal.changedBytes, 0)
            XCTAssertEqual(repeatLocal.metadata.added.count, 0)

            // Use PSN dates updates shared trophy #1 timestamp
            let mergedPSN = try TrophyMerger.merge(datBytes: dat, snapshot: snap, catalog: catalog, datePolicy: .usePSN)
            XCTAssertEqual(mergedPSN.metadata.datesUpdated.count, 1)
            XCTAssertEqual(mergedPSN.after.trophies[1].ticks, try TrophyTimestamp.ticks(fromISOString: "2025-01-02T03:04:05.123Z"))
        }
    }

    func testMultiGamePSNJSONCodecPlannerAndSafeDualExport() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ps5-sync-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let backupInputDir = tmp.appendingPathComponent("console_dump")
        let exportParentDir = tmp.appendingPathComponent("export_out")
        try FileManager.default.createDirectory(at: exportParentDir, withIntermediateDirectories: true)

        // Create 3 games locally:
        // 1) NPWR00001_00: local has [1], PSN has [1,2,3] -> mergeable (+2, local [1] preserved)
        // 2) NPWR00002_00: local has [1,2], PSN has [1] -> upToDate (local-only [2] preserved!)
        // 3) NPWR00003_00: local-only game not in PSN -> localOnly (preserved in backup/)
        let ucp1 = try makeUCP(npwr: "NPWR00001_00", count: 4)
        let (dat1, cat1) = try makeDat(npwr: "NPWR00001_00", ucp: ucp1, count: 4, earned: [1])
        let ucp2 = try makeUCP(npwr: "NPWR00002_00", count: 4)
        let (dat2, cat2) = try makeDat(npwr: "NPWR00002_00", ucp: ucp2, count: 4, earned: [1, 2])
        let ucp3 = try makeUCP(npwr: "NPWR00003_00", count: 4)
        let (dat3, _) = try makeDat(npwr: "NPWR00003_00", ucp: ucp3, count: 4, earned: [1])

        // Write console dump tree
        for (npwr, dat, ucp) in [("NPWR00001_00", dat1, ucp1), ("NPWR00002_00", dat2, ucp2), ("NPWR00003_00", dat3, ucp3)] {
            let datURL = backupInputDir.appendingPathComponent("user/home/\(oldUID)/trophy2/nobackup/data/\(npwr)/TRPTITLE.DAT")
            let ucpURL = backupInputDir.appendingPathComponent("user/trophy2/nobackup/conf/\(npwr)/TROPHY.UCP")
            try FileManager.default.createDirectory(at: datURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: ucpURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try dat.write(to: datURL)
            try ucp.write(to: ucpURL)
        }

        // Build multi-game PSN export JSON including:
        // - NPWR00001_00 (PS5, mergeable)
        // - NPWR00002_00 (PS5, upToDate with local-only trophy 2)
        // - NPWR00004_00 (PS5, missing local DAT -> needs game launch)
        // - NPWR00005_00 (PS4, unsupported platform)
        let ucp4 = try makeUCP(npwr: "NPWR00004_00", count: 4)
        let cat4 = try UCPFormat.parse(ucp4)
        let ucp5 = try makeUCP(npwr: "NPWR00005_00", count: 4)
        let cat5 = try UCPFormat.parse(ucp5)

        let fullExport = PSNFullExport(
            exportedAt: "2026-10-30T00:00:00Z",
            account: PSNAccountInfo(accountId: oldAccountDec, accountHex: oldAccountHex, onlineId: "tester"),
            titles: [
                makeSnapshot(npwr: "NPWR00001_00", catalog: cat1, earnedIDs: [1, 2, 3]),
                makeSnapshot(npwr: "NPWR00002_00", catalog: cat2, earnedIDs: [1]),
                makeSnapshot(npwr: "NPWR00004_00", catalog: cat4, earnedIDs: [1, 2]),
                makeSnapshot(npwr: "NPWR00005_00", catalog: cat5, earnedIDs: [1], platform: "PS4", service: "trophy"),
            ]
        )
        let jsonData = try PSNBackupCodec.encodeFullExport(fullExport)
        let importedLibrary = try PSNBackupCodec.decodeImportedJSON(jsonData)
        XCTAssertEqual(importedLibrary.snapshots.count, 4)

        let scan = LocalLibraryScanner.scan(urls: [backupInputDir])
        XCTAssertEqual(scan.records.count, 3)
        XCTAssertEqual(scan.profiles.count, 1)

        let plan = ProfileMergePlanner.buildPlan(profile: scan.profiles[0], scanResult: scan, psnLibrary: importedLibrary)
        XCTAssertEqual(plan.mergeableItems.count, 1)
        XCTAssertEqual(plan.totalTrophiesAdded, 2)
        XCTAssertEqual(plan.items.filter { $0.status == .upToDate }.count, 1)
        XCTAssertEqual(plan.items.filter { $0.status == .missingLocalDat }.count, 1)
        XCTAssertEqual(plan.items.filter { $0.status == .unsupportedPlatform }.count, 1)
        XCTAssertEqual(plan.items.filter { $0.status == .localOnly }.count, 1)

        let summary = try SafeExporter.export(plan: plan, allProfileRecords: scan.records, into: exportParentDir)
        XCTAssertEqual(summary.backupCount, 3)
        XCTAssertEqual(summary.modifiedCount, 1)

        // Verify backup/ matches originals byte-for-byte
        let backedUp1 = try Data(contentsOf: summary.backupDirectory.appendingPathComponent("user/home/\(oldUID)/trophy2/nobackup/data/NPWR00001_00/TRPTITLE.DAT"))
        XCTAssertEqual(backedUp1, dat1)

        // Verify modified/ contains updated DAT with 3 earned trophies & original local [1] timestamp preserved
        let modified1URL = summary.modifiedDirectory.appendingPathComponent("user/home/\(oldUID)/trophy2/nobackup/data/NPWR00001_00/TRPTITLE.DAT")
        let modified1 = try T2PDFormat.parse(try Data(contentsOf: modified1URL))
        XCTAssertEqual(modified1.earned, 3)
        XCTAssertEqual(modified1.trophies[1].ticks, try T2PDFormat.parse(dat1).trophies[1].ticks)

        // Verify original input file was never touched
        let source1After = try Data(contentsOf: backupInputDir.appendingPathComponent("user/home/\(oldUID)/trophy2/nobackup/data/NPWR00001_00/TRPTITLE.DAT"))
        XCTAssertEqual(source1After, dat1)
    }

    func testPSNClientAuthPaginationAndBulkDownloadWithMockTransport() async throws {
        final class MockTransport: PSNHTTPTransport, @unchecked Sendable {
            func perform(_ request: URLRequest) async throws -> PSNHTTPResponse {
                let url = request.url!
                if url.path == "/api/authz/v3/oauth/authorize" {
                    return PSNHTTPResponse(statusCode: 302, headers: ["location": "com.scee.psxandroid.scecompcall://redirect/?code=auth-code-1"], body: Data())
                }
                if url.path == "/api/authz/v3/oauth/token" {
                    let json = #"{"access_token":"access-token-12345","refresh_token":"refresh-token-12345","expires_in":3600}"#
                    return PSNHTTPResponse(statusCode: 200, headers: [:], body: Data(json.utf8))
                }
                if url.path == "/api/trophy/v1/users/me/trophySummary" {
                    let json = #"{"accountId":"1161981756646125696","trophyLevel":12,"earnedTrophies":{"platinum":1,"gold":2,"silver":3,"bronze":4}}"#
                    return PSNHTTPResponse(statusCode: 200, headers: [:], body: Data(json.utf8))
                }
                if url.path == "/api/userProfile/v1/internal/users/1161981756646125696/profiles" {
                    return PSNHTTPResponse(statusCode: 200, headers: [:], body: Data(#"{"onlineId":"MockUser"}"#.utf8))
                }
                if url.path == "/api/trophy/v1/users/me/trophyTitles" {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en-US")
                    let json = #"{"trophyTitles":[{"npCommunicationId":"NPWR00001_00","npServiceName":"trophy2","trophyTitleName":"PS5 Game","trophyTitleIconUrl":"https://image.api.playstation.com/title.png","trophyTitlePlatform":"PS5","progress":50,"trophySetVersion":"01.00"}],"totalItemCount":1}"#
                    return PSNHTTPResponse(statusCode: 200, headers: [:], body: Data(json.utf8))
                }
                if url.path == "/api/trophy/v1/npCommunicationIds/NPWR00001_00/trophyGroups/all/trophies" {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en-US")
                    let json = #"{"trophySetVersion":"01.00","totalItemCount":2,"trophies":[{"trophyId":0,"trophyHidden":false,"trophyType":"platinum","trophyName":"Plat","trophyDetail":"All","trophyIconUrl":"https://image.api.playstation.com/t0.png"},{"trophyId":1,"trophyHidden":false,"trophyType":"bronze","trophyName":"First","trophyDetail":"Start"}]}"#
                    return PSNHTTPResponse(statusCode: 200, headers: [:], body: Data(json.utf8))
                }
                if url.path == "/api/trophy/v1/users/me/npCommunicationIds/NPWR00001_00/trophyGroups/all/trophies" {
                    let json = #"{"trophySetVersion":"01.00","totalItemCount":2,"trophies":[{"trophyId":0,"trophyType":"platinum","earned":false},{"trophyId":1,"trophyType":"bronze","earned":true,"earnedDateTime":"2025-05-01T10:00:00Z"}]}"#
                    return PSNHTTPResponse(statusCode: 200, headers: [:], body: Data(json.utf8))
                }
                return PSNHTTPResponse(statusCode: 404, headers: [:], body: Data())
            }
        }

        actor MemoryStore: SessionTokenStore {
            var token: String?
            func loadRefreshToken() async throws -> String? { token }
            func saveRefreshToken(_ t: String) async throws { token = t }
            func clear() async throws { token = nil }
        }

        let store = MemoryStore()
        let client = PSNClient(transport: MockTransport(), sessionStore: store)
        let profile = try await client.connect(npssoInput: String(repeating: "a", count: 64))
        XCTAssertEqual(profile.account.onlineId, "MockUser")
        let saved = try await store.loadRefreshToken()
        XCTAssertEqual(saved, "refresh-token-12345")

        let library = try await client.downloadAllTitles()
        XCTAssertEqual(library.snapshots.count, 1)
        XCTAssertEqual(library.snapshots[0].title.iconUrl, "https://image.api.playstation.com/title.png")
        XCTAssertEqual(library.snapshots[0].trophies[0].iconUrl, "https://image.api.playstation.com/t0.png")
        XCTAssertEqual(library.snapshots[0].earnedCount, 1)
        XCTAssertEqual(library.snapshots[0].trophies[1].earnedDateTime, "2025-05-01T10:00:00Z")
    }

    func testByteForByteParityWithKIKTrophyReferenceFixtures() throws {
        guard let dir = ProcessInfo.processInfo.environment["KIK_CROSS_FIXTURES"] else {
            return
        }
        let base = URL(fileURLWithPath: dir)
        for tag in ["u32", "u64"] {
            let inputDat = try Data(contentsOf: base.appendingPathComponent("\(tag)_input.dat"))
            let inputUcp = try Data(contentsOf: base.appendingPathComponent("\(tag)_input.ucp"))
            let snapData = try Data(contentsOf: base.appendingPathComponent("\(tag)_snapshot.json"))
            let expectedLocal = try Data(contentsOf: base.appendingPathComponent("\(tag)_expected_local.dat"))
            let expectedPSN = try Data(contentsOf: base.appendingPathComponent("\(tag)_expected_psn.dat"))

            let catalog = try UCPFormat.parse(inputUcp)
            let library = try PSNBackupCodec.decodeImportedJSON(snapData)
            XCTAssertEqual(library.snapshots.count, 1)

            let swiftLocal = try TrophyMerger.merge(
                datBytes: inputDat,
                snapshot: library.snapshots[0],
                catalog: catalog,
                datePolicy: .keepLocal
            )
            XCTAssertEqual(swiftLocal.bytes, expectedLocal, "Swift local merge diverged byte-for-byte for \(tag)")

            let swiftPSN = try TrophyMerger.merge(
                datBytes: inputDat,
                snapshot: library.snapshots[0],
                catalog: catalog,
                datePolicy: .usePSN
            )
            XCTAssertEqual(swiftPSN.bytes, expectedPSN, "Swift PSN-date merge diverged byte-for-byte for \(tag)")
        }
    }

    func testPS5CrossPlatformTagAndLarge297TrophySet() throws {
        let ucp = try makeUCP(npwr: "NPWR37139_00", count: 297)
        let (dat, catalog) = try makeDat(npwr: "NPWR37139_00", ucp: ucp, count: 297, earned: [1])
        let snap = makeSnapshot(npwr: "NPWR37139_00", catalog: catalog, earnedIDs: [1, 200, 296], platform: "PS5,PSPC", service: "trophy2")
        XCTAssertTrue(snap.isPS5)
        let merged = try TrophyMerger.merge(datBytes: dat, snapshot: snap, catalog: catalog)
        XCTAssertEqual(merged.after.earned, 3)
        XCTAssertEqual(merged.after.total, 297)
        XCTAssertTrue(merged.after.trophies[296].earned)
    }
}
