import CryptoKit
import Foundation

public enum TrophySyncError: LocalizedError, Equatable {
    case invalidDat(String)
    case invalidUcp(String)
    case invalidZip(String)
    case invalidPsnBackup(String)
    case mergeRejected(String)
    case exportFailed(String)
    case psnNetwork(PSNErrorCode)

    public var errorDescription: String? {
        switch self {
        case .invalidDat(let msg),
             .invalidUcp(let msg),
             .invalidZip(let msg),
             .invalidPsnBackup(let msg),
             .mergeRejected(let msg),
             .exportFailed(let msg):
            return msg
        case .psnNetwork(let code):
            return code.userMessage
        }
    }
}

public enum PSNErrorCode: String, Equatable, Sendable {
    case invalidHost = "PSN_INVALID_HOST"
    case invalidMethod = "PSN_INVALID_METHOD"
    case invalidNpsso = "PSN_INVALID_NPSSO"
    case authFailed = "PSN_AUTH_FAILED"
    case sessionExpired = "PSN_SESSION_EXPIRED"
    case notConnected = "PSN_NOT_CONNECTED"
    case privacyDenied = "PSN_PRIVATE"
    case notFound = "PSN_NOT_FOUND"
    case rateLimited = "PSN_RATE_LIMIT"
    case timeout = "PSN_TIMEOUT"
    case cancelled = "PSN_CANCELLED"
    case busy = "PSN_BUSY"
    case responseTooLarge = "PSN_RESPONSE_TOO_LARGE"
    case invalidResponse = "PSN_INVALID_RESPONSE"
    case changedDuringDownload = "PSN_CHANGED_DURING_DOWNLOAD"
    case tooManyResults = "PSN_TOO_MANY_RESULTS"
    case requestFailed = "PSN_REQUEST_FAILED"
    case keychainUnavailable = "PSN_SESSION_STORAGE_UNAVAILABLE"
    case keychainSaveFailed = "PSN_SESSION_SAVE_FAILED"
    case keychainLoadFailed = "PSN_SESSION_LOAD_FAILED"

    public var userMessage: String {
        switch self {
        case .invalidHost: return "Blocked request to non-Sony host."
        case .invalidMethod: return "Blocked unsupported HTTP method."
        case .invalidNpsso: return "Paste the 64-character NPSSO value or the JSON returned by Sony."
        case .authFailed: return "Sony authentication failed. Get a fresh NPSSO."
        case .sessionExpired: return "Your Sony session expired. Connect again with a fresh NPSSO."
        case .notConnected: return "Connect to PSN first."
        case .privacyDenied: return "PSN denied access. Check your account privacy settings."
        case .notFound: return "PSN could not find that trophy set."
        case .rateLimited: return "PSN rate limit reached. Try again later."
        case .timeout: return "The Sony request timed out. Try again."
        case .cancelled: return "PSN operation cancelled."
        case .busy: return "Wait for the current PSN operation to finish."
        case .responseTooLarge: return "PSN response exceeded the 4 MiB safety limit."
        case .invalidResponse: return "PSN returned an incomplete or invalid response."
        case .changedDuringDownload: return "The trophy list changed during download. Try again."
        case .tooManyResults: return "PSN returned more pages than supported."
        case .requestFailed: return "Could not complete the PSN request. Check your connection."
        case .keychainUnavailable: return "macOS Keychain storage is unavailable; session kept in memory only."
        case .keychainSaveFailed: return "Could not save the PSN session to macOS Keychain."
        case .keychainLoadFailed: return "Saved Keychain session could not be read. Reconnect with NPSSO."
        }
    }
}

enum BinaryIO {
    static func readUInt16LE(_ data: Data, at offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else {
            throw TrophySyncError.invalidZip("Offset out of bounds (u16le)")
        }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    static func readUInt32LE(_ data: Data, at offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else {
            throw TrophySyncError.invalidZip("Offset out of bounds (u32le)")
        }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    static func readUInt32BE(_ data: Data, at offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else {
            throw TrophySyncError.invalidDat("Offset outside file bounds (u32be)")
        }
        return (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    static func readUInt64BE(_ data: Data, at offset: Int) throws -> UInt64 {
        guard offset >= 0, offset + 8 <= data.count else {
            throw TrophySyncError.invalidDat("Offset outside file bounds (u64be)")
        }
        return (UInt64(data[offset]) << 56)
            | (UInt64(data[offset + 1]) << 48)
            | (UInt64(data[offset + 2]) << 40)
            | (UInt64(data[offset + 3]) << 32)
            | (UInt64(data[offset + 4]) << 24)
            | (UInt64(data[offset + 5]) << 16)
            | (UInt64(data[offset + 6]) << 8)
            | UInt64(data[offset + 7])
    }

    static func readSafeInt64BE(_ data: Data, at offset: Int) throws -> Int {
        let val = try readUInt64BE(data, at: offset)
        guard val <= UInt64(Int.max) else {
            throw TrophySyncError.invalidDat("Integer offset too large")
        }
        return Int(val)
    }

    static func writeUInt32BE(_ value: UInt32, into data: inout Data, at offset: Int) {
        data[offset] = UInt8((value >> 24) & 0xff)
        data[offset + 1] = UInt8((value >> 16) & 0xff)
        data[offset + 2] = UInt8((value >> 8) & 0xff)
        data[offset + 3] = UInt8(value & 0xff)
    }

    static func writeUInt64BE(_ value: UInt64, into data: inout Data, at offset: Int) {
        writeUInt32BE(UInt32((value >> 32) & 0xffff_ffff), into: &data, at: offset)
        writeUInt32BE(UInt32(value & 0xffff_ffff), into: &data, at: offset + 4)
    }

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func sha256Hex(_ data: Data) -> String {
        sha256(data).hexString
    }

    static func sha1(_ data: Data) -> Data {
        Data(Insecure.SHA1.hash(data: data))
    }
}

public extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    init?(hexString: String) {
        let clean = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var bytes = Data(capacity: clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let byte = UInt8(clean[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        self = bytes
    }
}

public enum TrophyIdentifiers {
    public static func isValidNPWR(_ value: String) -> Bool {
        value.range(of: #"^NPWR\d{5}_\d{2}$"#, options: .regularExpression) != nil
    }

    public static func isValidLocalUserID(_ value: String) -> Bool {
        value.range(of: #"^[0-9a-fA-F]{8}$"#, options: .regularExpression) != nil
    }

    public static func accountHex(fromDecimalAccountID accountID: String) throws -> String {
        guard accountID.range(of: #"^\d{1,20}$"#, options: .regularExpression) != nil,
              let number = UInt64(accountID),
              number > 0 else {
            throw TrophySyncError.invalidPsnBackup("Invalid PSN Account ID")
        }
        return String(format: "%016llx", number)
    }

    public static func accountBase64(fromAccountBytes bytes: Data) -> String {
        Data(bytes.reversed()).base64EncodedString()
    }

    public static func parseAccountBytes(_ text: String) throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^[a-fA-F0-9]{16}$"#, options: .regularExpression) != nil,
           let hexData = Data(hexString: trimmed), hexData.count == 8 {
            return hexData
        }
        guard trimmed.range(of: #"^[A-Za-z0-9+/]{11}=$"#, options: .regularExpression) != nil,
              let decoded = Data(base64Encoded: trimmed),
              decoded.count == 8,
              decoded.base64EncodedString() == trimmed else {
            throw TrophySyncError.invalidDat("Account ID must be 16 hex characters or 8-byte Base64")
        }
        return Data(decoded.reversed())
    }
}

public enum TrophyTimestamp {
    /// Microseconds between 0001-01-01T00:00:00Z and 1970-01-01T00:00:00Z.
    public static let unixEpochOffsetMicroseconds: UInt64 = 62_135_596_800_000_000
    /// Minimum valid PSN timestamp: 2006-01-01T00:00:00Z in Unix milliseconds.
    public static let minValidUnixMilliseconds: Int64 = 1_136_073_600_000

    public static func isoString(fromTicks ticks: UInt64) throws -> String? {
        if ticks == 0 { return nil }
        guard ticks >= unixEpochOffsetMicroseconds else {
            throw TrophySyncError.invalidDat("Timestamp predates 1970 epoch")
        }
        let deltaMicros = ticks - unixEpochOffsetMicroseconds
        let ms = Int64(deltaMicros / 1000)
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        return formatISO(date, includeMillis: ms % 1000 != 0)
    }

    public static func ticks(fromISOString iso: String) throws -> UInt64 {
        guard let parsed = parseISO(iso) else {
            throw TrophySyncError.invalidPsnBackup("Invalid UTC trophy timestamp: \(iso)")
        }
        let ms = Int64((parsed.timeIntervalSince1970 * 1000.0).rounded())
        guard ms >= minValidUnixMilliseconds else {
            throw TrophySyncError.invalidPsnBackup("Trophy timestamp predates 2006: \(iso)")
        }
        return unixEpochOffsetMicroseconds + UInt64(ms) * 1000
    }

    public static func normalizeISOString(_ iso: String) throws -> String {
        let ticks = try ticks(fromISOString: iso)
        guard let normalized = try isoString(fromTicks: ticks) else {
            throw TrophySyncError.invalidPsnBackup("Invalid UTC trophy timestamp")
        }
        return normalized
    }

    public static func parseISO(_ iso: String) -> Date? {
        guard iso.range(
            of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?Z$"#,
            options: .regularExpression
        ) != nil else {
            return nil
        }
        let withMillis = ISO8601DateFormatter()
        withMillis.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withMillis.date(from: iso) {
            return d
        }
        let withoutMillis = ISO8601DateFormatter()
        withoutMillis.formatOptions = [.withInternetDateTime]
        return withoutMillis.date(from: iso)
    }

    public static func formatISO(_ date: Date, includeMillis: Bool = true) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        if includeMillis {
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        } else {
            fmt.formatOptions = [.withInternetDateTime]
        }
        return fmt.string(from: date)
    }
}
