import Foundation

public struct LocalDatRecord: Equatable, Identifiable, Sendable {
    public var id: String { dat.sha256 }
    public let dat: ParsedDat
    public let bytes: Data
    public let sourceDisplayPath: String

    public var consoleRelativePath: String {
        "user/home/\(dat.uid)/trophy2/nobackup/data/\(dat.npwr)/TRPTITLE.DAT"
    }
}

public struct LocalCatalogRecord: Equatable, Sendable {
    public let catalog: ParsedUCP
    public let sourceDisplayPath: String

    public var key: String { "\(catalog.npwr):\(catalog.hash)" }
}

public struct LocalUserProfile: Equatable, Identifiable, Hashable, Sendable {
    public var id: String { "\(uid):\(accountHex)" }
    public let uid: String
    public let accountHex: String
    public let accountBase64: String
    public let datCount: Int
}

public struct LocalScanResult: Equatable, Sendable {
    public let records: [LocalDatRecord]
    public let catalogs: [String: LocalCatalogRecord]
    public let profiles: [LocalUserProfile]
    public let warnings: [String]
    public let errors: [String]

    public init(
        records: [LocalDatRecord],
        catalogs: [String: LocalCatalogRecord],
        profiles: [LocalUserProfile],
        warnings: [String],
        errors: [String]
    ) {
        self.records = records
        self.catalogs = catalogs
        self.profiles = profiles
        self.warnings = warnings
        self.errors = errors
    }
}

public enum LocalLibraryScanner {
    public static let maxEntries = 10_000
    public static let maxDepth = 16
    public static let maxTotalBytes = 256 * 1024 * 1024
    public static let maxRecords = 512

    public static func scan(urls: [URL]) -> LocalScanResult {
        var entryCount = 0
        var totalBytes = 0
        var warnings: [String] = []
        var errors: [String] = []
        var rawEntries: [(data: Data, source: String, isDat: Bool)] = []
        let fm = FileManager.default

        func readRegularFile(_ url: URL, maxBytes: Int) throws -> Data {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            guard (attrs[.type] as? FileAttributeType) == .typeRegular else {
                throw TrophySyncError.invalidDat("Not a regular file")
            }
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0, size <= maxBytes else {
                throw TrophySyncError.invalidDat("File exceeds size limit (\(maxBytes) bytes)")
            }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        }

        func walk(_ url: URL, depth: Int) throws {
            entryCount += 1
            guard entryCount <= maxEntries else {
                throw TrophySyncError.invalidDat("Scan limit exceeded (10,000 entries)")
            }
            guard depth <= maxDepth else { return }

            let attrs = try fm.attributesOfItem(atPath: url.path)
            let type = attrs[.type] as? FileAttributeType
            if type == .typeSymbolicLink { return }

            if type == .typeDirectory {
                let children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    try walk(child, depth: depth + 1)
                }
                return
            }

            guard type == .typeRegular else { return }
            let ext = url.pathExtension.lowercased()
            guard ["dat", "ucp", "zip"].contains(ext) else { return }

            let baseUpper = url.lastPathComponent.uppercased()
            if depth > 0 && ext != "zip" && baseUpper != "TRPTITLE.DAT" && baseUpper != "TROPHY.UCP" {
                return
            }

            let maxAllowed = ext == "zip"
                ? ZipReader.maxZipBytes
                : (ext == "dat" ? T2PDFormat.maxDatBytes : UCPFormat.maxUcpBytes)
            let bytes = try readRegularFile(url, maxBytes: maxAllowed)

            if ext == "zip" {
                for z in try ZipReader.extractTrophyEntries(from: bytes) {
                    totalBytes += z.data.count
                    guard totalBytes <= maxTotalBytes else {
                        throw TrophySyncError.invalidZip("Imported content exceeds 256 MiB")
                    }
                    let isDat = z.name.lowercased().hasSuffix(".dat")
                    rawEntries.append((z.data, "\(url.path) › \(z.name)", isDat))
                }
            } else {
                totalBytes += bytes.count
                guard totalBytes <= maxTotalBytes else {
                    throw TrophySyncError.invalidDat("Imported content exceeds 256 MiB")
                }
                rawEntries.append((bytes, url.path, ext == "dat"))
            }
        }

        for url in urls {
            do {
                try walk(url, depth: 0)
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        var catalogs: [String: LocalCatalogRecord] = [:]
        for item in rawEntries where !item.isDat {
            do {
                let parsed = try UCPFormat.parse(item.data)
                let key = "\(parsed.npwr):\(parsed.hash)"
                catalogs[key] = LocalCatalogRecord(catalog: parsed, sourceDisplayPath: item.source)
            } catch {
                errors.append("\(item.source): \(error.localizedDescription)")
            }
        }

        var records: [LocalDatRecord] = []
        var seenHashes = Set<String>()
        for item in rawEntries where item.isDat {
            do {
                let parsed = try T2PDFormat.parse(item.data)
                if seenHashes.contains(parsed.sha256) {
                    warnings.append("Identical DAT already loaded: \(parsed.npwr) (\(parsed.uid))")
                    continue
                }
                guard records.count < maxRecords else {
                    throw TrophySyncError.invalidDat("Maximum of \(maxRecords) DAT backups reached")
                }
                seenHashes.insert(parsed.sha256)
                records.append(LocalDatRecord(dat: parsed, bytes: item.data, sourceDisplayPath: item.source))
            } catch {
                errors.append("\(item.source): \(error.localizedDescription)")
            }
        }

        if rawEntries.isEmpty && errors.isEmpty {
            warnings.append("No compatible TRPTITLE.DAT or TROPHY.UCP files found.")
        }

        let profiles = buildProfiles(from: records)
        return LocalScanResult(
            records: records,
            catalogs: catalogs,
            profiles: profiles,
            warnings: warnings,
            errors: errors
        )
    }

    public static func buildProfiles(from records: [LocalDatRecord]) -> [LocalUserProfile] {
        var grouped: [String: (uid: String, accountHex: String, accountBase64: String, count: Int)] = [:]
        for r in records {
            let key = "\(r.dat.uid):\(r.dat.accountHex)"
            if var existing = grouped[key] {
                existing.count += 1
                grouped[key] = existing
            } else {
                grouped[key] = (r.dat.uid, r.dat.accountHex, r.dat.accountBase64, 1)
            }
        }
        return grouped.values
            .map { LocalUserProfile(uid: $0.uid, accountHex: $0.accountHex, accountBase64: $0.accountBase64, datCount: $0.count) }
            .sorted { ($0.datCount, $0.uid, $0.accountHex) > ($1.datCount, $1.uid, $1.accountHex) }
    }
}
