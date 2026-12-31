// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import Compression

struct ZipDirectoryEntry {
    let name: String
    let compMethod: UInt16
    let crc32: UInt32
    let compSize: UInt64
    let uncompSize: UInt64
    let localOffset: UInt64
    let approxEnd: UInt64
}

enum ZipEngineError: LocalizedError {
    case invalidZip
    case unsupportedCompression(UInt16)
    case decompressionFailed
    case ioFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidZip: return "有効な ZIP ファイルではありません"
        case .unsupportedCompression(let m): return "未対応の圧縮形式です (method: \(m))"
        case .decompressionFailed: return "ZIP データの展開に失敗しました"
        case .ioFailed(let msg): return "ファイル操作エラー: \(msg)"
        }
    }
}

enum ZipEngine {
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]

    static func isIgnoredPath(_ path: String) -> Bool {
        let base = (path as NSString).lastPathComponent
        return path.hasPrefix("__MACOSX/") || path.contains("/__MACOSX/") || base.hasPrefix("._")
    }

    static func isImagePath(_ path: String) -> Bool {
        guard !isIgnoredPath(path) else { return false }
        let ext = (path as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    static func decodeZipFileName(_ bytes: Data, flags: UInt16) -> String {
        let isUTF8 = (flags & 0x0800) != 0
        if isUTF8, let s = String(data: bytes, encoding: .utf8) {
            return s
        }
        if let s = String(data: bytes, encoding: .utf8) {
            return s
        }
        if let sjis = String(data: bytes, encoding: .shiftJIS) {
            return sjis
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - ランダムアクセス目次パーサー（ローカル FileHandle）

    static func parseLocalDirectory(url: URL) throws -> [ZipDirectoryEntry] {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }

        let totalSize = try fh.seekToEnd()
        guard totalSize >= 22 else { throw ZipEngineError.invalidZip }

        let tailLen = min(totalSize, UInt64(65557))
        let tailStart = totalSize - tailLen
        try fh.seek(toOffset: tailStart)
        guard let tailData = try fh.read(upToCount: Int(tailLen)) else {
            throw ZipEngineError.invalidZip
        }

        let (count, cdSize, cdOffset) = try parseEOCD(tailData: tailData)
        let cdData: Data
        if cdOffset >= tailStart && (cdOffset + cdSize) <= totalSize {
            let relStart = Int(cdOffset - tailStart)
            cdData = tailData.subdata(in: relStart..<(relStart + Int(cdSize)))
        } else {
            try fh.seek(toOffset: cdOffset)
            guard let readCd = try fh.read(upToCount: Int(cdSize)) else {
                throw ZipEngineError.invalidZip
            }
            cdData = readCd
        }

        return parseCentralDirectory(cdData: cdData, count: count)
    }

    static func parseEOCD(tailData: Data) throws -> (count: Int, cdSize: UInt64, cdOffset: UInt64) {
        let bytes = [UInt8](tailData)
        guard bytes.count >= 22 else { throw ZipEngineError.invalidZip }

        var eocdPos = -1
        for i in stride(from: bytes.count - 22, through: 0, by: -1) {
            if bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
                eocdPos = i
                break
            }
        }
        guard eocdPos >= 0 else { throw ZipEngineError.invalidZip }

        let count = Int(readU16(bytes, eocdPos + 10))
        let cdSize = UInt64(readU32(bytes, eocdPos + 12))
        let cdOffset = UInt64(readU32(bytes, eocdPos + 16))
        return (count, cdSize, cdOffset)
    }

    static func parseCentralDirectory(cdData: Data, count: Int) -> [ZipDirectoryEntry] {
        let bytes = [UInt8](cdData)
        var entries: [ZipDirectoryEntry] = []
        var pos = 0

        for _ in 0..<count {
            if pos + 46 > bytes.count { break }
            if readU32(bytes, pos) != 0x02014B50 { break }

            let flags = readU16(bytes, pos + 8)
            let compMethod = readU16(bytes, pos + 10)
            let crc = readU32(bytes, pos + 16)
            let compSize = UInt64(readU32(bytes, pos + 20))
            let uncompSize = UInt64(readU32(bytes, pos + 24))
            let nameLen = Int(readU16(bytes, pos + 28))
            let extraLen = Int(readU16(bytes, pos + 30))
            let commentLen = Int(readU16(bytes, pos + 32))
            let localOffset = UInt64(readU32(bytes, pos + 42))

            guard pos + 46 + nameLen <= bytes.count else { break }
            let nameData = Data(bytes[(pos + 46)..<(pos + 46 + nameLen)])
            let name = decodeZipFileName(nameData, flags: flags)
            pos += 46 + nameLen + extraLen + commentLen

            if name.hasSuffix("/") { continue }
            let approxEnd = localOffset + 30 + UInt64(nameLen) + 512 + compSize
            entries.append(ZipDirectoryEntry(
                name: name,
                compMethod: compMethod,
                crc32: crc,
                compSize: compSize,
                uncompSize: uncompSize,
                localOffset: localOffset,
                approxEnd: approxEnd
            ))
        }
        return entries
    }

    // MARK: - エントリ展開（FileHandle / メモリチャンク）

    static func extractLocalEntry(url: URL, entry: ZipDirectoryEntry) throws -> Data {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }

        try fh.seek(toOffset: entry.localOffset)
        guard let lfh = try fh.read(upToCount: 30), lfh.count == 30 else {
            throw ZipEngineError.invalidZip
        }
        let lBytes = [UInt8](lfh)
        let lNameLen = UInt64(readU16(lBytes, 26))
        let lExtraLen = UInt64(readU16(lBytes, 28))
        let dataStart = entry.localOffset + 30 + lNameLen + lExtraLen

        try fh.seek(toOffset: dataStart)
        let rawData = try fh.read(upToCount: Int(entry.compSize)) ?? Data()
        return try decompressPayload(rawData, method: entry.compMethod, expectedSize: Int(entry.uncompSize))
    }

    static func extractEntryFromChunk(chunk: Data, chunkBaseOffset: UInt64, entry: ZipDirectoryEntry) throws -> Data {
        let rel = Int(entry.localOffset - chunkBaseOffset)
        guard rel >= 0, rel + 30 <= chunk.count else { throw ZipEngineError.invalidZip }

        let lNameLen = Int(readU16(chunk, rel + 26))
        let lExtraLen = Int(readU16(chunk, rel + 28))
        let dataStart = rel + 30 + lNameLen + lExtraLen
        let dataEnd = dataStart + Int(entry.compSize)
        guard dataEnd <= chunk.count else { throw ZipEngineError.invalidZip }

        let rawData = chunk.subdata(in: dataStart..<dataEnd)
        return try decompressPayload(rawData, method: entry.compMethod, expectedSize: Int(entry.uncompSize))
    }

    static func parseInMemoryZip(data: Data) throws -> [ZipDirectoryEntry] {
        guard data.count >= 22 else { throw ZipEngineError.invalidZip }
        let tailLen = min(data.count, 65557)
        let tailStart = data.count - tailLen
        let tailData = data.subdata(in: tailStart..<data.count)
        let (count, cdSize, cdOffset) = try parseEOCD(tailData: tailData)
        guard Int(cdOffset + cdSize) <= data.count else { throw ZipEngineError.invalidZip }
        let cdData = data.subdata(in: Int(cdOffset)..<Int(cdOffset + cdSize))
        return parseCentralDirectory(cdData: cdData, count: count)
    }

    static func decompressPayload(_ raw: Data, method: UInt16, expectedSize: Int) throws -> Data {
        if method == 0 {
            return raw
        }
        guard method == 8 else {
            throw ZipEngineError.unsupportedCompression(method)
        }
        if raw.isEmpty { return Data() }

        var dstCapacity = max(expectedSize + 64, raw.count * 4, 4096)
        // raw deflate は COMPRESSION_ZLIB を使用
        for _ in 0..<4 {
            let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCapacity)
            defer { dstBuffer.deallocate() }

            let decodedSize = raw.withUnsafeBytes { srcPtr -> Int in
                guard let base = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBuffer,
                    dstCapacity,
                    base,
                    raw.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }

            if decodedSize > 0 && decodedSize < dstCapacity {
                return Data(bytes: dstBuffer, count: decodedSize)
            }
            if decodedSize == expectedSize && expectedSize > 0 {
                return Data(bytes: dstBuffer, count: decodedSize)
            }
            dstCapacity *= 2
        }
        throw ZipEngineError.decompressionFailed
    }

    // MARK: - ディスク直書き 無圧縮（STORE）ZIP 生成（数GBでもRAM数MB）

    static func writeStoreZipToDisk(outputURL: URL, entries: [(name: String, fileURL: URL)]) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }
        fm.createFile(atPath: outputURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: outputURL)
        defer { try? outHandle.close() }

        struct CDRecord {
            let nameData: Data
            let crc: UInt32
            let size: UInt32
            let offset: UInt32
        }

        var records: [CDRecord] = []
        var currentOffset: UInt64 = 0
        let chunkSize = 1024 * 1024 // 1MB ストリームコピー

        for item in entries {
            let nameData = Data(item.name.utf8)
            let attrs = try fm.attributesOfItem(atPath: item.fileURL.path)
            let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            let crc = try streamingCRC32(fileURL: item.fileURL, chunkSize: chunkSize)

            var lfh = Data(capacity: 30 + nameData.count)
            appendU32(&lfh, 0x04034B50)
            appendU16(&lfh, 20)
            appendU16(&lfh, 0x0800) // UTF-8
            appendU16(&lfh, 0)      // STORE
            appendU16(&lfh, 0)
            appendU16(&lfh, 0)
            appendU32(&lfh, crc)
            appendU32(&lfh, UInt32(fileSize))
            appendU32(&lfh, UInt32(fileSize))
            appendU16(&lfh, UInt16(nameData.count))
            appendU16(&lfh, 0)
            lfh.append(nameData)
            try outHandle.write(contentsOf: lfh)

            let inHandle = try FileHandle(forReadingFrom: item.fileURL)
            while let chunk = try inHandle.read(upToCount: chunkSize), !chunk.isEmpty {
                try outHandle.write(contentsOf: chunk)
            }
            try? inHandle.close()

            records.append(CDRecord(
                nameData: nameData,
                crc: crc,
                size: UInt32(fileSize),
                offset: UInt32(currentOffset)
            ))
            currentOffset += UInt64(lfh.count) + fileSize
        }

        let cdStart = currentOffset
        var cdSize: UInt64 = 0
        for rec in records {
            var cdh = Data(capacity: 46 + rec.nameData.count)
            appendU32(&cdh, 0x02014B50)
            appendU16(&cdh, 20)
            appendU16(&cdh, 20)
            appendU16(&cdh, 0x0800)
            appendU16(&cdh, 0)
            appendU16(&cdh, 0)
            appendU16(&cdh, 0)
            appendU32(&cdh, rec.crc)
            appendU32(&cdh, rec.size)
            appendU32(&cdh, rec.size)
            appendU16(&cdh, UInt16(rec.nameData.count))
            appendU16(&cdh, 0)
            appendU16(&cdh, 0)
            appendU16(&cdh, 0)
            appendU16(&cdh, 0)
            appendU32(&cdh, 0)
            appendU32(&cdh, rec.offset)
            cdh.append(rec.nameData)
            try outHandle.write(contentsOf: cdh)
            cdSize += UInt64(cdh.count)
        }

        var eocd = Data(capacity: 22)
        appendU32(&eocd, 0x06054B50)
        appendU16(&eocd, 0)
        appendU16(&eocd, 0)
        appendU16(&eocd, UInt16(records.count))
        appendU16(&eocd, UInt16(records.count))
        appendU32(&eocd, UInt32(cdSize))
        appendU32(&eocd, UInt32(cdStart))
        appendU16(&eocd, 0)
        try outHandle.write(contentsOf: eocd)
    }

    static func writeStoreZipFromDataEntries(outputURL: URL, entries: [(name: String, data: Data)]) throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("rezip_pack_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var pairs: [(String, URL)] = []
        for (idx, item) in entries.enumerated() {
            let p = tmpDir.appendingPathComponent("e_\(idx).bin")
            try item.data.write(to: p)
            pairs.append((item.name, p))
        }
        try writeStoreZipToDisk(outputURL: outputURL, entries: pairs)
    }

    // MARK: - CRC-32 & バイナリヘルパー

    private static let crcTable: [UInt32] = {
        (0..<256).map { n -> UInt32 in
            var c = UInt32(n)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    static func streamingCRC32(fileURL: URL, chunkSize: Int = 1024 * 1024) throws -> UInt32 {
        let fh = try FileHandle(forReadingFrom: fileURL)
        defer { try? fh.close() }
        var crc: UInt32 = 0xFFFFFFFF
        while let chunk = try fh.read(upToCount: chunkSize), !chunk.isEmpty {
            for b in chunk {
                crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func readU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readU16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset]) | (UInt16(data[data.startIndex + offset + 1]) << 8)
    }

    private static func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func appendU16(_ data: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendU32(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
