import Foundation
import Testing
@testable import ShelfRow

@MainActor
struct LibraryEditPatchTests {
    private func book(_ id: UUID, rating: Int) -> LibraryItemSnapshot {
        LibraryItemSnapshot(
            id: id, title: "本", author: "", genre: "", relation: "",
            keywordA: "", keywordB: "", memo: "", rating: rating, bookType: 0,
            pages: 0, isUnread: false, addedDate: .distantPast, lastReadDate: nil
        )
    }

    @Test func anEditReplacesOnlyItsOwnRow() {
        let ids = [UUID(), UUID(), UUID()]
        var snapshots = ids.map { book($0, rating: 0) }
        var rows = snapshots.reversed().map(LibraryListRowSnapshot.init)
        let edits = [book(ids[1], rating: 4)]

        LibraryEditPatch.apply(edits, to: &snapshots, indices: [ids[0]: 0, ids[1]: 1, ids[2]: 2])
        LibraryEditPatch.apply(edits, to: &rows)

        #expect(snapshots.map(\.rating) == [0, 4, 0])
        #expect(rows.map(\.id) == ids.reversed())
        #expect(rows.map(\.rating) == [0, 4, 0])
    }

    /// A book dropped a moment ago has no index yet, and an index left over from
    /// before a deletion can point at someone else.
    @Test func anEditNeverLandsOnAnotherBook() {
        let ids = [UUID(), UUID()]
        var snapshots = ids.map { book($0, rating: 0) }
        let edits = [book(ids[0], rating: 5), book(UUID(), rating: 5)]

        LibraryEditPatch.apply(edits, to: &snapshots, indices: [ids[0]: 1])
        #expect(snapshots.map(\.rating) == [0, 0])
    }

    /// Sorting by rating has to follow the edit, which means the worker must not
    /// answer from the order it worked out before.
    @Test func aNewRevisionReordersByTheEditedRating() async throws {
        let ids = [UUID(), UUID()]
        var snapshots = [book(ids[0], rating: 1), book(ids[1], rating: 2)]
        let worker = LibraryProjectionWorker()
        let request = LibraryProjectionRequest(
            selection: .allBooks, search: "", equivalenceJSON: "[]", unreadOnly: false,
            ratings: [], types: [], sortKey: .rating, ascending: true
        )

        let before = try await worker.project(snapshots, shelves: [], request: request, generation: 1)
        #expect(before.ids == ids)

        LibraryEditPatch.apply([book(ids[0], rating: 5)], to: &snapshots, indices: [ids[0]: 0, ids[1]: 1])
        let after = try await worker.project(snapshots, shelves: [], request: request, generation: 2)
        #expect(after.ids == ids.reversed())
    }
}
