import Foundation
import Observation
import OSLog
import SwiftData
import SwiftUI

/// Only these panes observe rapidly changing selection; the root and sidebar do not.
struct LibraryPane<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View { content() }
}

@MainActor @Observable
final class LibrarySelectionState {
    @ObservationIgnored var prefetchTask: Task<Void, Never>?
    var itemID: UUID?
    var itemIDs: Set<UUID> = []
    var anchorID: UUID?
    var index: Int?
    var lastScrollIndex: Int?
    var scrollTargetID: UUID?

    /// A book that has just been registered and should be shown once the list
    /// has it. Held rather than acted on immediately: registration finishes
    /// before the projection that would have a row to scroll to.
    @ObservationIgnored private var pendingReveal: UUID?

    /// Makes a newly registered book the selection, the way finishing a drop
    /// does: one book selected, and the anchor moved to it so a shift-click
    /// afterwards ranges from there rather than from wherever the cursor was.
    func selectRegisteredItem(_ itemID: UUID) {
        self.itemID = itemID
        itemIDs = [itemID]
        anchorID = itemID
        pendingReveal = itemID
    }

    /// The book waiting to be shown, once it is among the rows there are.
    ///
    /// Answers once and then forgets, so a list that redraws several times does
    /// not scroll back each time. A book the list does not have yet stays
    /// waiting: the projection is rebuilt asynchronously, and the row usually
    /// arrives a moment after the registration that made it.
    func consumePendingReveal(visibleIDs: Set<UUID>) -> UUID? {
        guard let pendingReveal, visibleIDs.contains(pendingReveal) else { return nil }
        self.pendingReveal = nil
        return pendingReveal
    }
}

/// The library as registration needs to see it: which book stands for which
/// path, and which model that is.
///
/// Registering a drop asks "is this one already here?" once per file. Against a
/// library of twenty thousand that question has to be a dictionary lookup, and
/// the dictionary has to outlive the drop — rebuilding it per file is what made
/// a large drop quadratic.
@MainActor @Observable
final class LibraryRegistrationIndex {
    /// The models, by identifier.
    private(set) var models: [UUID: Item] = [:]
    /// The same models, by the path that identifies them in the library.
    private(set) var itemsByPath: [String: Item] = [:]

    /// Every path in the library, for an index filled without its models. The
    /// few a drop turns out to concern are fetched when it does.
    private var idsByPath: [String: UUID] = [:]
    private var fetchModel: ((UUID) -> Item?)?
    /// What the list draws from, kept beside the models it was taken from.
    private(set) var snapshots: [LibraryItemSnapshot] = []

    private var pathsByID: [UUID: String] = [:]

    init() {}

    /// Takes a freshly projected library wholesale.
    func replace(models: [UUID: Item], snapshots: [LibraryItemSnapshot]) {
        self.models = models
        self.snapshots = snapshots

        idsByPath.removeAll()
        fetchModel = nil
        itemsByPath.removeAll(keepingCapacity: true)
        pathsByID.removeAll(keepingCapacity: true)
        for (id, item) in models {
            let path = item.relativePath
            itemsByPath[path] = item
            pathsByID[id] = path
        }
    }

    /// Takes the library's paths, leaving its models to be fetched one by one.
    func replace(paths: LibraryPathTable, fetchModel: @escaping (UUID) -> Item?) {
        models.removeAll()
        itemsByPath.removeAll()
        snapshots = []
        idsByPath = paths.idsByPath
        pathsByID = paths.pathsByID
        self.fetchModel = fetchModel
    }

    /// Whether anything has been put in yet.
    var isEmpty: Bool { models.isEmpty && idsByPath.isEmpty }

    func item(atPath path: String) -> Item? {
        if let item = itemsByPath[path] { return item }
        guard let id = idsByPath[path], let item = item(withID: id) else { return nil }
        itemsByPath[path] = item
        return item
    }

    func item(withID id: UUID) -> Item? {
        if let item = models[id] { return item }
        guard let item = fetchModel?(id) else { return nil }
        models[id] = item
        return item
    }

    /// Records a book whose path has changed — moved, renamed, or newly
    /// registered. The old key goes with it, or the file that used to be there
    /// would still answer to its name.
    func update(_ item: Item, relativePath: String) {
        if let previous = pathsByID[item.id], previous != relativePath {
            itemsByPath[previous] = nil
            idsByPath[previous] = nil
        }
        models[item.id] = item
        itemsByPath[relativePath] = item
        pathsByID[item.id] = relativePath
    }

    /// Forgets a book the library no longer has.
    func remove(_ itemID: UUID) {
        if let path = pathsByID.removeValue(forKey: itemID) {
            itemsByPath[path] = nil
            idsByPath[path] = nil
        }
        models[itemID] = nil
    }
}

/// The library's paths both ways round, worked out away from the main actor.
nonisolated struct LibraryPathTable: Sendable {
    let idsByPath: [String: UUID]
    let pathsByID: [UUID: String]

    init(_ items: [LibraryItemSnapshot]) {
        idsByPath = Dictionary(items.map { ($0.relativePath, $0.id) }, uniquingKeysWith: { first, _ in first })
        pathsByID = Dictionary(items.map { ($0.id, $0.relativePath) }, uniquingKeysWith: { first, _ in first })
    }
}

/// How the list words its dates.
///
/// Worked out for the rows being drawn. Doing it for every book each time the
/// library was read cost more than anything else done with what had been read.
nonisolated enum LibraryDateText {
    static func text(_ date: Date?) -> String {
        date?.formatted(date: .numeric, time: .omitted) ?? "—"
    }
}

nonisolated struct LibraryItemSnapshot: Sendable, Equatable {
    let id: UUID
    /// Where the file is, within its volume. Not shown; it is what a dropped
    /// file is recognised by.
    let relativePath: String
    let title, author, genre, relation, keywordA, keywordB, memo: String
    let rating, bookType, pages: Int
    let isUnread: Bool
    let addedDate: Date
    let lastReadDate: Date?

    nonisolated var addedDateText: String { LibraryDateText.text(addedDate) }
    nonisolated var lastReadDateText: String { LibraryDateText.text(lastReadDate) }

    @MainActor init(_ item: Item) {
        self.init(
            id: item.id,
            relativePath: item.relativePath,
            title: item.title,
            author: item.author,
            genre: item.genre,
            relation: item.relation,
            keywordA: item.keywordA,
            keywordB: item.keywordB,
            memo: item.memo,
            rating: item.rating,
            bookType: item.bookType,
            pages: item.pages,
            isUnread: item.isUnread,
            addedDate: item.addedDate,
            lastReadDate: item.lastReadDate
        )
    }

    nonisolated init(
        id: UUID,
        relativePath: String = "",
        title: String,
        author: String,
        genre: String,
        relation: String,
        keywordA: String,
        keywordB: String,
        memo: String,
        rating: Int,
        bookType: Int,
        pages: Int,
        isUnread: Bool,
        addedDate: Date,
        lastReadDate: Date?
    ) {
        self.id = id
        self.relativePath = relativePath
        self.title = title
        self.author = author
        self.genre = genre
        self.relation = relation
        self.keywordA = keywordA
        self.keywordB = keywordB
        self.memo = memo
        self.rating = rating
        self.bookType = bookType
        self.pages = pages
        self.isUnread = isUnread
        self.addedDate = addedDate
        self.lastReadDate = lastReadDate
    }

    nonisolated func value(for field: KeywordEquivalenceField) -> String {
        switch field {
        case .author: author
        case .genre: genre
        case .relation: relation
        case .keywordA: keywordA
        case .keywordB: keywordB
        case .memo: memo
        }
    }
}

nonisolated struct LibraryShelfSnapshot: Sendable, Equatable {
    let id: UUID
    let conditions: SmartConditions?
    let itemIDs: Set<UUID>

    /// The same shelf with these books on it.
    ///
    /// Membership is a value copy taken when the library was last read, so
    /// putting a book on a shelf in the store does not change what the list
    /// filters by. Amending the copy is how a drop onto a shelf shows up on
    /// that shelf without waiting for the library to be read again.
    ///
    /// A smart shelf is a question rather than a list, so it is returned
    /// unchanged — nothing is put on one by hand.
    func adding(_ ids: some Sequence<UUID>) -> LibraryShelfSnapshot {
        guard conditions == nil else { return self }
        return LibraryShelfSnapshot(id: id, conditions: conditions, itemIDs: itemIDs.union(ids))
    }

    /// The same shelf without them.
    func removing(_ ids: some Sequence<UUID>) -> LibraryShelfSnapshot {
        guard conditions == nil else { return self }
        return LibraryShelfSnapshot(id: id, conditions: conditions, itemIDs: itemIDs.subtracting(ids))
    }
}

nonisolated struct LibrarySnapshotPayload: Sendable, Equatable {
    let items: [LibraryItemSnapshot]
    let shelves: [LibraryShelfSnapshot]
}

nonisolated struct LibraryListRowSnapshot: Identifiable, Sendable, Equatable {
    let id: UUID
    let title: String
    let author: String
    let genre: String
    let relation: String
    let keywordA: String
    let keywordB: String
    let rating: Int
    let bookType: Int
    let pages: Int
    let isUnread: Bool
    let addedDate: Date
    let lastReadDate: Date?

    nonisolated var addedDateText: String { LibraryDateText.text(addedDate) }
    nonisolated var lastReadDateText: String { LibraryDateText.text(lastReadDate) }

    nonisolated init(_ item: LibraryItemSnapshot) {
        id = item.id
        title = item.title
        author = item.author
        genre = item.genre
        relation = item.relation
        keywordA = item.keywordA
        keywordB = item.keywordB
        rating = item.rating
        bookType = item.bookType
        pages = item.pages
        isUnread = item.isUnread
        addedDate = item.addedDate
        lastReadDate = item.lastReadDate
    }
}

/// Puts edits into the value copies the list is drawn from.
///
/// The list shows copies taken when the library was last read, so changing a
/// book in the store changes nothing on screen. Reading the library back takes
/// seconds, and longer while a sync is running; these replace the few copies
/// that are out of date instead.
nonisolated enum LibraryEditPatch {
    /// Replaces the edited books among the snapshots, by the index kept of them.
    /// A book the index does not have yet is left for the read that will add it.
    static func apply(
        _ edits: [LibraryItemSnapshot],
        to snapshots: inout [LibraryItemSnapshot],
        indices: [UUID: Int]
    ) {
        for edit in edits {
            guard let index = indices[edit.id],
                  snapshots.indices.contains(index),
                  snapshots[index].id == edit.id else { continue }
            snapshots[index] = edit
        }
    }

    /// Replaces the rows on screen that show an edited book.
    static func apply(_ edits: [LibraryItemSnapshot], to rows: inout [LibraryListRowSnapshot]) {
        let byID = Dictionary(edits.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for index in rows.indices {
            guard let edit = byID[rows[index].id] else { continue }
            rows[index] = LibraryListRowSnapshot(edit)
        }
    }
}

nonisolated enum LibraryListSnapshot {
    static func rows(
        orderedIDs: [UUID],
        snapshots: [LibraryItemSnapshot]
    ) -> [LibraryListRowSnapshot] {
        var byID: [UUID: LibraryItemSnapshot] = [:]
        byID.reserveCapacity(snapshots.count)
        for snapshot in snapshots {
            byID[snapshot.id] = snapshot
        }
        return orderedIDs.compactMap { id in
            byID[id].map(LibraryListRowSnapshot.init)
        }
    }
}

/// What the view looks books up by after a read, built off the main actor.
nonisolated struct LibrarySnapshotTables: Sendable {
    let indices: [UUID: Int]
    let paths: LibraryPathTable

    @concurrent
    static func make(from items: [LibraryItemSnapshot]) async -> LibrarySnapshotTables {
        LibrarySnapshotTables(
            indices: Dictionary(
                items.enumerated().map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            ),
            paths: LibraryPathTable(items)
        )
    }
}

/// Reads the CloudKit-backed store on its own actor executor. A remote import can
/// fault thousands of fields at once; doing that through ContentView's main
/// context makes pointer movement and scrolling wait behind SQLite.
actor LibrarySnapshotReader {
    private let modelContext: ModelContext

    init(modelContainer: ModelContainer) {
        self.modelContext = ModelContext(modelContainer)
    }

    func read() async throws -> LibrarySnapshotPayload {
        let models = try modelContext.fetch(FetchDescriptor<Item>())
        var items: [LibraryItemSnapshot] = []
        items.reserveCapacity(models.count)
        for (index, item) in models.enumerated() {
            try Task.checkCancellation()
            items.append(
                LibraryItemSnapshot(
                    id: item.id,
                    relativePath: item.relativePath,
                    title: item.title,
                    author: item.author,
                    genre: item.genre,
                    relation: item.relation,
                    keywordA: item.keywordA,
                    keywordB: item.keywordB,
                    memo: item.memo,
                    rating: item.rating,
                    bookType: item.bookType,
                    pages: item.pages,
                    isUnread: item.isUnread,
                    addedDate: item.addedDate,
                    lastReadDate: item.lastReadDate
                )
            )
            if index.isMultiple(of: 256) { await Task.yield() }
        }

        return LibrarySnapshotPayload(items: items, shelves: try readShelves())
    }

    /// The shelves alone.
    ///
    /// Dropping a file onto a shelf changes which books it holds, and nothing
    /// else — re-reading nineteen thousand books to learn that costs seconds.
    /// There are a few dozen shelves.
    func readShelves() throws -> [LibraryShelfSnapshot] {
        let shelfModels = try modelContext.fetch(FetchDescriptor<Shelf>())
        var shelves: [LibraryShelfSnapshot] = []
        shelves.reserveCapacity(shelfModels.count)
        for shelf in shelfModels {
            try Task.checkCancellation()
            shelves.append(
                LibraryShelfSnapshot(
                    id: shelf.id,
                    conditions: shelf.type == 1
                        ? SmartConditionsCodec.decode(shelf.smartConditionsJson)
                        : nil,
                    itemIDs: shelf.type == 1 ? [] : Set((shelf.items ?? []).map(\.id))
                )
            )
        }
        return shelves
    }

    nonisolated func isExecutingOnMainThread() async -> Bool {
        await executionThreadIsMain()
    }

    private func executionThreadIsMain() -> Bool {
        Thread.isMainThread
    }
}

nonisolated enum LibrarySnapshotLoader {
    @concurrent
    nonisolated static func makeReader(modelContainer: ModelContainer) async -> LibrarySnapshotReader {
        await Task.yield()
        return LibrarySnapshotReader(modelContainer: modelContainer)
    }

    nonisolated static func read(modelContainer: ModelContainer) async throws -> LibrarySnapshotPayload {
        let reader = await makeReader(modelContainer: modelContainer)
        try Task.checkCancellation()
        return try await reader.read()
    }

    /// Just the shelves, for when only shelf membership has changed.
    nonisolated static func readShelves(modelContainer: ModelContainer) async throws -> [LibraryShelfSnapshot] {
        let reader = await makeReader(modelContainer: modelContainer)
        try Task.checkCancellation()
        return try await reader.readShelves()
    }
}

/// Why the list is being rebuilt.
nonisolated enum LibraryRefreshReason: Sendable {
    /// The shelf, the search, a filter or the sort order changed. The books are
    /// the same ones; only which of them to show has changed.
    case request
    /// The library itself changed.
    case library
}

/// Whether rebuilding the list has to read the library again.
///
/// The distinction matters most while iCloud is importing. Reading the library
/// takes longer than the gap between the changes arriving, so a rebuild that
/// insists on a fresh read is cancelled and restarted indefinitely — and a
/// person switching shelves in the meantime sees nothing happen at all. A shelf
/// change does not need the read: the books it chooses among are already in
/// hand, and whatever arrived since will come with the next library rebuild.
nonisolated enum LibraryRefreshDecision {
    static func needsSnapshot(
        reason: LibraryRefreshReason,
        snapshotGeneration: UInt64,
        libraryGeneration: UInt64,
        requiresFullSnapshot: Bool
    ) -> Bool {
        // Nothing to project from yet: everyone waits for the first read.
        guard snapshotGeneration != 0 else { return true }
        guard reason == .library else { return false }
        return requiresFullSnapshot || snapshotGeneration != libraryGeneration
    }
}

extension LibraryRefreshDecision {
    /// Whether a save's structural change can be folded into the list instead of
    /// reading the library again.
    ///
    /// Only arrivals can. A book that has gone cannot be asked which book it
    /// was: reading any property of a deleted model — its identifier included —
    /// traps. So a deletion is read back the long way, and it is rare enough to
    /// be worth it.
    static func canFoldStructuralChange(
        hasSnapshot: Bool,
        insertedItemCount: Int,
        removedItemCount: Int
    ) -> Bool {
        hasSnapshot && removedItemCount == 0 && insertedItemCount > 0
    }

    /// Whether to let the input settle before projecting.
    ///
    /// Typing is the only thing that arrives faster than the list can be built,
    /// and the only thing that should wait. Changing shelf is one event, and
    /// waiting on it is felt immediately.
    static func settlesFirst(searchText: String, lastProjectedSearchText: String) -> Bool {
        searchText != lastProjectedSearchText
    }
}

nonisolated enum LibraryRefreshPolicy {
    static let maximumPatchedItems = 128

    static func requiresFullSnapshot(
        hasStructuralChange: Bool,
        updatedItemCount: Int,
        relevantChangeCount: Int
    ) -> Bool {
        hasStructuralChange
            || updatedItemCount != relevantChangeCount
            || updatedItemCount > maximumPatchedItems
    }
}

struct LibraryProjectionRequest: Sendable {
    let selection: SidebarSelection?
    let search: String
    let equivalenceJSON: String
    let unreadOnly: Bool
    let ratings: Set<Int>
    let types: Set<Int>
    let sortKey: ItemSortKey
    let ascending: Bool
}

struct LibraryProjectionResult: Sendable {
    let ids: [UUID]
    let listRows: [LibraryListRowSnapshot]
    let unreadCount: Int
    let shelfCounts: [UUID: Int]
}

/// No managed objects cross this boundary. Cancellation is checked during scans
/// and sorting, so obsolete search work cannot delay the next query indefinitely.
actor LibraryProjectionWorker {
    static let shared = LibraryProjectionWorker()
    private let logger = Logger(subsystem: "com.eureka.ShelfRow", category: "LibraryPerformance")

    private var cachedGeneration: UInt64?
    private var previousMinute: Int?
    private var cachedUnread = 0
    private var cachedCounts: [UUID: Int] = [:]
    private var sortedItems: [LibraryItemSnapshot] = []
    private var cachedSortKey: ItemSortKey?
    private var normalizedText: [UUID: [String]] = [:]

    /// These copies in the order last sorted, if they are what was sorted.
    ///
    /// What is saved for the next launch, so that its sort finds the work done.
    func sortedItems(forGeneration generation: UInt64) -> [LibraryItemSnapshot]? {
        cachedGeneration == generation ? sortedItems : nil
    }

    func project(
        _ items: [LibraryItemSnapshot],
        shelves: [LibraryShelfSnapshot],
        request: LibraryProjectionRequest,
        generation: UInt64 = 0
    ) throws -> LibraryProjectionResult {
        let start = ContinuousClock.now
        let query = KeywordEquivalenceCodec.normalize(request.search)
        let terms = KeywordEquivalenceCodec.searchTerms(
            for: request.search, rules: KeywordEquivalenceCodec.decode(request.equivalenceJSON)
        ).mapValues { $0.map { KeywordEquivalenceCodec.normalize($0) } }
        let now = Date()
        let cutoffs = Dictionary(uniqueKeysWithValues: shelves.compactMap { shelf -> (UUID, Date)? in
            guard let date = shelf.conditions?.date else { return nil }
            return (shelf.id, Calendar.current.date(byAdding: .day, value: -date.days, to: now) ?? now)
        })
        let minute = Int(now.timeIntervalSince1970 / 60)
        let dataChanged = cachedGeneration != generation
        let statisticsChanged = dataChanged || previousMinute != minute
        if dataChanged {
            normalizedText.removeAll(keepingCapacity: true)
        }
        if dataChanged || cachedSortKey != request.sortKey {
            var sorted = items
            try sorted.sort { a, b in
                try Task.checkCancellation()
                return Self.compare(a, b, key: request.sortKey) == .orderedAscending
            }
            sortedItems = sorted
            cachedSortKey = request.sortKey
        }
        var counts = statisticsChanged ? [:] : cachedCounts
        var unread = statisticsChanged ? 0 : cachedUnread
        var visible: [LibraryListRowSnapshot] = []
        visible.reserveCapacity(items.count)
        let selectedShelf = shelves.first { request.selection == .shelf($0.id) }
        for item in sortedItems {
            try Task.checkCancellation()
            if statisticsChanged {
                if item.isUnread { unread += 1 }
                for shelf in shelves {
                    let matches = shelf.conditions.map {
                        SmartConditionsCodec.matches(item, conditions: $0, cutOff: cutoffs[shelf.id])
                    } ?? shelf.itemIDs.contains(item.id)
                    if matches { counts[shelf.id, default: 0] += 1 }
                }
            }
            let selectedShelfMatches = selectedShelf.map { shelf in
                shelf.conditions.map { SmartConditionsCodec.matches(item, conditions: $0, cutOff: cutoffs[shelf.id]) }
                    ?? shelf.itemIDs.contains(item.id)
            } ?? false
            if case .shelf = request.selection, !selectedShelfMatches { continue }
            if (request.selection == .unreadBooks || request.unreadOnly), !item.isUnread { continue }
            if !request.ratings.isEmpty, !request.ratings.contains(item.rating) { continue }
            if !request.types.isEmpty, !request.types.contains(item.bookType) { continue }
            if !query.isEmpty {
                let fields: [String]
                if let cached = normalizedText[item.id] {
                    fields = cached
                } else {
                    fields = [item.title, item.author, item.genre, item.relation,
                              item.keywordA, item.keywordB, item.memo].map { KeywordEquivalenceCodec.normalize($0) }
                    normalizedText[item.id] = fields
                }
                let textMatches = fields.contains { $0.contains(query) }
                let aliasMatches = !textMatches && terms.contains { field, alternatives in
                    let fieldIndex: Int
                    switch field {
                    case .author: fieldIndex = 1
                    case .genre: fieldIndex = 2
                    case .relation: fieldIndex = 3
                    case .keywordA: fieldIndex = 4
                    case .keywordB: fieldIndex = 5
                    case .memo: fieldIndex = 6
                    }
                    return alternatives.contains { fields[fieldIndex].contains($0) }
                }
                if !textMatches && !aliasMatches { continue }
            }
            visible.append(LibraryListRowSnapshot(item))
        }
        try Task.checkCancellation()
        cachedGeneration = generation
        previousMinute = minute
        cachedUnread = unread
        cachedCounts = counts
        if !request.ascending { visible.reverse() }
        logger.debug("Projected \(items.count) items in \(String(describing: start.duration(to: .now)), privacy: .public)")
        return LibraryProjectionResult(
            ids: visible.map(\.id),
            listRows: visible,
            unreadCount: unread,
            shelfCounts: counts
        )
    }

    nonisolated private static func compare(_ a: LibraryItemSnapshot, _ b: LibraryItemSnapshot,
                                            key: ItemSortKey) -> ComparisonResult {
        func ordered<T: Comparable>(_ x: T, _ y: T) -> ComparisonResult {
            x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        }
        let primary: ComparisonResult
        switch key {
        case .title: primary = a.title.localizedStandardCompare(b.title)
        case .author: primary = a.author.localizedStandardCompare(b.author)
        case .genre: primary = a.genre.localizedStandardCompare(b.genre)
        case .relation: primary = a.relation.localizedStandardCompare(b.relation)
        case .keywordA: primary = a.keywordA.localizedStandardCompare(b.keywordA)
        case .keywordB: primary = a.keywordB.localizedStandardCompare(b.keywordB)
        case .rating: primary = ordered(a.rating, b.rating)
        case .bookType: primary = ordered(a.bookType, b.bookType)
        case .unread: primary = ordered(a.isUnread ? 0 : 1, b.isUnread ? 0 : 1)
        case .addedDate: primary = ordered(a.addedDate, b.addedDate)
        case .lastReadDate: primary = ordered(a.lastReadDate ?? .distantPast, b.lastReadDate ?? .distantPast)
        case .pages: primary = ordered(a.pages, b.pages)
        }
        if primary != .orderedSame { return primary }
        let title = a.title.localizedStandardCompare(b.title)
        return title == .orderedSame ? ordered(a.id.uuidString, b.id.uuidString) : title
    }
}

/// Timings for the path between letting go of a drag and the list settling.
///
/// Kept in the app rather than in a profiler because the costs that matter here
/// only appear against a real library on a real share, on someone else's
/// machine. Written at info level so it survives in the system log without
/// anyone having to be attached when it happens.
nonisolated enum DropPerformanceLog {
    private static let logger = Logger(subsystem: "com.eureka.ShelfRow", category: "DropPerformance")

    /// A stage of the drop itself. Kept at info — a drop is an event, and these
    /// are the numbers anyone asking "why is this slow?" needs first.
    static func stage(_ name: String, took: Duration, since start: Duration) {
        logger.info("""
            \(name, privacy: .public): \(milliseconds(took), privacy: .public)ms \
            (elapsed \(milliseconds(start), privacy: .public)ms)
            """)
    }

    /// Rebuilding the list, which also happens on every shelf change. At debug,
    /// so following a sync does not fill the log of someone who is only using
    /// the app.
    static func rebuild(_ name: String, took: Duration) {
        logger.debug("\(name, privacy: .public): \(milliseconds(took), privacy: .public)ms")
    }

    /// A step of the path between a save and the list showing it. Info level
    /// for as long as that path is under investigation.
    static func note(_ text: String) {
        logger.info("\(text, privacy: .public)")
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }
}
