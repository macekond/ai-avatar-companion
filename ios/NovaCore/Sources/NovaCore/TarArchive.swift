import Foundation

public enum TarError: Error, Equatable {
    case truncated
    case badChecksum
}

public struct TarEntry: Equatable {
    public let path: String
    public let data: Data
    public let isDirectory: Bool

    public init(path: String, data: Data, isDirectory: Bool) {
        self.path = path
        self.data = data
        self.isDirectory = isDirectory
    }
}

/// Reads a ustar archive (the format `tar` writes, including the payload of
/// a `.tar.gz` after gunzip). Rejects a bad header checksum. Paths are
/// returned as stored; callers must still refuse `..` before writing them.
public func readUstarEntries(_ data: Data) throws -> [TarEntry] {
    var entries: [TarEntry] = []
    var offset = 0
    var zeroBlocks = 0
    while offset + 512 <= data.count {
        let headerStart = data.startIndex + offset
        let header = data[headerStart..<(headerStart + 512)]
        if header.allSatisfy({ $0 == 0 }) {
            zeroBlocks += 1
            offset += 512
            if zeroBlocks >= 2 { break }
            continue
        }
        zeroBlocks = 0
        let stored = octal(header, 148, 8)
        var sum = 0
        for index in 0..<512 {
            let byte = header[header.startIndex + index]
            sum += Int(index >= 148 && index < 156 ? 0x20 : byte)
        }
        guard sum == stored else { throw TarError.badChecksum }

        let name = cString(header, 0, 100)
        let prefix = cString(header, 345, 155)
        let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
        let size = octal(header, 124, 12)
        let type = header[header.startIndex + 156]
        let isDirectory = type == UInt8(ascii: "5") || path.hasSuffix("/")

        offset += 512
        guard offset + size <= data.count else { throw TarError.truncated }
        let payloadStart = data.startIndex + offset
        let payload = Data(data[payloadStart..<(payloadStart + size)])
        offset += ((size + 511) / 512) * 512
        entries.append(TarEntry(path: path, data: isDirectory ? Data() : payload, isDirectory: isDirectory))
    }
    return entries
}

private func octal(_ header: Data.SubSequence, _ start: Int, _ length: Int) -> Int {
    let slice = header[header.startIndex + start..<header.startIndex + start + length]
    let text = String(decoding: slice.prefix { $0 != 0 && $0 != 0x20 }, as: UTF8.self)
    return Int(text, radix: 8) ?? 0
}

private func cString(_ header: Data.SubSequence, _ start: Int, _ length: Int) -> String {
    let slice = header[header.startIndex + start..<header.startIndex + start + length]
    let bytes = slice.prefix { $0 != 0 }
    return String(decoding: bytes, as: UTF8.self)
}
