import Compression
import Foundation

public struct ZipExtractedEntry: Equatable, Sendable {
    public let name: String
    public let data: Data
}

public enum ZipReader {
    public static let maxZipBytes = 512 * 1024 * 1024
    public static let maxTotalExtractedBytes = 256 * 1024 * 1024

    private static let crc32Table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xedb8_8320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xffff_ffff
        for byte in data {
            c = crc32Table[Int((c ^ UInt32(byte)) & 0xff)] ^ (c >> 8)
        }
        return c ^ 0xffff_ffff
    }

    public static func extractTrophyEntries(from buf: Data) throws -> [ZipExtractedEntry] {
        guard buf.count <= maxZipBytes else {
            throw TrophySyncError.invalidZip("ZIP archive exceeds 512 MiB limit")
        }
        guard buf.count >= 22 else {
            throw TrophySyncError.invalidZip("Incomplete or invalid ZIP archive")
        }

        let minOffset = max(0, buf.count - 65557)
        var eocdOffset: Int?
        var p = buf.count - 22
        while p >= minOffset {
            if try BinaryIO.readUInt32LE(buf, at: p) == 0x0605_4b50 {
                let commentLen = Int(try BinaryIO.readUInt16LE(buf, at: p + 20))
                if p + 22 + commentLen == buf.count {
                    eocdOffset = p
                    break
                }
            }
            if p == 0 { break }
            p -= 1
        }
        guard let e = eocdOffset else {
            throw TrophySyncError.invalidZip("Incomplete or unsupported ZIP archive")
        }
        guard try BinaryIO.readUInt16LE(buf, at: e + 4) == 0,
              try BinaryIO.readUInt16LE(buf, at: e + 6) == 0 else {
            throw TrophySyncError.invalidZip("Multi-disk ZIP archives are not supported")
        }

        let count = Int(try BinaryIO.readUInt16LE(buf, at: e + 10))
        let cdSize = Int(try BinaryIO.readUInt32LE(buf, at: e + 12))
        let cdOffset = Int(try BinaryIO.readUInt32LE(buf, at: e + 16))
        guard count <= 8192, cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= e else {
            throw TrophySyncError.invalidZip("Invalid ZIP directory or unsupported ZIP64")
        }

        var cursor = cdOffset
        var totalExtracted = 0
        var out: [ZipExtractedEntry] = []

        for _ in 0..<count {
            guard cursor + 46 <= cdOffset + cdSize,
                  try BinaryIO.readUInt32LE(buf, at: cursor) == 0x0201_4b50 else {
                throw TrophySyncError.invalidZip("Invalid ZIP central directory entry")
            }
            let flag = try BinaryIO.readUInt16LE(buf, at: cursor + 8)
            let method = try BinaryIO.readUInt16LE(buf, at: cursor + 10)
            let expectedCRC = try BinaryIO.readUInt32LE(buf, at: cursor + 16)
            let compressedSize = Int(try BinaryIO.readUInt32LE(buf, at: cursor + 20))
            let rawSize = Int(try BinaryIO.readUInt32LE(buf, at: cursor + 24))
            let nameLen = Int(try BinaryIO.readUInt16LE(buf, at: cursor + 28))
            let extraLen = Int(try BinaryIO.readUInt16LE(buf, at: cursor + 30))
            let commentLen = Int(try BinaryIO.readUInt16LE(buf, at: cursor + 32))
            let localOffset = Int(try BinaryIO.readUInt32LE(buf, at: cursor + 42))

            guard cursor + 46 + nameLen + extraLen + commentLen <= cdOffset + cdSize else {
                throw TrophySyncError.invalidZip("ZIP entry metadata exceeds directory bounds")
            }
            let nameData = buf.subdata(in: (cursor + 46)..<(cursor + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? ""
            cursor += 46 + nameLen + extraLen + commentLen

            let lowerName = name.lowercased()
            let isDat = lowerName == "trptitle.dat" || lowerName.hasSuffix("/trptitle.dat")
            let isUcp = lowerName == "trophy.ucp" || lowerName.hasSuffix("/trophy.ucp")
            guard isDat || isUcp else { continue }

            guard (flag & 1) == 0 else {
                throw TrophySyncError.invalidZip("Encrypted ZIP archives are not supported")
            }
            let limit = isDat ? T2PDFormat.maxDatBytes : UCPFormat.maxUcpBytes
            guard rawSize > 0, rawSize <= limit else {
                throw TrophySyncError.invalidZip("ZIP entry \(name) exceeds size limit")
            }
            totalExtracted += rawSize
            guard totalExtracted <= maxTotalExtractedBytes else {
                throw TrophySyncError.invalidZip("Extracted trophy files exceed 256 MiB limit")
            }

            guard localOffset + 30 <= cdOffset,
                  try BinaryIO.readUInt32LE(buf, at: localOffset) == 0x0403_4b50 else {
                throw TrophySyncError.invalidZip("Invalid local ZIP header for \(name)")
            }
            let localNameLen = Int(try BinaryIO.readUInt16LE(buf, at: localOffset + 26))
            let localExtraLen = Int(try BinaryIO.readUInt16LE(buf, at: localOffset + 28))
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compressedSize <= cdOffset else {
                throw TrophySyncError.invalidZip("ZIP payload exceeds bounds for \(name)")
            }

            let compressedSlice = buf.subdata(in: dataStart..<(dataStart + compressedSize))
            let decoded: Data
            switch method {
            case 0:
                decoded = compressedSlice
            case 8:
                decoded = try inflateRawDeflate(compressedSlice, expectedLength: rawSize)
            default:
                throw TrophySyncError.invalidZip("Unsupported ZIP compression method \(method)")
            }

            guard decoded.count == rawSize, crc32(decoded) == expectedCRC else {
                throw TrophySyncError.invalidZip("ZIP CRC-32 mismatch for \(name)")
            }
            out.append(ZipExtractedEntry(name: name, data: decoded))
        }

        return out
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedLength: Int) throws -> Data {
        guard expectedLength > 0 else { return Data() }
        var dst = Data(count: expectedLength)
        let decodedCount = dst.withUnsafeMutableBytes { dstBuf in
            compressed.withUnsafeBytes { srcBuf in
                guard let dstPtr = dstBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let srcPtr = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_decode_buffer(
                    dstPtr,
                    expectedLength,
                    srcPtr,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == expectedLength else {
            throw TrophySyncError.invalidZip("Deflate decompression failed or size mismatch")
        }
        return dst
    }
}
