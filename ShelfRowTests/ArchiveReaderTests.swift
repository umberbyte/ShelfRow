import AppKit
import Foundation
import Testing
@testable import ShelfRow

/// The archives are written here byte by byte, stored without compression, so
/// no RAR tool is needed to make them.
struct ArchiveReaderTests {
    @Test func listsAndReadsPagesOfARAR5WithJapaneseNames() throws {
        let archive = try write(RARFixture.rar5([
            ("本/002.jpg", Data("two".utf8)),
            ("本/001.jpg", Data("one".utf8)),
            ("本/メモ.txt", Data("memo".utf8)),
        ]))
        defer { try? FileManager.default.removeItem(at: archive) }

        let pages = ItemFileAccess.listPages(at: archive)
        #expect(pages.map(\.name) == ["本/001.jpg", "本/002.jpg"])

        let first = try #require(pages.first)
        #expect(ItemFileAccess.loadPageData(bookURL: archive, page: first) == Data("one".utf8))
    }

    @Test func readsAnOlderRARNamedInShiftJIS() throws {
        let name = try #require("表紙.jpg".data(using: .shiftJIS))
        let archive = try write(RARFixture.rar4([(name, Data("cover".utf8))]))
        defer { try? FileManager.default.removeItem(at: archive) }

        let pages = ItemFileAccess.listPages(at: archive)
        #expect(pages.map(\.name) == ["表紙.jpg"])

        let first = try #require(pages.first)
        #expect(ItemFileAccess.loadPageData(bookURL: archive, page: first) == Data("cover".utf8))
    }

    @Test func picksACoverOutOfARAR() throws {
        let spread = try jpeg(width: 200, height: 100, color: .red)
        let portrait = try jpeg(width: 100, height: 200, color: .blue)
        let archive = try write(RARFixture.rar5([
            ("b.jpg", portrait),
            ("a.jpg", spread),
        ]))
        defer { try? FileManager.default.removeItem(at: archive) }

        #expect(CoverSelector.preferredCoverData(bookURL: archive) == portrait)
    }

    /// Stored order is not page order, and the answer has to follow the latter.
    @Test func firstMatchFollowsTheOrderAskedForAndStopsEarly() throws {
        let archive = try write(RARFixture.rar5([
            ("3", Data("yes3".utf8)), ("1", Data("no".utf8)),
            ("2", Data("yes2".utf8)), ("4", Data("yes4".utf8)),
        ]))
        defer { try? FileManager.default.removeItem(at: archive) }

        var examined: [String] = []
        let found = ArchiveReader.firstData(in: archive, orderedNames: ["1", "2", "3", "4"]) { data in
            let text = String(decoding: data, as: UTF8.self)
            examined.append(text)
            return text.hasPrefix("yes")
        }
        #expect(found == Data("yes2".utf8))
        #expect(examined == ["yes3", "no", "yes2"])
    }

    @Test func aDamagedArchiveHasNoPages() throws {
        let archive = try write(Data("not an archive at all".utf8))
        defer { try? FileManager.default.removeItem(at: archive) }
        #expect(ItemFileAccess.listPages(at: archive).isEmpty)
    }

    private func write(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).rar")
        try data.write(to: url)
        return url
    }

    private func jpeg(width: Int, height: Int, color: NSColor) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(bitmap.representation(using: .jpeg, properties: [:]))
    }
}

/// What the system supplies — the menu bar, a text field's context menu — comes
/// in the language the app declares.
@MainActor
struct LocalizationTests {
    @Test func theAppDeclaresJapanese() {
        #expect(Bundle.main.localizations.contains("ja"))
        #expect(Bundle.main.developmentLocalization == "ja")
        #expect(Bundle.main.preferredLocalizations.first == "ja")
    }

    /// What right-clicking the search field shows.
    @Test func theTextContextMenuIsJapanese() {
        let titles = NSTextView.defaultMenu?.items.map(\.title) ?? []
        #expect(titles.contains("ペースト"))
        #expect(!titles.contains("Paste"))
    }

    @Test func theMenuBarIsJapanese() async throws {
        var titles: [String] = []
        for _ in 0..<50 {
            titles = NSApp.mainMenu?.items.map(\.title) ?? []
            if titles.count > 3 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(titles.contains("ファイル"))
        #expect(titles.contains("編集"))
        #expect(!titles.contains("Edit"))
    }
}

private enum RARFixture {
    static func rar5(_ files: [(name: String, data: Data)]) -> Data {
        var archive = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00])
        archive += block5(vint(1) + vint(0) + vint(0))
        for file in files {
            let name = Data(file.name.utf8)
            var header = vint(2) + vint(2) + vint(file.data.count)
            header += vint(4) + vint(file.data.count) + vint(0)
            header += little(crc32(file.data), 4)
            header += vint(0) + vint(1) + vint(name.count) + name
            archive += block5(header) + file.data
        }
        return archive + block5(vint(5) + vint(0) + vint(0))
    }

    static func rar4(_ files: [(name: Data, data: Data)]) -> Data {
        var archive = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])
        archive += block4(Data([0x73]) + little(0, 2) + little(13, 2) + Data(count: 6))
        for file in files {
            var header = Data([0x74]) + little(0x8000, 2) + little(UInt32(32 + file.name.count), 2)
            header += little(UInt32(file.data.count), 4) + little(UInt32(file.data.count), 4)
            header += Data([2]) + little(crc32(file.data), 4) + little(0x5000_0000, 4)
            header += Data([20, 0x30]) + little(UInt32(file.name.count), 2) + little(0x20, 4)
            archive += block4(header + file.name) + file.data
        }
        return archive + block4(Data([0x7B]) + little(0x4000, 2) + little(7, 2))
    }

    private static func block5(_ body: Data) -> Data {
        let sized = vint(body.count) + body
        return little(crc32(sized), 4) + sized
    }

    private static func block4(_ header: Data) -> Data {
        little(crc32(header) & 0xFFFF, 2) + header
    }

    private static func vint(_ value: Int) -> Data {
        var value = value
        var bytes = Data()
        repeat {
            let low = UInt8(value & 0x7F)
            value >>= 7
            bytes.append(value > 0 ? low | 0x80 : low)
        } while value > 0
        return bytes
    }

    private static func little(_ value: UInt32, _ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) })
    }

    private static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { value, _ in
                value & 1 == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
            }
        }
    }
}
