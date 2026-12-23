import Foundation
import SwiftData
import Testing
@testable import ShelfRow

@MainActor
struct LibraryListCacheTests {
    private func sample() -> LibraryListCache {
        let read = LibraryItemSnapshot(
            id: UUID(), relativePath: "本棚/表紙.zip", title: "題名🎌", author: "作者", genre: "一般",
            relation: "", keywordA: "甲", keywordB: "乙", memo: "一行目\n二行目", rating: 5, bookType: 2,
            pages: 210, isUnread: false, addedDate: Date(timeIntervalSince1970: 1_700_000_000.125),
            lastReadDate: Date(timeIntervalSince1970: 1_750_000_000)
        )
        let unread = LibraryItemSnapshot(
            id: UUID(), title: "", author: "", genre: "", relation: "", keywordA: "", keywordB: "",
            memo: "", rating: 0, bookType: 0, pages: 0, isUnread: true, addedDate: .distantPast, lastReadDate: nil
        )
        let smart = SmartConditions(keyword: .init(field: "Author", text: "作者", mode: 2))
        return LibraryListCache(items: [read, unread], shelves: [
            LibraryShelfSnapshot(id: UUID(), conditions: nil, itemIDs: [read.id, unread.id]),
            LibraryShelfSnapshot(id: UUID(), conditions: smart, itemIDs: []),
            LibraryShelfSnapshot(id: UUID(), conditions: SmartConditions(), itemIDs: []),
        ])
    }

    @Test func comesBackAsItWasSaved() throws {
        let list = sample()
        #expect(try LibraryListCache.decode(list.encoded(storeIdentity: "a"), storeIdentity: "a") == list)
    }

    @Test func aListFromAnotherLibraryIsNotUsed() {
        let data = sample().encoded(storeIdentity: "old")
        #expect(throws: LibraryListCache.FormatError.otherStore) {
            try LibraryListCache.decode(data, storeIdentity: "new")
        }
    }

    /// Cut off anywhere, it is refused rather than read past its end.
    @Test func aDamagedFileIsRefused() {
        let data = sample().encoded(storeIdentity: "a")
        for length in 0..<data.count {
            #expect(throws: LibraryListCache.FormatError.self) {
                try LibraryListCache.decode(Data(data.prefix(length)), storeIdentity: "a")
            }
        }
    }

    @Test func replacingTheStoreFileChangesItsIdentity() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(LibraryListCache.identity(ofStoreAt: url) == nil)

        try Data("one".utf8).write(to: url)
        let first = LibraryListCache.identity(ofStoreAt: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("changed".utf8))
        try handle.close()
        #expect(LibraryListCache.identity(ofStoreAt: url) == first)

        try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("old"))
        defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("old")) }
        try Data("two".utf8).write(to: url)
        #expect(LibraryListCache.identity(ofStoreAt: url) != first)
    }
}

@MainActor
struct LibraryModelsTests {
    private func library(_ count: Int) throws -> (ModelContainer, [UUID]) {
        let container = try ModelContainer(
            for: Schema(LibraryStore.libraryModels),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let items = (0..<count).map { Item(relativePath: "本/\($0).zip", title: "\($0)") }
        items.forEach { container.mainContext.insert($0) }
        try container.mainContext.save()
        return (container, items.map(\.id))
    }

    /// More than one query's worth, in the order asked for.
    @Test func fetchesManyInOrder() throws {
        let (container, ids) = try library(1_200)
        let wanted = Array(ids.reversed())
        let found = LibraryModels().items(wanted, in: container.mainContext)
        #expect(found.map(\.id) == wanted)
    }

    @Test func aBookThatIsGoneIsNotHandedOut() throws {
        let (container, ids) = try library(2)
        let context = container.mainContext
        let models = LibraryModels()
        let item = try #require(models.item(ids[0], in: context))
        context.delete(item)
        #expect(models.item(ids[0], in: context) == nil)
        try context.save()
        #expect(models.item(ids[0], in: context) == nil)
        #expect(models.item(UUID(), in: context) == nil)
        #expect(models.items(ids, in: context).map(\.id) == [ids[1]])
    }

    @Test func aBookRegisteredAfterBeingLookedForIsFound() throws {
        let (container, _) = try library(0)
        let models = LibraryModels()
        let item = Item(relativePath: "本/新.zip", title: "新")
        #expect(models.item(item.id, in: container.mainContext) == nil)
        container.mainContext.insert(item)
        models.remember(item)
        #expect(models.item(item.id, in: container.mainContext) === item)
    }

    /// Dropping a file that is already registered has to recognise it, though
    /// its model is not in hand.
    @Test func theRegistrationIndexFindsABookByPathAlone() throws {
        let (container, ids) = try library(3)
        let models = LibraryModels()
        let index = LibraryRegistrationIndex()
        #expect(index.isEmpty)
        let snapshots = models.items(ids, in: container.mainContext).map { LibraryItemSnapshot($0) }
        index.replace(paths: LibraryPathTable(snapshots)) { models.item($0, in: container.mainContext) }

        #expect(!index.isEmpty)
        let item = try #require(index.item(atPath: "本/1.zip"))
        #expect(item.id == ids[1])
        #expect(index.item(atPath: "本/9.zip") == nil)

        index.update(item, relativePath: "本/moved.zip")
        #expect(index.item(atPath: "本/1.zip") == nil)
        #expect(index.item(atPath: "本/moved.zip") === item)

        index.remove(ids[2])
        #expect(index.item(atPath: "本/2.zip") == nil)
    }
}
