import XCTest
@testable import NovaCore

final class TarArchiveTests: XCTestCase {
    func test_readsFileAndDirectory() throws {
        let archive = ustar([
            (path: "dic/", data: Data(), directory: true),
            (path: "dic/sys.dic", data: Data("dict".utf8), directory: false),
        ])
        let entries = try readUstarEntries(archive)
        XCTAssertEqual(entries.map(\.path), ["dic/", "dic/sys.dic"])
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertEqual(entries[1].data, Data("dict".utf8))
    }

    func test_badChecksum_throws() {
        var archive = ustar([(path: "a.txt", data: Data("x".utf8), directory: false)])
        archive[0] = archive[0] &+ 1
        XCTAssertThrowsError(try readUstarEntries(archive)) { error in
            XCTAssertEqual(error as? TarError, .badChecksum)
        }
    }

    func test_truncatedPayload_throws() {
        let archive = ustar([(path: "a.txt", data: Data("hello".utf8), directory: false)])
        let cut = Data(archive.prefix(512 + 1))
        XCTAssertThrowsError(try readUstarEntries(cut)) { error in
            XCTAssertEqual(error as? TarError, .truncated)
        }
    }
}

private func ustar(_ files: [(path: String, data: Data, directory: Bool)]) -> Data {
    var archive = Data()
    for file in files {
        var header = Data(count: 512)
        writeString(file.path, into: &header, at: 0, length: 100)
        writeOctal(0o644, into: &header, at: 100, length: 8)
        writeOctal(0, into: &header, at: 108, length: 8)
        writeOctal(0, into: &header, at: 116, length: 8)
        writeOctal(file.data.count, into: &header, at: 124, length: 12)
        writeOctal(0, into: &header, at: 136, length: 12)
        for index in 148..<156 { header[index] = 0x20 }
        header[156] = file.directory ? UInt8(ascii: "5") : UInt8(ascii: "0")
        writeString("ustar", into: &header, at: 257, length: 6)
        var sum = 0
        for byte in header { sum += Int(byte) }
        writeOctal(sum, into: &header, at: 148, length: 7)
        header[155] = 0
        archive.append(header)
        archive.append(file.data)
        let padding = (512 - (file.data.count % 512)) % 512
        archive.append(Data(count: padding))
    }
    archive.append(Data(count: 1024))
    return archive
}

private func writeString(_ text: String, into data: inout Data, at start: Int, length: Int) {
    let bytes = Array(text.utf8.prefix(length))
    for (offset, byte) in bytes.enumerated() {
        data[start + offset] = byte
    }
}

private func writeOctal(_ value: Int, into data: inout Data, at start: Int, length: Int) {
    let text = String(value, radix: 8)
    let padded = String(repeating: "0", count: max(0, length - 1 - text.count)) + text
    writeString(padded, into: &data, at: start, length: length - 1)
}
