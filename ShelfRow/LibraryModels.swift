import Foundation
import OSLog
import SwiftData

/// The books' model objects, fetched as they are needed.
///
/// The list draws from value copies, so the objects behind them matter only for
/// the book being inspected, opened or edited. Having all twenty thousand in
/// hand meant fetching them on the actor that draws the window, at launch and
/// again whenever a sync brought changes.
///
/// A class, and not observed, because it is consulted while drawing: filling it
/// is not a change to what is shown.
@MainActor
final class LibraryModels {
    private static let logger = Logger(subsystem: "com.eureka.ShelfRow", category: "LibraryModels")
    /// SQLite's limit on the values one query may name is about a thousand.
    private static let batchSize = 500

    private var known: [UUID: Item] = [:]
    /// Asked for and not in the store: a list a moment out of date can name a
    /// book another device deleted. Remembered so drawing does not ask again.
    private var absent: Set<UUID> = []

    /// One book. When it has to be fetched, its neighbours come with it: the
    /// query costs the same, and the next one asked for is usually beside it.
    func item(
        _ id: UUID,
        in context: ModelContext,
        alongside neighbours: @autoclosure () -> [UUID] = []
    ) -> Item? {
        if let item = usable(id) { return item }
        guard !absent.contains(id) else { return nil }
        fetch([id] + neighbours(), in: context)
        return usable(id)
    }

    /// Several, in the order asked for, leaving out any that are gone.
    func items(_ ids: [UUID], in context: ModelContext) -> [Item] {
        fetch(ids, in: context)
        return ids.compactMap(usable)
    }

    func remember(_ item: Item) {
        absent.remove(item.id)
        known[item.id] = item
    }

    func forget(_ ids: some Sequence<UUID>) {
        for id in ids { known[id] = nil }
    }

    /// Lets go of books the library no longer has, after it has been read.
    func keepOnly(_ isInLibrary: (UUID) -> Bool) {
        known = known.filter { isInLibrary($0.key) }
        absent.removeAll()
    }

    private func usable(_ id: UUID) -> Item? {
        guard let item = known[id] else { return nil }
        // Reading any other property of a deleted model traps.
        guard item.modelContext != nil, !item.isDeleted else {
            known[id] = nil
            return nil
        }
        return item
    }

    private func fetch(_ ids: [UUID], in context: ModelContext) {
        let missing = Array(Set(ids.filter { known[$0] == nil && !absent.contains($0) }))
        for start in stride(from: 0, to: missing.count, by: Self.batchSize) {
            let batch = Array(missing[start..<min(start + Self.batchSize, missing.count)])
            do {
                let found = try context.fetch(FetchDescriptor<Item>(predicate: #Predicate { batch.contains($0.id) }))
                for item in found { known[item.id] = item }
                absent.formUnion(batch.filter { known[$0] == nil })
            } catch {
                Self.logger.error("Could not fetch books: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
