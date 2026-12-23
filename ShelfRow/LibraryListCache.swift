import Darwin
import Foundation
import OSLog

/// The list as it was last shown, kept in a file so the next launch can show it
/// before the library has been read.
///
/// Reading twenty thousand books out of SwiftData takes seconds. Reading the few
/// values the list draws from a flat file takes a few hundredths of one, and what
/// is in it is nearly always still true. The library is read afterwards, in the
/// background, and whatever changed meanwhile is corrected then: this decides
/// only what is on screen until that is done, and nothing is ever written to the
/// library from it.
nonisolated struct LibraryListCache: Sendable, Equatable {
    var items: [LibraryItemSnapshot]
    var shelves: [LibraryShelfSnapshot]

    private static let logger = Logger(subsystem: "com.eureka.ShelfRow", category: "ListCache")

    // MARK: - File

    static func read(from url: URL, storeIdentity: String) -> LibraryListCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try decode(data, storeIdentity: storeIdentity)
        } catch {
            logger.info("Not using the saved list: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    func write(to url: URL, storeIdentity: String) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try encoded(storeIdentity: storeIdentity).write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            Self.logger.error("Could not save the list: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Which database file a list was taken from.
    ///
    /// Taking iCloud's library, or resetting this device, puts a new file in the
    /// old one's place. A list saved from the old one must not be shown for it.
    static func identity(ofStoreAt url: URL) -> String? {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in path.map { stat($0, &info) } ?? -1 }) == 0 else {
            return nil
        }
        return "\(info.st_dev)-\(info.st_ino)-\(info.st_birthtimespec.tv_sec).\(info.st_birthtimespec.tv_nsec)"
    }

    // MARK: - Format

    enum FormatError: Error, Equatable {
        case notAList
        case otherVersion
        case otherStore
        case truncated
    }

    private static let magic: UInt32 = 0x4C52_4853
    /// Raise when the fields change. An older file is then ignored and replaced.
    private static let version: UInt32 = 1

    func encoded(storeIdentity: String) -> Data {
        var writer = Writer()
        writer.put(Self.magic)
        writer.put(Self.version)
        writer.put(storeIdentity)

        writer.put(UInt32(shelves.count))
        for shelf in shelves {
            writer.put(shelf.id)
            // Empty text stands for a smart shelf with nothing set yet.
            writer.put(shelf.conditions.map { SmartConditionsCodec.encode($0) ?? "" })
            writer.put(UInt32(shelf.itemIDs.count))
            for id in shelf.itemIDs { writer.put(id) }
        }

        writer.put(UInt32(items.count))
        for item in items {
            writer.put(item.id)
            for text in [item.relativePath, item.title, item.author, item.genre, item.relation,
                         item.keywordA, item.keywordB, item.memo] {
                writer.put(text)
            }
            writer.put(Int64(item.rating))
            writer.put(Int64(item.bookType))
            writer.put(Int64(item.pages))
            writer.put(UInt8(item.isUnread ? 1 : 0))
            writer.put(item.addedDate.timeIntervalSinceReferenceDate.bitPattern)
            writer.put((item.lastReadDate?.timeIntervalSinceReferenceDate ?? .nan).bitPattern)
        }
        return writer.data
    }

    static func decode(_ data: Data, storeIdentity: String) throws -> LibraryListCache {
        try data.withUnsafeBytes { bytes in
            var reader = Reader(bytes: bytes)
            guard try reader.integer(UInt32.self) == magic else { throw FormatError.notAList }
            guard try reader.integer(UInt32.self) == version else { throw FormatError.otherVersion }
            guard try reader.string() == storeIdentity else { throw FormatError.otherStore }

            var shelves: [LibraryShelfSnapshot] = []
            for _ in 0..<(try reader.count(minimumSize: 21)) {
                let id = try reader.uuid()
                let conditions = try reader.optionalString().map { SmartConditionsCodec.decode($0) }
                let held = try reader.count(minimumSize: 16)
                var itemIDs = Set<UUID>(minimumCapacity: held)
                for _ in 0..<held { itemIDs.insert(try reader.uuid()) }
                shelves.append(LibraryShelfSnapshot(id: id, conditions: conditions, itemIDs: itemIDs))
            }

            let itemCount = try reader.count(minimumSize: 89)
            var items: [LibraryItemSnapshot] = []
            items.reserveCapacity(itemCount)
            for _ in 0..<itemCount {
                let id = try reader.uuid()
                let relativePath = try reader.string()
                let title = try reader.string()
                let author = try reader.string()
                let genre = try reader.string()
                let relation = try reader.string()
                let keywordA = try reader.string()
                let keywordB = try reader.string()
                let memo = try reader.string()
                let rating = Int(try reader.integer(Int64.self))
                let bookType = Int(try reader.integer(Int64.self))
                let pages = Int(try reader.integer(Int64.self))
                let isUnread = try reader.integer(UInt8.self) != 0
                let added = Double(bitPattern: try reader.integer(UInt64.self))
                let lastRead = Double(bitPattern: try reader.integer(UInt64.self))
                items.append(LibraryItemSnapshot(
                    id: id, relativePath: relativePath, title: title, author: author, genre: genre,
                    relation: relation, keywordA: keywordA, keywordB: keywordB, memo: memo,
                    rating: rating, bookType: bookType, pages: pages, isUnread: isUnread,
                    addedDate: Date(timeIntervalSinceReferenceDate: added),
                    lastReadDate: lastRead.isNaN ? nil : Date(timeIntervalSinceReferenceDate: lastRead)
                ))
            }
            return LibraryListCache(items: items, shelves: shelves)
        }
    }

    private struct Writer {
        var data = Data()

        mutating func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        mutating func put(_ value: UUID) {
            withUnsafeBytes(of: value.uuid) { data.append(contentsOf: $0) }
        }
        mutating func put(_ value: String) {
            put(UInt32(value.utf8.count))
            data.append(contentsOf: value.utf8)
        }
        mutating func put(_ value: String?) {
            put(UInt8(value == nil ? 0 : 1))
            if let value { put(value) }
        }
    }

    /// Every read is checked against the end: a damaged file is one that is not
    /// used, never one that brings the app down at launch.
    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var offset = 0

        mutating func take(_ length: Int) throws -> UnsafeRawBufferPointer {
            guard length >= 0, length <= bytes.count - offset else { throw FormatError.truncated }
            defer { offset += length }
            return UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + length)])
        }
        mutating func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            T(littleEndian: try take(MemoryLayout<T>.size).loadUnaligned(as: T.self))
        }
        mutating func uuid() throws -> UUID {
            UUID(uuid: try take(16).loadUnaligned(as: uuid_t.self))
        }
        mutating func string() throws -> String {
            String(decoding: try take(Int(try integer(UInt32.self))), as: UTF8.self)
        }
        mutating func optionalString() throws -> String? {
            try integer(UInt8.self) == 0 ? nil : try string()
        }
        /// A count that could not fit in what is left is damage, and is caught
        /// before memory is set aside for it.
        mutating func count(minimumSize: Int) throws -> Int {
            let count = Int(try integer(UInt32.self))
            guard count <= (bytes.count - offset) / minimumSize else { throw FormatError.truncated }
            return count
        }
    }
}
