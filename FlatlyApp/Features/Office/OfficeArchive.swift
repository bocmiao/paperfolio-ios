import Foundation

enum OfficeWriteError: LocalizedError {
    case noPages, sizeLimit
    var errorDescription: String? {
        switch self {
        case .noPages: "没有可导出的页面。"
        case .sizeLimit: "文件超出这种格式支持的大小，请分批导出。"
        }
    }
}

/// Open Packaging Conventions supports uncompressed ZIP entries. All part paths are internal ASCII.
struct OfficeArchive {
    private var body = Data()
    private var directory = Data()
    private var count = 0
    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var crc = UInt32(index)
        for _ in 0..<8 {
            let lowBitSet = (crc & 1) != 0
            crc >>= 1
            if lowBitSet { crc ^= 0xEDB88320 }
        }
        return crc
    }

    mutating func add(_ path: String, xml: String) throws {
        let content = Data(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" + xml).utf8)
        let name = Data(path.utf8)
        guard let size = UInt32(exactly: content.count), let offset = UInt32(exactly: body.count),
              let nameLength = UInt16(exactly: name.count), count < Int(UInt16.max) else { throw OfficeWriteError.sizeLimit }
        var checksum = UInt32.max
        for byte in content {
            let index = Int(UInt8(truncatingIfNeeded: checksum) ^ byte)
            checksum = (checksum >> 8) ^ Self.crcTable[index]
        }
        let crc = ~checksum
        var header = Data()
        header.word(20); header.word(0); header.word(0)
        header.word(0); header.word(33) // 1980-01-01, valid DOS date
        header.dword(crc); header.dword(size); header.dword(size)
        header.word(nameLength); header.word(0)
        body.dword(0x04034b50); body.append(header); body.append(name); body.append(content)
        directory.dword(0x02014b50); directory.word(20); directory.append(header)
        directory.word(0); directory.word(0); directory.word(0); directory.dword(0)
        directory.dword(offset); directory.append(name)
        count += 1
    }

    mutating func finish() throws -> Data {
        guard let start = UInt32(exactly: body.count), let length = UInt32(exactly: directory.count),
              UInt64(start) + UInt64(length) <= UInt64(UInt32.max) else { throw OfficeWriteError.sizeLimit }
        body.append(directory)
        body.dword(0x06054b50); body.word(0); body.word(0)
        body.word(UInt16(count)); body.word(UInt16(count)); body.dword(length); body.dword(start); body.word(0)
        return body
    }
}

private extension Data {
    mutating func word(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }
    mutating func dword(_ value: UInt32) {
        word(UInt16(truncatingIfNeeded: value))
        word(UInt16(truncatingIfNeeded: value >> 16))
    }
}
