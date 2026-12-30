import Foundation

public enum MergeItemStatus: String, Codable, Sendable {
    case readyToMerge = "ready_to_merge"
    case upToDate = "up_to_date"
    case missingLocalDat = "missing_local_dat"
    case missingCatalog = "missing_catalog"
    case accountMismatch = "account_mismatch"
    case unsupportedPlatform = "unsupported_platform"
    case incompatible = "incompatible"
    case localOnly = "local_only"

    public var displayLabel: String {
        switch self {
        case .readyToMerge: return "Ready to Merge"
        case .upToDate: return "Already Up to Date"
        case .missingLocalDat: return "Needs Game Launch on PS5"
        case .missingCatalog: return "Missing TROPHY.UCP"
        case .accountMismatch: return "Account ID Mismatch"
        case .unsupportedPlatform: return "Non-PS5 (Unsupported)"
        case .incompatible: return "Incompatible Structure"
        case .localOnly: return "Local-Only (Preserved)"
        }
    }
}

public struct GameMergePlanItem: Identifiable, Equatable, Sendable {
    public var id: String { "\(status.rawValue):\(npwr):\(localRecord?.dat.sha256 ?? psnSnapshot?.id ?? "")" }
    public let npwr: String
    public let titleName: String
    public let platform: String
    public let status: MergeItemStatus
    public let detailMessage: String
    public let localRecord: LocalDatRecord?
    public let psnSnapshot: PSNTitleSnapshot?
    public let mergeResult: TrophyMergeResult?
}

public struct ProfileMergePlan: Equatable, Sendable {
    public let profile: LocalUserProfile
    public let psnAccount: PSNAccountInfo
    public let datePolicy: MergeDatePolicy
    public let items: [GameMergePlanItem]

    public var mergeableItems: [GameMergePlanItem] {
        items.filter { $0.status == .readyToMerge }
    }

    public var totalTrophiesAdded: Int {
        mergeableItems.reduce(0) { $0 + ($1.mergeResult?.metadata.added.count ?? 0) }
    }

    public var totalDatesUpdated: Int {
        mergeableItems.reduce(0) { $0 + ($1.mergeResult?.metadata.datesUpdated.count ?? 0) }
    }

    public var totalConflictsPreserved: Int {
        items.reduce(0) { $0 + ($1.mergeResult?.metadata.conflictsPreserved.count ?? 0) }
    }

    public var totalLocalOnlyTrophiesPreserved: Int {
        items.reduce(0) { $0 + ($1.mergeResult?.metadata.localOnly.count ?? 0) }
    }
}

public enum ProfileMergePlanner {
    public static func buildPlan(
        profile: LocalUserProfile,
        scanResult: LocalScanResult,
        psnLibrary: PSNLoadedLibrary,
        datePolicy: MergeDatePolicy = .keepLocal
    ) -> ProfileMergePlan {
        let profileDats = scanResult.records.filter {
            $0.dat.uid == profile.uid && $0.dat.accountHex == profile.accountHex
        }

        // Index profile DATs by NPWR (flag duplicates clearly if multiple DATs exist for same NPWR)
        var datsByNpwr: [String: [LocalDatRecord]] = [:]
        for record in profileDats {
            datsByNpwr[record.dat.npwr, default: []].append(record)
        }

        var items: [GameMergePlanItem] = []
        var matchedNpwrs = Set<String>()

        for snap in psnLibrary.snapshots {
            let npwr = snap.title.npCommunicationId
            if !snap.isPS5 {
                items.append(GameMergePlanItem(
                    npwr: npwr,
                    titleName: snap.title.name,
                    platform: snap.title.platform,
                    status: .unsupportedPlatform,
                    detailMessage: "Platform \(snap.title.platform) (\(snap.title.npServiceName)) does not use PS5 TRPTITLE.DAT.",
                    localRecord: nil,
                    psnSnapshot: snap,
                    mergeResult: nil
                ))
                continue
            }

            guard let candidates = datsByNpwr[npwr], !candidates.isEmpty else {
                items.append(GameMergePlanItem(
                    npwr: npwr,
                    titleName: snap.title.name,
                    platform: snap.title.platform,
                    status: .missingLocalDat,
                    detailMessage: "No local TRPTITLE.DAT found for \(npwr) under user \(profile.uid). Launch this game once on your PS5 to generate it.",
                    localRecord: nil,
                    psnSnapshot: snap,
                    mergeResult: nil
                ))
                continue
            }

            matchedNpwrs.insert(npwr)
            if candidates.count > 1 {
                items.append(GameMergePlanItem(
                    npwr: npwr,
                    titleName: snap.title.name,
                    platform: snap.title.platform,
                    status: .incompatible,
                    detailMessage: "Multiple differing TRPTITLE.DAT files loaded for \(npwr) under user \(profile.uid). Keep only one.",
                    localRecord: candidates.first,
                    psnSnapshot: snap,
                    mergeResult: nil
                ))
                continue
            }

            let local = candidates[0]
            if local.dat.accountHex != psnLibrary.account.accountHex {
                items.append(GameMergePlanItem(
                    npwr: npwr,
                    titleName: snap.title.name,
                    platform: snap.title.platform,
                    status: .accountMismatch,
                    detailMessage: "DAT owner (\(local.dat.accountHex)) differs from PSN Account ID (\(psnLibrary.account.accountHex)).",
                    localRecord: local,
                    psnSnapshot: snap,
                    mergeResult: nil
                ))
                continue
            }

            let catalogKey = "\(local.dat.npwr):\(local.dat.catalogHash)"
            guard let catalogRecord = scanResult.catalogs[catalogKey] else {
                items.append(GameMergePlanItem(
                    npwr: npwr,
                    titleName: snap.title.name,
                    platform: snap.title.platform,
                    status: .missingCatalog,
                    detailMessage: "Missing matching TROPHY.UCP (SHA-1 \(local.dat.catalogHash)) for \(npwr).",
                    localRecord: local,
                    psnSnapshot: snap,
                    mergeResult: nil
                ))
                continue
            }

            do {
                let result = try TrophyMerger.merge(
                    datBytes: local.bytes,
                    snapshot: snap,
                    catalog: catalogRecord.catalog,
                    datePolicy: datePolicy,
                    source: psnLibrary.source
                )
                let hasChanges = !result.metadata.added.isEmpty || !result.metadata.datesUpdated.isEmpty
                let status: MergeItemStatus = hasChanges ? .readyToMerge : .upToDate
                let msg = hasChanges
                    ? "+\(result.metadata.added.count) added, \(result.metadata.datesUpdated.count) dates updated, \(result.metadata.localOnly.count) local-only kept"
                    : "Local DAT already includes all \(snap.earnedCount) PSN unlocks (\(result.metadata.localOnly.count) local-only kept)."
                items.append(GameMergePlanItem(
                    npwr: npwr,
                    titleName: catalogRecord.catalog.title,
                    platform: snap.title.platform,
                    status: status,
                    detailMessage: msg,
                    localRecord: local,
                    psnSnapshot: snap,
                    mergeResult: result
                ))
            } catch {
                items.append(GameMergePlanItem(
                    npwr: npwr,
                    titleName: catalogRecord.catalog.title,
                    platform: snap.title.platform,
                    status: .incompatible,
                    detailMessage: error.localizedDescription,
                    localRecord: local,
                    psnSnapshot: snap,
                    mergeResult: nil
                ))
            }
        }

        // Include skipped titles recorded during PSN fetch (e.g., non-PS5 titles skipped during download)
        for skipped in psnLibrary.skippedTitles {
            items.append(GameMergePlanItem(
                npwr: skipped.npCommunicationId,
                titleName: skipped.name,
                platform: skipped.platform,
                status: .unsupportedPlatform,
                detailMessage: skipped.reason,
                localRecord: nil,
                psnSnapshot: nil,
                mergeResult: nil
            ))
        }

        // Preserve local-only games in the profile that weren't in the PSN JSON
        for record in profileDats where !matchedNpwrs.contains(record.dat.npwr) {
            let catalog = scanResult.catalogs["\(record.dat.npwr):\(record.dat.catalogHash)"]?.catalog
            items.append(GameMergePlanItem(
                npwr: record.dat.npwr,
                titleName: catalog?.title ?? record.dat.npwr,
                platform: "PS5",
                status: .localOnly,
                detailMessage: "Not present in PSN data; original local progress (\(record.dat.earned)/\(record.dat.total)) preserved untouched.",
                localRecord: record,
                psnSnapshot: nil,
                mergeResult: nil
            ))
        }

        return ProfileMergePlan(
            profile: profile,
            psnAccount: psnLibrary.account,
            datePolicy: datePolicy,
            items: items
        )
    }
}
