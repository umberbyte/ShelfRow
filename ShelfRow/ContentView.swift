//
//  ContentView.swift
//  ShelfRow
//
//  Created by Go Sugawara on 2026/09/16.
//

import OSLog
import SwiftUI
import SwiftData
import CoreData
import UniformTypeIdentifiers
import AppKit

nonisolated enum SidebarSelection: Hashable, Sendable {
    case allBooks
    case unreadBooks
    case shelf(UUID)
}

/// Inspector text fields that can receive stamps (スタンプ) input.
enum InspectorField: Hashable {
    case title, author, keywordA, keywordB, memo, genre, relation
}

private struct InspectorDraft: Equatable {
    var title = ""
    var author = ""
    var keywordA = ""
    var keywordB = ""
    var memo = ""
    var genre = ""
    var relation = ""

    init() {}

    init(item: Item) {
        title = item.title
        author = item.author
        keywordA = item.keywordA
        keywordB = item.keywordB
        memo = item.memo
        genre = item.genre
        relation = item.relation
    }

    subscript(field: InspectorField) -> String {
        get {
            switch field {
            case .title: title
            case .author: author
            case .keywordA: keywordA
            case .keywordB: keywordB
            case .memo: memo
            case .genre: genre
            case .relation: relation
            }
        }
        set {
            switch field {
            case .title: title = newValue
            case .author: author = newValue
            case .keywordA: keywordA = newValue
            case .keywordB: keywordB = newValue
            case .memo: memo = newValue
            case .genre: genre = newValue
            case .relation: relation = newValue
            }
        }
    }
}

private struct ActiveColumnResize: Equatable {
    let key: ItemSortKey
    let startingWidth: Double
    var width: Double
}

private struct ThumbnailRepairScanResult: Sendable {
    var itemIDs: [UUID]
    var monochromeCount: Int
    var landscapeCount: Int
    var missingCount: Int

    nonisolated init(itemIDs: [UUID] = [], monochromeCount: Int = 0, landscapeCount: Int = 0, missingCount: Int = 0) {
        self.itemIDs = itemIDs
        self.monochromeCount = monochromeCount
        self.landscapeCount = landscapeCount
        self.missingCount = missingCount
    }

    nonisolated func merged(with other: ThumbnailRepairScanResult) -> ThumbnailRepairScanResult {
        ThumbnailRepairScanResult(
            itemIDs: itemIDs + other.itemIDs,
            monochromeCount: monochromeCount + other.monochromeCount,
            landscapeCount: landscapeCount + other.landscapeCount,
            missingCount: missingCount + other.missingCount
        )
    }
}

private struct SmartShelfEditorPresentation: Identifiable {
    let id: String
    let shelf: Shelf?

    init(shelf: Shelf?) {
        self.shelf = shelf
        self.id = shelf.map { "edit-\($0.id.uuidString)" } ?? "new"
    }
}

nonisolated private struct FileOperationOutcome: Sendable {
    let succeeded: Bool
    let errorDescription: String?

    static let success = FileOperationOutcome(succeeded: true, errorDescription: nil)

    static func failure(_ error: Error) -> FileOperationOutcome {
        FileOperationOutcome(succeeded: false, errorDescription: error.localizedDescription)
    }
}

private struct ShelfDropDelegate: DropDelegate {
    let targetShelfID: UUID
    let targetType: Int
    let draggingShelfID: Binding<UUID?>
    let moveAction: (UUID, UUID, Int) -> Void
    let commitAction: (Int) -> Void
    let fileDropAction: ([NSItemProvider], UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard !hasFileURLs(info) else { return }
        guard let sourceID = draggingShelfID.wrappedValue,
              sourceID != targetShelfID else {
            return
        }
        moveAction(sourceID, targetShelfID, targetType)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: hasFileURLs(info) ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        if hasFileURLs(info) {
            guard targetType == 0 else { return false }
            fileDropAction(info.itemProviders(for: [.fileURL]), targetShelfID)
            draggingShelfID.wrappedValue = nil
            return true
        }

        commitAction(targetType)
        draggingShelfID.wrappedValue = nil
        return true
    }

    private func hasFileURLs(_ info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL])
    }
}

private struct ListColumnDropDelegate: DropDelegate {
    let target: ItemSortKey
    @Binding var draggingColumn: ItemSortKey?
    let moveAction: (ItemSortKey, ItemSortKey) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        draggingColumn != nil
    }

    func dropEntered(info: DropInfo) {
        guard let source = draggingColumn, source != target else { return }
        moveAction(source, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingColumn = nil
        return true
    }

    func dropExited(info: DropInfo) {
        // Keep the source while crossing gaps between adjacent header cells.
    }
}

/// Sort keys for the main content view (右クリック > 並び替え, list headers).
enum ItemSortKey: String, CaseIterable, Identifiable, Hashable, Sendable {
    case unread, bookType, title, rating, author, genre, relation, keywordA, keywordB, addedDate, lastReadDate, pages

    var id: String { rawValue }

    var label: String {
        switch self {
        case .unread:       return "未読"
        case .bookType:     return "種類"
        case .title:        return "タイトル"
        case .rating:       return "レート"
        case .author:       return "作者"
        case .genre:        return "ジャンル"
        case .relation:     return "関連"
        case .keywordA:     return "キーワードA"
        case .keywordB:     return "キーワードB"
        case .addedDate:    return "登録日"
        case .lastReadDate: return "読んだ日"
        case .pages:        return "ページ数"
        }
    }
}

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    private static let logger = Logger(subsystem: ThumbnailCache.appIdentifier, category: "Library")

    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(ThumbnailDistributionCoordinator.self) private var thumbnailDistribution

    // DB Queries
    @Query(sort: \Shelf.title) private var shelves: [Shelf]

    // AppStorage Settings (Customizable metadata labels; empty = classic default)
    @AppStorage("compactDisplay") private var compactDisplay = false
    @AppStorage("typeNameThickBook") private var thickBook = ""
    @AppStorage("typeNameThinBook") private var thinBook = ""
    @AppStorage("typeNamePartBook") private var partBook = ""
    @AppStorage("typeNameImageSet") private var imageSet = ""
    @AppStorage("typeNameText") private var textType = ""
    @AppStorage("typeNameMovie") private var movieType = ""

    @AppStorage("fieldNameAuthor") private var fieldAuthor = ""
    @AppStorage("fieldNameGenre") private var fieldGenre = ""
    @AppStorage("fieldNameRelation") private var fieldRelation = ""
    @AppStorage("fieldNameKeywordA") private var fieldKeywordA = ""
    @AppStorage("fieldNameKeywordB") private var fieldKeywordB = ""
    @AppStorage("customRenameFormat") private var customRenameFormat = "[@author] @title"
    @AppStorage("keywordEquivalenceRulesJson") private var keywordEquivalenceRulesJson = "[]"

    @AppStorage("advancedPasswordLockEnabled") private var lockEnabled = false
    @AppStorage("advancedPasswordValue") private var passwordValue = ""

    // Viewer helper settings (環境設定 > スライドショー / ヘルパー)
    @AppStorage("slideshowHelperPath") private var slideshowHelperName = ""
    @AppStorage("slideshowHelperFullPath") private var slideshowHelperFullPath = ""
    @AppStorage("zipHelperPath") private var zipHelperName = ""
    @AppStorage("zipHelperFullPath") private var zipHelperFullPath = ""
    @AppStorage("helperExtensionsList") private var helperExtensionsList = "mov, avi, mpg\nrar, zip, 7z"
    @AppStorage("helperApplicationsList") private var helperApplicationsList = "\n"

    // UI Selection and view states
    @State private var sidebarSelection: SidebarSelection? = .allBooks
    @State private var selection = LibrarySelectionState()
    private var coverPrefetchTask: Task<Void, Never>? {
        get { selection.prefetchTask }
        nonmutating set { selection.prefetchTask = newValue }
    }
    private var selectedItemID: UUID? {
        get { selection.itemID }
        nonmutating set { selection.itemID = newValue }
    }
    private var selectedItemIDs: Set<UUID> {
        get { selection.itemIDs }
        nonmutating set { selection.itemIDs = newValue }
    }
    private var selectionAnchorItemID: UUID? {
        get { selection.anchorID }
        nonmutating set { selection.anchorID = newValue }
    }
    private var selectedDisplayIndex: Int? {
        get { selection.index }
        nonmutating set { selection.index = newValue }
    }
    private var lastKeyboardScrollIndex: Int? {
        get { selection.lastScrollIndex }
        nonmutating set { selection.lastScrollIndex = newValue }
    }
    private var keyboardScrollTargetID: UUID? {
        get { selection.scrollTargetID }
        nonmutating set { selection.scrollTargetID = newValue }
    }
    @AppStorage("mainViewIsGrid") private var isGridView = false

    // Live Filters (classic toolbar segments)
    @State private var searchText = ""
    @State private var unreadFilterSelection = 0 // 0 = ALL, 1 = Unread Only (O)
    @State private var ratingFilterSelection: Set<Int> = [] // empty = ALL
    @State private var typeFilterSelection: Set<Int> = []   // empty = ALL

    // Sort order (右クリック > 並び替え)
    @AppStorage("mainSortKey") private var sortKey: ItemSortKey = .title
    @AppStorage("mainSortAscending") private var sortAscending = true

    // Visible list columns (ヘッダー右クリックで切替、title列は常に表示)
    @AppStorage("listVisibleColumns") private var listVisibleColumnsRaw = "unread,bookType,rating,author,genre,addedDate"
    @AppStorage("listColumnOrderAppliesGlobally") private var listColumnOrderAppliesGlobally = true
    @AppStorage("listColumnOrderGlobal") private var globalColumnOrderRaw = ""
    @AppStorage("listColumnOrdersByCollection") private var collectionColumnOrdersRaw = "{}"
    @AppStorage("listColumnWidthAppliesGlobally") private var listColumnWidthAppliesGlobally = true
    @AppStorage("listColumnWidthsGlobal") private var globalColumnWidthsRaw = "{}"
    @AppStorage("listColumnWidthsByCollection") private var collectionColumnWidthsRaw = "{}"

    // Cached filtered/sorted items (recomputed only when displayToken changes)
    @State private var displayListRows: [LibraryListRowSnapshot] = []
    @State private var displayListGeneration: UInt64 = 0
    @State private var libraryItemCount = 0
    @State private var projectionTask: Task<Void, Never>?
    /// A library refresh waiting its turn. iCloud delivers an import in a stream
    /// of notifications, and acting on each one separately is what starved the
    /// projection: every refresh cancelled the one before it.
    @State private var libraryRefreshTask: Task<Void, Never>?
    /// One read of the library at a time; see `LibraryReadQueue`.
    @State private var libraryReads = LibraryReadQueue()
    /// What registration asks "is this path already here?" against. Kept with
    /// the projection rather than built per drop: it is the whole library, and
    /// walking it is the kind of pause a person sees in the cursor.
    @State private var registrationIndex = LibraryRegistrationIndex()
    /// Books this app added itself, waiting to be folded into the list. Knowing
    /// which ones they are is what makes a drop cost a few rows rather than a
    /// re-read of the library.
    @State private var pendingInsertedItemIDs: Set<UUID> = []
    /// Books this view has already taken off the screen, waiting for the save
    /// that removes them to come back around. Without this the save would ask
    /// for the library to be read again to learn what the view already did.
    @State private var selfRemovedItemCount = 0
    @State private var pendingDeletion: PendingDeletion?
    /// Shelf membership changed. A few dozen shelves, read on their own.
    @State private var pendingShelfReload = false
    /// The search the list currently shows the results of, so a change that is
    /// not a keystroke can be answered without waiting.
    @State private var lastProjectedSearchText = ""
    @State private var hasLoadedLibrary = false
    @State private var unreadCount = 0
    @State private var shelfCounts: [UUID: Int] = [:]
    @State private var libraryGeneration: UInt64 = 1
    @State private var snapshotGeneration: UInt64 = 0
    @State private var projectionItems: [LibraryItemSnapshot] = []
    @State private var projectionShelves: [LibraryShelfSnapshot] = []
    /// The objects behind the rows, fetched as they are needed.
    @State private var models = LibraryModels()
    /// Counts what this view itself added, deleted or put on a shelf. A read of
    /// the library that such a change overtook does not know of it, and showing
    /// it would undo what is on screen.
    @State private var ownStructureRevision: UInt64 = 0
    @State private var listSaveTask: Task<Void, Never>?
    @State private var projectionIndices: [UUID: Int] = [:]
    @State private var pendingUpdatedItemIDs: Set<UUID> = []
    @State private var requiresFullProjectionSnapshot = true
    /// Counts every change to the copies the list is projected from. The worker
    /// re-sorts when it moves, and a projection that finds it moved while it ran
    /// was made from copies that are no longer current.
    @State private var projectionRevision: UInt64 = 0
    /// Books edited since the running read of the library began. The read may
    /// have passed them already, and its older answer must not replace the edit.
    @State private var editedDuringRead: Set<UUID> = []
    /// Re-sorts and re-counts after an edit. Apart from `projectionTask`, so
    /// that rating a book does not cancel a read of the library.
    @State private var editProjectionTask: Task<Void, Never>?
    @State private var inspectorDraft = InspectorDraft()
    @State private var inspectorDraftItemID: UUID?
    @State private var inspectorDraftIsDirty = false


    // Security simple lock state
    @State private var isLocked = false
    @State private var passwordInput = ""
    @State private var showLockError = false

    // Import progress state
    @State private var isImporting = false
    @State private var totalBooks = 0
    @State private var processedBooks = 0
    @State private var totalPlaylists = 0
    @State private var processedPlaylists = 0
    @State private var importMessage = ""
    @State private var showImportResult = false

    // Sheet triggers
    @State private var showVolumeManager = false
    @State private var smartShelfEditorPresentation: SmartShelfEditorPresentation? = nil
    @State private var showCoverEditor = false
    @State private var showMissingFileAlert = false
    @State private var missingFileDetail = ""
    @State private var openErrorMessage: String? = nil

    // Drag & drop batch registration state
    @State private var dropQueueRemaining = 0
    @State private var isPerformingFileOperation = false
    @State private var draggingShelfID: UUID? = nil
    @State private var draggingListColumn: ItemSortKey?
    @State private var activeColumnResize: ActiveColumnResize?
    @State private var staticShelfOrderIDs: [UUID] = []
    @State private var smartShelfOrderIDs: [UUID] = []
    @State private var editingShelfID: UUID? = nil
    @State private var editingShelfTitle = ""
    @State private var pendingSidebarScrollShelfID: UUID? = nil

    @FocusState private var mainContentHasFocus: Bool
    @FocusState private var focusedShelfTitleID: UUID?
    @FocusState private var focusedInspectorField: InspectorField?

    private var selectedItem: Item? {
        guard let selectedID = selectedItemID else { return nil }
        return shownItem(selectedID, near: selectedDisplayIndex)
    }

    /// How many rows either side come along when a book has to be fetched.
    private static let modelFetchRadius = 40

    /// The book behind a row. Its neighbours are fetched with it, so walking or
    /// scrolling through the list asks the store once in a while, not per row.
    private func shownItem(_ id: UUID, near index: @autoclosure () -> Int?) -> Item? {
        models.item(id, in: modelContext, alongside: {
            guard let index = index(), displayListRows.indices.contains(index) else { return [] }
            let lower = max(0, index - Self.modelFetchRadius)
            let upper = min(displayListRows.count, index + Self.modelFetchRadius)
            return displayListRows[lower..<upper].map(\.id)
        }())
    }

    /// Every book there is, for maintenance that goes through them all.
    private func storedItems() -> [Item] {
        (try? modelContext.fetch(FetchDescriptor<Item>())) ?? []
    }

    private var typeNames: [String] {
        [customName(thickBook, default: "厚い本"),
         customName(thinBook, default: "薄い本"),
         customName(partBook, default: "本の一部"),
         customName(imageSet, default: "画像セット"),
         customName(textType, default: "テキスト"),
         customName(movieType, default: "ムービー")]
    }

    private var currentCollectionTitle: String {
        switch sidebarSelection {
        case .allBooks:
            return "すべての項目"
        case .unreadBooks:
            return "未読"
        case .shelf(let shelfID):
            return shelves.first(where: { $0.id == shelfID })?.title ?? "シェルフ"
        case .none:
            return "すべての項目"
        }
    }

    private var isDarkAppearance: Bool {
        colorScheme == .dark
    }

    private var modernSurfaceColor: Color {
        isDarkAppearance
            ? Color(red: 0.055, green: 0.065, blue: 0.075)
            : Color(NSColor.windowBackgroundColor)
    }

    private var modernPanelColor: Color {
        isDarkAppearance
            ? Color(red: 0.105, green: 0.120, blue: 0.140)
            : Color(NSColor.controlBackgroundColor)
    }

    private var primaryTextColor: Color {
        Color(NSColor.labelColor)
    }

    private var secondaryTextColor: Color {
        Color(NSColor.secondaryLabelColor)
    }

    private var tertiaryTextColor: Color {
        Color(NSColor.tertiaryLabelColor)
    }

    /// Sizes for everything around the book list: the side panes and the
    /// toolbar above it. The list's own rows are left alone — they are already
    /// as tight as the columns allow, and they are what the space is for.
    private var displayMetrics: DisplayMetrics {
        DisplayMetrics(isCompact: compactDisplay)
    }

    private var inspectorTextColor: Color {
        isDarkAppearance ? primaryTextColor : .black
    }

    private var controlFillColor: Color {
        isDarkAppearance ? Color.white.opacity(0.075) : Color.black.opacity(0.055)
    }

    private var subtleFillColor: Color {
        isDarkAppearance ? Color.white.opacity(0.035) : Color.black.opacity(0.035)
    }

    private var alternateRowFillColor: Color {
        isDarkAppearance ? Color.white.opacity(0.035) : Color.black.opacity(0.035)
    }

    private var rowFillColor: Color {
        isDarkAppearance ? Color.white.opacity(0.015) : Color.black.opacity(0.012)
    }

    private var separatorTintColor: Color {
        isDarkAppearance ? Color.white.opacity(0.10) : Color.black.opacity(0.12)
    }

    private var sidebarGradientColors: [Color] {
        if isDarkAppearance {
            return [
                Color(red: 0.155, green: 0.165, blue: 0.190),
                Color(red: 0.105, green: 0.115, blue: 0.140)
            ]
        }
        return [
            Color(NSColor.controlBackgroundColor),
            Color(NSColor.windowBackgroundColor)
        ]
    }

    /// What the fetch would cost, and the one thing that could stop it.
    private var thumbnailDistributionOfferMessage: String {
        guard let offer = thumbnailDistribution.pendingOffer else { return "" }
        let megabytes = Double(offer.bytes) / 1_048_576
        let size = offer.bytes > 0 ? "・約 \(String(format: "%.0f", megabytes)) MB" : ""
        let room = offer.hasRoom
            ? ""
            : "\n\n取得先の空き容量が足りません。空きを作ってからお試しください。"
        return """
            \(offer.count.formatted())件\(size)のサムネイルをNASの配布元から取得します。\
            取得中も蔵書は閲覧できます。
            「表示に応じて取得のみ」を選ぶと、一括取得はせず、画面に出た本の分だけを取り込みます。\(room)
            """
    }

    var body: some View {
        ZStack {
            if isLocked {
                // Classic Password Lock Screen
                passwordLockScreen
            } else {
                // Main Application Window (Modern 3-Pane Structure)
                VStack(spacing: 0) {
                    // Three-pane split view. The side panes keep their
                    // user-adjusted widths; window resizing is absorbed by the
                    // flexible list/grid pane in the middle.
                    HSplitView {
                        LibraryPane { sidebarPane }
                            .frame(
                                minWidth: displayMetrics.size(240),
                                idealWidth: displayMetrics.size(260),
                                maxWidth: displayMetrics.size(360)
                            )
                            .background(SplitViewAutosave(name: "ShelfRow.MainSplitView"))

                        LibraryPane { mainContentPane }
                            .frame(minWidth: 620, maxWidth: .infinity)

                        LibraryPane { detailPane }
                            .frame(
                                minWidth: displayMetrics.size(300),
                                idealWidth: displayMetrics.size(320),
                                maxWidth: displayMetrics.size(440)
                            )
                    }
                }
                .background(modernSurfaceColor)
            }
        }
        .frame(minWidth: displayMetrics.size(240) + 620 + displayMetrics.size(300), minHeight: 680)
        .sheet(isPresented: $showVolumeManager) {
            VolumeRelocationView(isPresented: $showVolumeManager)
        }
        .sheet(isPresented: $showImportResult) {
            importResultView
        }
        .sheet(item: $smartShelfEditorPresentation) { presentation in
            SmartShelfEditorView(
                isPresented: Binding(
                    get: { smartShelfEditorPresentation != nil },
                    set: { if !$0 { smartShelfEditorPresentation = nil } }
                ),
                editingShelf: presentation.shelf
            )
        }
        .sheet(isPresented: $showCoverEditor) {
            if let item = selectedItem {
                CoverEditorView(item: item, isPresented: $showCoverEditor)
            }
        }
        .alert("開けませんでした", isPresented: Binding(
            get: { openErrorMessage != nil },
            set: { if !$0 { openErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(openErrorMessage ?? "")
        }
        // Attached to a separate background host so it coexists with the
        // "開けませんでした" alert above (SwiftUI honors only one .alert per view).
        .background(
            Color.clear
                .alert("ファイルにアクセスできません", isPresented: $showMissingFileAlert) {
                    Button("ボリューム管理を開く") {
                        showVolumeManager = true
                    }
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("書籍ファイルが移動・削除されているか、アクセス権がありません。「ボリューム管理」で親ボリュームのフォルダを再割り当てすると、アクセス権が保存されます。\n\n" + missingFileDetail)
                }
        )
        // Its own host for the same reason as the alert above: SwiftUI honors one
        // .alert per view.
        .background(
            Color.clear
                .alert("サムネイルを取得しますか？", isPresented: Binding(
                    get: { thumbnailDistribution.pendingOffer != nil },
                    set: { if !$0 { thumbnailDistribution.deferPendingFetch() } }
                )) {
                    Button("今すぐ取得") { thumbnailDistribution.acceptPendingFetch() }
                        .disabled(thumbnailDistribution.pendingOffer?.hasRoom == false)
                    Button("後で", role: .cancel) { thumbnailDistribution.deferPendingFetch() }
                    Button("表示に応じて取得のみ") { thumbnailDistribution.declineBulkFetching() }
                } message: {
                    Text(thumbnailDistributionOfferMessage)
                }
        )
        .confirmationDialog(
            pendingDeletion?.prompt ?? "",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { deletion in
            Button(deletion.confirmTitle, role: .destructive) {
                performPendingDeletion(deletion)
                pendingDeletion = nil
            }
            Button("キャンセル", role: .cancel) { pendingDeletion = nil }
        } message: { deletion in
            Text(deletion.explanation)
        }
        .overlay {
            if isImporting {
                importProgressOverlay
            } else if isPerformingFileOperation {
                ProgressView("NAS上のファイルを処理しています…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .onAppear {
            LaunchLog.mark("window content")
            openLibrary()
            // Apply security lock if enabled
            if lockEnabled && !passwordValue.isEmpty {
                isLocked = true
            }
            syncShelfOrderStateFromModel()
        }
        .onChange(of: shelfOrderSourceToken) { _, _ in
            guard draggingShelfID == nil else { return }
            syncShelfOrderStateFromModel()
        }
        // Supporting Drag & Drop to Import Files seamlessly in initial or running states
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleFileDrop(providers: providers, targetShelfID: currentStaticShelfID())
            return true
        }
        .onReceive(NotificationCenter.default.publisher(for: .maintenanceActionRequested)) { notification in
            guard let action = notification.object as? MaintenanceAction else { return }
            runMaintenanceAction(action)
        }
    }

    // MARK: - Password Lock Screen
    private var passwordLockScreen: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 48))
                .foregroundColor(.secondary)

            Text("ShelfRowはロックされています。")
                .font(.headline)

            TextField("パスワードを入力してください", text: $passwordInput, onCommit: unlockLibrary)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .multilineTextAlignment(.center)

            if showLockError {
                Text("パスワードが正しくありません。")
                    .font(.caption)
                    .foregroundColor(.red)
            }

            Button("OK") {
                unlockLibrary()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private func unlockLibrary() {
        if passwordInput == passwordValue {
            isLocked = false
            showLockError = false
            passwordInput = ""
        } else {
            showLockError = true
            passwordInput = ""
        }
    }

    // MARK: - Modern Main Header
    private var modernMainHeader: some View {
        VStack(alignment: .leading, spacing: displayMetrics.space(18)) {
            HStack(alignment: .center, spacing: displayMetrics.space(16)) {
                VStack(alignment: .leading, spacing: displayMetrics.space(2)) {
                    Text(currentCollectionTitle)
                        .font(displayMetrics.font(21, weight: .bold))
                        .foregroundStyle(primaryTextColor)
                    Text("\(displayListRows.count.formatted()) 項目")
                        .font(displayMetrics.font(13))
                        .foregroundStyle(secondaryTextColor)
                }

                Spacer(minLength: displayMetrics.space(16))

                viewModeSwitcher

                Menu {
                    sortMenuItems
                } label: {
                    HStack(spacing: displayMetrics.space(8)) {
                        Image(systemName: sortAscending ? "arrow.up.arrow.down" : "arrow.down.arrow.up")
                            .font(displayMetrics.font(16, weight: .semibold))
                        Text("並び替え")
                            .font(displayMetrics.font(13, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(displayMetrics.font(10, weight: .bold))
                            .foregroundStyle(isGridView ? secondaryTextColor : tertiaryTextColor)
                    }
                    .foregroundStyle(isGridView ? primaryTextColor : tertiaryTextColor)
                }
                .menuStyle(.borderlessButton)
                .disabled(!isGridView)
                .frame(width: displayMetrics.size(116), height: displayMetrics.size(36), alignment: .center)
                .background(headerControlBackground)
                .contentShape(Rectangle())

                HStack(spacing: displayMetrics.space(8)) {
                    Image(systemName: "magnifyingglass")
                        .font(displayMetrics.font(15))
                        .foregroundStyle(secondaryTextColor)
                    TextField("検索", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(displayMetrics.font(14))
                        .foregroundStyle(primaryTextColor)

                    // Only while there is something to clear. A button that is
                    // always there, and does nothing most of the time, is one
                    // more thing to read past.
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(displayMetrics.font(13))
                                .foregroundStyle(tertiaryTextColor)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Circle())
                        .help("検索をクリア")
                        .accessibilityLabel("検索をクリア")
                    }
                }
                .padding(.horizontal, displayMetrics.space(12))
                .frame(width: displayMetrics.size(300), height: displayMetrics.size(36))
                .background(headerControlBackground)
            }

            classicFilterSegments
        }
        .padding(.horizontal, displayMetrics.space(20))
        .padding(.top, displayMetrics.space(18))
        .padding(.bottom, displayMetrics.space(16))
        .background(
            LinearGradient(
                colors: [
                    isDarkAppearance ? Color.white.opacity(0.045) : Color.black.opacity(0.025),
                    isDarkAppearance ? Color.white.opacity(0.015) : Color.black.opacity(0.006)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var headerControlBackground: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(controlFillColor)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(separatorTintColor, lineWidth: 1)
            )
    }

    private var viewModeSwitcher: some View {
        HStack(spacing: displayMetrics.space(4)) {
            viewModeButton(title: "リスト", icon: "list.bullet", isSelected: !isGridView) {
                isGridView = false
            }
            viewModeButton(title: "グリッド", icon: "square.grid.2x2", isSelected: isGridView) {
                isGridView = true
            }
        }
        .padding(displayMetrics.space(4))
        .frame(height: displayMetrics.size(42))
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(controlFillColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(separatorTintColor, lineWidth: 1)
                )
        )
    }

    private func viewModeButton(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: displayMetrics.space(7)) {
                Image(systemName: icon)
                    .font(displayMetrics.font(15, weight: .semibold))
                Text(title)
                    .font(displayMetrics.font(13, weight: .semibold))
            }
            .foregroundStyle(isSelected ? .white : primaryTextColor)
            .frame(width: displayMetrics.size(86), height: displayMetrics.size(34))
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Modern Filter Segments (未読 / レート / 種類, multi-selectable)
    private var classicFilterSegments: some View {
        VStack(alignment: .leading, spacing: displayMetrics.space(12)) {
            HStack(spacing: displayMetrics.space(14)) {
                filterSegment(isSelected: unreadFilterSelection == 1, minWidth: displayMetrics.size(86)) {
                    unreadFilterSelection = unreadFilterSelection == 1 ? 0 : 1
                } label: {
                    HStack(spacing: displayMetrics.space(8)) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: displayMetrics.size(14), height: displayMetrics.size(14))
                            .shadow(color: .green.opacity(0.55), radius: 5)
                            .accessibilityHidden(true)
                        Text("未読")
                            .font(displayMetrics.font(14, weight: .semibold))
                    }
                }

                verticalFilterSeparator

                Text("種別")
                    .font(displayMetrics.font(13, weight: .medium))
                    .foregroundStyle(secondaryTextColor)

                filterTypeButton(index: nil, title: "すべて", isSelected: typeFilterSelection.isEmpty) {
                    typeFilterSelection.removeAll()
                }

                ForEach(0..<BookTypeInfo.count, id: \.self) { idx in
                    filterTypeButton(index: idx, title: typeNames[idx], isSelected: typeFilterSelection.contains(idx)) {
                        if typeFilterSelection.contains(idx) {
                            typeFilterSelection.remove(idx)
                        } else {
                            typeFilterSelection.insert(idx)
                        }
                    }
                }
            }

            HStack(spacing: displayMetrics.space(14)) {
                verticalFilterSeparator

                Text("評価")
                    .font(displayMetrics.font(13, weight: .medium))
                    .foregroundStyle(secondaryTextColor)

                ForEach(1...5, id: \.self) { rate in
                    filterSegment(isSelected: ratingFilterSelection.contains(rate), minWidth: displayMetrics.size(72)) {
                        if ratingFilterSelection.contains(rate) {
                            ratingFilterSelection.remove(rate)
                        } else {
                            ratingFilterSelection.insert(rate)
                        }
                    } label: {
                        starRow(count: rate, filled: ratingFilterSelection.contains(rate))
                    }
                }

                Spacer()

                Button("フィルタをクリア") {
                    unreadFilterSelection = 0
                    typeFilterSelection.removeAll()
                    ratingFilterSelection.removeAll()
                    searchText = ""
                }
                .buttonStyle(.plain)
                .font(displayMetrics.font(13, weight: .semibold))
                .foregroundStyle(primaryTextColor)
                .padding(.horizontal, displayMetrics.space(18))
                .frame(height: displayMetrics.size(36))
                .background(headerControlBackground)
            }
        }
    }

    private var verticalFilterSeparator: some View {
        Rectangle()
            .fill(separatorTintColor)
            .frame(width: 1, height: displayMetrics.size(20))
    }

    private func filterTypeButton(index: Int?, title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        filterSegment(isSelected: isSelected, minWidth: displayMetrics.size(78), action: action) {
            HStack(spacing: displayMetrics.space(7)) {
                if let index {
                    Image(systemName: BookTypeInfo.systemImage(for: index))
                        .font(displayMetrics.font(15))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(BookTypeInfo.color(for: index))
                } else {
                    Image(systemName: "books.vertical.fill")
                        .font(displayMetrics.font(15))
                        .foregroundStyle(.yellow)
                }
                Text(title)
                    .font(displayMetrics.font(13, weight: .semibold))
            }
        }
        .help(title)
    }

    /// A compact star-with-number label used by the rating filter (★1 … ★5).
    private func starRow(count: Int, filled: Bool) -> some View {
        HStack(spacing: displayMetrics.space(4)) {
            Image(systemName: "star.fill")
                .font(displayMetrics.font(14, weight: .bold))
                .foregroundStyle(filled ? .white : Color.yellow)
            Text("\(count)")
                .font(displayMetrics.font(14, weight: .bold))
                .foregroundStyle(filled ? .white : primaryTextColor)
        }
    }

    private func filterSegment<Label: View>(isSelected: Bool, minWidth: CGFloat = 32, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label()
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(minWidth: minWidth, minHeight: displayMetrics.size(36))
                .background(
                    Capsule()
                        .fill(isSelected ? Color.accentColor : controlFillColor)
                )
                .overlay(
                    Capsule()
                        .stroke(isSelected ? Color.white.opacity(0.22) : separatorTintColor, lineWidth: 1)
                )
                .foregroundStyle(isSelected ? .white : primaryTextColor)
        }
        .buttonStyle(.plain)
    }

    private func orderedShelves(type: Int) -> [Shelf] {
        let modelOrder = shelves
            .filter { $0.type == type }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        let orderIDs = shelfOrderIDs(type: type)
        guard !orderIDs.isEmpty else { return modelOrder }

        let modelIDs = Set(modelOrder.map(\.id))
        let orderIDSet = Set(orderIDs)
        guard modelIDs == orderIDSet else { return modelOrder }

        let byID = Dictionary(uniqueKeysWithValues: modelOrder.map { ($0.id, $0) })
        return orderIDs.compactMap { byID[$0] }
    }

    private func shelfOrderIDs(type: Int) -> [UUID] {
        type == 0 ? staticShelfOrderIDs : smartShelfOrderIDs
    }

    private var shelfOrderSourceToken: String {
        shelves
            .sorted { lhs, rhs in
                if lhs.type != rhs.type {
                    return lhs.type < rhs.type
                }
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            .map { "\($0.type):\($0.id.uuidString):\($0.sortOrder):\($0.title)" }
            .joined(separator: "|")
    }

    private func syncShelfOrderStateFromModel() {
        staticShelfOrderIDs = shelves
            .filter { $0.type == 0 }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            .map(\.id)

        smartShelfOrderIDs = shelves
            .filter { $0.type == 1 }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            .map(\.id)
    }

    // MARK: - Sidebar Pane
    private var sidebarPane: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: displayMetrics.space(18)) {
                HStack(spacing: displayMetrics.space(12)) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: displayMetrics.size(28), height: displayMetrics.size(28))
                        .accessibilityHidden(true)
                    Text("ShelfRow")
                        .font(displayMetrics.font(22, weight: .bold))
                        .foregroundStyle(primaryTextColor)
                }
                .padding(.top, displayMetrics.space(18))
                .padding(.horizontal, displayMetrics.space(20))
            }

            ScrollViewReader { sidebarProxy in
                List {
                    Section {
                        sidebarSelectionButton(.allBooks) {
                            sidebarLibraryLabel("すべての項目", systemImage: "doc.text", count: libraryItemCount)
                        }
                        sidebarSelectionButton(.unreadBooks) {
                            sidebarLibraryLabel("未読", systemImage: "circle.fill", count: unreadCount)
                        }
                    } header: {
                        sidebarSectionHeader("ライブラリ")
                    }

                    Section {
                        let staticShelves = orderedShelves(type: 0)
                        ForEach(staticShelves) { shelf in
                            sidebarSelectionButton(.shelf(shelf.id)) {
                                shelfLabel(shelf)
                            }
                            .id(shelf.id)
                            .onDrag {
                                draggingShelfID = shelf.id
                                return NSItemProvider(object: shelf.id.uuidString as NSString)
                            }
                            .onDrop(
                                of: [.text, .fileURL],
                                delegate: ShelfDropDelegate(
                                    targetShelfID: shelf.id,
                                    targetType: shelf.type,
                                    draggingShelfID: $draggingShelfID,
                                    moveAction: reorderShelfByDrag,
                                    commitAction: commitShelfDrag,
                                    fileDropAction: handleFileDrop(providers:targetShelfID:)
                                )
                            )
                            .contextMenu {
                                Button("削除") {
                                    deleteShelf(shelf)
                                }
                            }
                        }
                    } header: {
                        sidebarSectionHeader("お気に入り")
                    }

                    Section {
                        let smartShelves = orderedShelves(type: 1)
                        ForEach(smartShelves) { shelf in
                            sidebarSelectionButton(.shelf(shelf.id)) {
                                shelfLabel(shelf)
                            }
                            .id(shelf.id)
                            .onDrag {
                                draggingShelfID = shelf.id
                                return NSItemProvider(object: shelf.id.uuidString as NSString)
                            }
                            .onDrop(
                                of: [.text, .fileURL],
                                delegate: ShelfDropDelegate(
                                    targetShelfID: shelf.id,
                                    targetType: shelf.type,
                                    draggingShelfID: $draggingShelfID,
                                    moveAction: reorderShelfByDrag,
                                    commitAction: commitShelfDrag,
                                    fileDropAction: handleFileDrop(providers:targetShelfID:)
                                )
                            )
                            .contextMenu {
                                Button("編集...") {
                                    smartShelfEditorPresentation = SmartShelfEditorPresentation(shelf: shelf)
                                }
                                Button("削除") {
                                    deleteShelf(shelf)
                                }
                            }
                        }
                    } header: {
                        sidebarSectionHeader("スマートシェルフ")
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .onChange(of: pendingSidebarScrollShelfID) { _, shelfID in
                    guard let shelfID else { return }
                    Task { @MainActor in
                        for attempt in 0..<3 {
                            await Task.yield()
                            if attempt > 0 {
                                try? await Task.sleep(for: .milliseconds(80))
                            }
                            withAnimation(.easeOut(duration: 0.18)) {
                                sidebarProxy.scrollTo(shelfID, anchor: .center)
                            }
                        }
                        focusedShelfTitleID = shelfID
                        pendingSidebarScrollShelfID = nil
                    }
                }
            }

            Divider()

            // Bottom footer controls: shelf menu and Settings button.
            HStack(spacing: 8) {
                // Add button (+)
                Menu {
                    Button("新規スマートシェルフ...") {
                        smartShelfEditorPresentation = SmartShelfEditorPresentation(shelf: nil)
                    }
                    Button("新規標準シェルフ...") {
                        createStaticShelf()
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(displayMetrics.font(19, weight: .semibold))
                        .foregroundStyle(primaryTextColor)
                        .frame(width: displayMetrics.size(38), height: displayMetrics.size(32))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("シェルフを追加")
                .buttonStyle(.plain)
                .fixedSize()
                .background(modernIconButtonBackground)

                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(displayMetrics.font(15, weight: .semibold))
                        .foregroundStyle(primaryTextColor)
                        .frame(width: displayMetrics.size(38), height: displayMetrics.size(32))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("環境設定")
                .buttonStyle(.plain)
                .background(modernIconButtonBackground)
                .help("環境設定")

                SyncLampView(
                    isReadingLibrary: hasLoadedLibrary && libraryReads.isReading,
                    metrics: displayMetrics,
                    textColor: primaryTextColor
                )

                Spacer(minLength: 0)
            }
            .padding(.horizontal, displayMetrics.space(8))
            .padding(.vertical, displayMetrics.space(7))
            .background(subtleFillColor)
        }
        .background(
            LinearGradient(
                colors: sidebarGradientColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var modernIconButtonBackground: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(controlFillColor)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(separatorTintColor, lineWidth: 1)
            )
    }

    private func sidebarSelectionButton<Label: View>(_ selection: SidebarSelection, @ViewBuilder label: () -> Label) -> some View {
        Button {
            sidebarSelection = selection
        } label: {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: displayMetrics.size(32), alignment: .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(
            top: displayMetrics.space(2),
            leading: displayMetrics.space(10),
            bottom: displayMetrics.space(2),
            trailing: displayMetrics.space(10)
        ))
        .listRowBackground(
            RoundedRectangle(cornerRadius: 8)
                .fill(sidebarSelection == selection ? Color.accentColor.opacity(0.95) : Color.clear)
                .padding(.horizontal, displayMetrics.space(8))
                .padding(.vertical, displayMetrics.space(2))
        )
    }

    private func sidebarSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(displayMetrics.font(12, weight: .semibold))
            .foregroundStyle(isDarkAppearance ? Color.white.opacity(0.74) : .black)
    }

    private func sidebarLibraryLabel(_ title: String, systemImage: String, count: Int) -> some View {
        HStack(spacing: displayMetrics.space(10)) {
            Image(systemName: systemImage)
                .font(displayMetrics.font(17, weight: .medium))
                .foregroundStyle(systemImage == "circle.fill" ? .green : secondaryTextColor)
                .frame(width: displayMetrics.size(22))
            Text(title)
                .font(displayMetrics.font(14, weight: .semibold))
                .foregroundStyle(primaryTextColor)
            Spacer()
            countBadge(count)
        }
        .padding(.horizontal, displayMetrics.space(8))
        .padding(.vertical, displayMetrics.space(6))
    }

    private func countBadge(_ count: Int) -> some View {
        Text(count.formatted())
            .font(displayMetrics.font(12, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, displayMetrics.space(9))
            .padding(.vertical, displayMetrics.space(3))
            .background(Capsule().fill(isDarkAppearance ? Color.white.opacity(0.14) : Color.black.opacity(0.28)))
    }

    private func shelfLabel(_ shelf: Shelf) -> some View {
        HStack(spacing: displayMetrics.space(10)) {
            Image(systemName: shelf.type == 1 ? "gearshape" : BookTypeInfo.systemImage(for: shelf.icon))
                .foregroundStyle(shelf.type == 1 ? .purple : BookTypeInfo.folderColor(forIcon: shelf.icon))
                .font(displayMetrics.font(16, weight: .medium))
                .frame(width: displayMetrics.size(22))
            if editingShelfID == shelf.id {
                TextField("シェルフ名", text: $editingShelfTitle)
                    .textFieldStyle(.plain)
                    .font(displayMetrics.font(14, weight: .semibold))
                    .foregroundStyle(primaryTextColor)
                    .accessibilityLabel("シェルフ名")
                    .focused($focusedShelfTitleID, equals: shelf.id)
                    .onSubmit {
                        commitEditingShelfTitle(shelf)
                    }
                    .onAppear {
                        focusedShelfTitleID = shelf.id
                    }
            } else {
                Text(shelf.title)
                    .font(displayMetrics.font(14, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(primaryTextColor)
            }
            Spacer()
            countBadge(shelfCounts[shelf.id] ?? 0)
        }
        .padding(.horizontal, displayMetrics.space(8))
        .padding(.vertical, displayMetrics.space(6))
    }

    // MARK: - List Columns (shared by the header and each row for alignment)
    /// Columns offered in the header right-click show/hide menu (title excluded).
    private static let toggleableColumns: [ItemSortKey] = [
        .unread, .bookType, .rating, .author, .genre,
        .relation, .keywordA, .keywordB, .lastReadDate, .addedDate
    ]

    private func defaultColumnWidth(_ key: ItemSortKey) -> CGFloat? {
        guard let width = LibraryColumnWidth.defaultWidth(for: key) else { return nil }
        return displayMetrics.size(CGFloat(width))
    }

    private var storedColumnWidths: LibraryColumnWidth.Widths {
        let globalWidths = LibraryColumnWidth.decode(globalColumnWidthsRaw)
        guard !listColumnWidthAppliesGlobally else { return globalWidths }
        let scope = LibraryColumnOrder.scopeKey(for: sidebarSelection)
        return LibraryColumnWidth.decodeScoped(collectionColumnWidthsRaw)[scope] ?? globalWidths
    }

    private var columnWidthDisplayScale: Double {
        compactDisplay ? Double(DisplayMetrics.elementScale) : 1
    }

    private func columnWidth(_ key: ItemSortKey) -> CGFloat? {
        if !LibraryColumnWidth.isResizable(key) {
            return defaultColumnWidth(key)
        }
        if let activeColumnResize, activeColumnResize.key == key {
            return CGFloat(activeColumnResize.width * columnWidthDisplayScale)
        }
        if let storedWidth = storedColumnWidths[key] {
            return CGFloat(storedWidth * columnWidthDisplayScale)
        }
        return defaultColumnWidth(key)
    }

    private func columnAlignment(_ key: ItemSortKey) -> Alignment {
        switch key {
        case .unread, .bookType: return .center
        case .pages:             return .trailing
        default:                 return .leading
        }
    }

    private var visibleColumnKeys: Set<String> {
        Set(listVisibleColumnsRaw.split(separator: ",").map(String.init))
    }

    private var orderedColumnKeys: [ItemSortKey] {
        let globalOrder = LibraryColumnOrder.decode(globalColumnOrderRaw)
        guard !listColumnOrderAppliesGlobally else { return globalOrder }
        let scope = LibraryColumnOrder.scopeKey(for: sidebarSelection)
        return LibraryColumnOrder.decodeScoped(collectionColumnOrdersRaw)[scope] ?? globalOrder
    }

    /// The currently visible columns, in the persisted order (title always shown).
    private var listColumns: [LibraryListColumn] {
        let visible = visibleColumnKeys
        return orderedColumnKeys
            .filter { $0 == .title || visible.contains($0.rawValue) }
            .map { LibraryListColumn(key: $0, title: $0.label, width: columnWidth($0), alignment: columnAlignment($0)) }
    }

    private func moveListColumn(_ source: ItemSortKey, across target: ItemSortKey) {
        let moved = LibraryColumnOrder.moving(source, across: target, in: orderedColumnKeys)
        guard moved != orderedColumnKeys else { return }
        if listColumnOrderAppliesGlobally {
            globalColumnOrderRaw = LibraryColumnOrder.encode(moved)
        } else {
            var orders = LibraryColumnOrder.decodeScoped(collectionColumnOrdersRaw)
            orders[LibraryColumnOrder.scopeKey(for: sidebarSelection)] = moved
            collectionColumnOrdersRaw = LibraryColumnOrder.encodeScoped(orders)
        }
    }

    private func persistVisibleColumnOrder(_ visibleOrder: [ItemSortKey]) {
        let merged = LibraryColumnOrder.mergingVisibleOrder(
            visibleOrder,
            into: orderedColumnKeys
        )
        guard merged != orderedColumnKeys else { return }
        if listColumnOrderAppliesGlobally {
            globalColumnOrderRaw = LibraryColumnOrder.encode(merged)
        } else {
            var orders = LibraryColumnOrder.decodeScoped(collectionColumnOrdersRaw)
            orders[LibraryColumnOrder.scopeKey(for: sidebarSelection)] = merged
            collectionColumnOrdersRaw = LibraryColumnOrder.encodeScoped(orders)
        }
    }

    private func updateListColumnResize(
        _ key: ItemSortKey,
        measuredWidth: CGFloat,
        translation: CGFloat
    ) {
        let scale = columnWidthDisplayScale
        let resize: ActiveColumnResize
        if let activeColumnResize, activeColumnResize.key == key {
            resize = activeColumnResize
        } else {
            let startingWidth = Double(measuredWidth) / scale
            resize = ActiveColumnResize(key: key, startingWidth: startingWidth, width: startingWidth)
        }
        let visualDelta = LibraryColumnWidth.logicalDragDelta(
            translation: translation,
            displayScale: scale
        )
        activeColumnResize = ActiveColumnResize(
            key: key,
            startingWidth: resize.startingWidth,
            width: LibraryColumnWidth.resized(resize.startingWidth, by: visualDelta, for: key)
        )
    }

    private func finishListColumnResize(_ key: ItemSortKey) {
        guard let activeColumnResize, activeColumnResize.key == key else { return }
        persistListColumnWidth(activeColumnResize.width, for: key)
        self.activeColumnResize = nil
    }

    private func persistListColumnWidth(_ width: Double, for key: ItemSortKey) {
        let width = LibraryColumnWidth.clamped(width, for: key)
        if listColumnWidthAppliesGlobally {
            var widths = LibraryColumnWidth.decode(globalColumnWidthsRaw)
            widths[key] = width
            globalColumnWidthsRaw = LibraryColumnWidth.encode(widths)
        } else {
            let scope = LibraryColumnOrder.scopeKey(for: sidebarSelection)
            var widthsByScope = LibraryColumnWidth.decodeScoped(collectionColumnWidthsRaw)
            var widths = widthsByScope[scope] ?? LibraryColumnWidth.decode(globalColumnWidthsRaw)
            widths[key] = width
            widthsByScope[scope] = widths
            collectionColumnWidthsRaw = LibraryColumnWidth.encodeScoped(widthsByScope)
        }
    }

    private func toggleColumn(_ key: ItemSortKey) {
        var visible = visibleColumnKeys
        if visible.contains(key.rawValue) {
            visible.remove(key.rawValue)
        } else {
            visible.insert(key.rawValue)
        }
        // Persist in canonical order for stable storage
        listVisibleColumnsRaw = Self.toggleableColumns
            .filter { visible.contains($0.rawValue) }
            .map { $0.rawValue }
            .joined(separator: ",")
    }

    // MARK: - Main Content Pane (List/Grid)
    private var mainContentPane: some View {
        VStack(spacing: 0) {
            let itemsToDisplay = displayListRows
            let rowColumns = listColumns
            let rowTypeNames = typeNames

            modernMainHeader

            Divider()
                .overlay(separatorTintColor)

            if !hasLoadedLibrary {
                ProgressView("ライブラリを読み込み中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(modernSurfaceColor)
            } else if itemsToDisplay.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 40))
                        .foregroundStyle(tertiaryTextColor)
                    Text(libraryItemCount == 0 ? "ライブラリは空です。" : "該当する本がありません。")
                        .font(.headline)
                        .foregroundStyle(secondaryTextColor)
                    if libraryItemCount == 0 {
                        Text("ZIPや画像フォルダをここにドラッグ＆ドロップして追加できます。")
                            .font(.caption)
                            .foregroundStyle(tertiaryTextColor)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(modernSurfaceColor)
            } else {
                if isGridView {
                    // Grid view: sort control bar on top
                    GeometryReader { geometry in
                        LibraryKeyboardScrollView(targetID: keyboardScrollTargetID, focus: $mainContentHasFocus) {
                            LazyVGrid(
                                columns: [GridItem(
                                    .adaptive(
                                        minimum: displayMetrics.size(110),
                                        maximum: displayMetrics.size(150)
                                    ),
                                    spacing: displayMetrics.rowSpace(16)
                                )],
                                spacing: displayMetrics.rowSpace(16)
                            ) {
                                ForEach(displayListRows) { row in
                                    if let item = shownItem(row.id, near: displayListRows.firstIndex { $0.id == row.id }) {
                                        // Double-tap must be attached BEFORE single-tap,
                                        // otherwise the single-tap gesture swallows it.
                                        GridItemCardView(item: item, isSelected: isItemSelected(item), metrics: displayMetrics)
                                            .contentShape(Rectangle()) // full-card hit area
                                            .id(item.id)
                                            .overlay(clickOverlay(for: item))
                                            .contextMenu {
                                                itemContextMenu(item)
                                            }
                                    }
                                }
                            }
                            .padding()
                        }
                        .background(modernSurfaceColor)
                        .onKeyPress(.upArrow, phases: [.down, .repeat]) { press in
                            moveSelection(by: -gridKeyboardStep(for: geometry.size.width), extending: press.modifiers.contains(.shift))
                            return .handled
                        }
                        .onKeyPress(.downArrow, phases: [.down, .repeat]) { press in
                            moveSelection(by: gridKeyboardStep(for: geometry.size.width), extending: press.modifiers.contains(.shift))
                            return .handled
                        }
                        .onKeyPress(.return) {
                            if let item = selectedItem {
                                openItem(item)
                                return .handled
                            }
                            return .ignored
                        }
                        .onKeyPress(.delete) {
                            deleteSelectedItemsFromKeyboard()
                            return .handled
                        }
                        .onKeyPress(.deleteForward) {
                            deleteSelectedItemsFromKeyboard()
                            return .handled
                        }
                    }
                } else {
                    LibraryTableView(
                        rows: displayListRows,
                        rowsGeneration: displayListGeneration,
                        columns: rowColumns,
                        selectedIDs: selectedItemIDs,
                        sortKey: sortKey,
                        sortAscending: sortAscending,
                        visibleColumnKeys: visibleColumnKeys,
                        scrollTargetID: selection.scrollTargetID,
                        typeNames: rowTypeNames,
                        displayMetrics: displayMetrics,
                        onSelectionChange: applyTableSelection,
                        onAction: performTableAction,
                        onColumnOrderChange: persistVisibleColumnOrder,
                        onColumnWidthChange: { key, width in
                            persistListColumnWidth(width, for: key)
                        },
                        onDeleteSelection: deleteSelectedItemsFromKeyboard,
                        // Cleared on the next turn: this is called from inside
                        // SwiftUI's update, where changing observed state again
                        // would be a write during a read.
                        onScrollTargetShown: {
                            Task { @MainActor in selection.scrollTargetID = nil }
                        }
                    )
                    .background(modernSurfaceColor)
                }
            }
        }
        // Recompute the (cached) filtered/sorted list only when inputs change,
        // not on every selection/keystroke elsewhere.
        .onChange(of: displayToken) { _, _ in
            refreshDisplayItems(
                reason: .request,
                settleFirst: LibraryRefreshDecision.settlesFirst(
                    searchText: searchText,
                    lastProjectedSearchText: lastProjectedSearchText
                )
            )
        }
        .onReceive(LibraryNotifications.modelSaves()) { event in
            handleModelSave(event)
        }
        .onReceive(LibraryNotifications.remoteChanges()) { _ in
            markLibrarySnapshotDirty()
            scheduleLibraryRefresh()
            thumbnailDistribution.scheduleAutomaticWork()
        }
        .onDisappear {
            projectionTask?.cancel()
            libraryRefreshTask?.cancel()
            coverPrefetchTask?.cancel()
        }
    }

    // MARK: - Grid Sort Bar
    private var gridSortBar: some View {
        HStack {
            Spacer()
            Menu {
                sortMenuItems
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                    Text("並び替え: \(sortKey.label)")
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9))
                }
                .font(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(NSColor.windowBackgroundColor))
    }

    @ViewBuilder
    private var sortMenuItems: some View {
        ForEach(ItemSortKey.allCases) { key in
            Button {
                applySort(key)
            } label: {
                if sortKey == key {
                    Label(key.label, systemImage: sortAscending ? "chevron.up" : "chevron.down")
                } else {
                    Text(key.label)
                }
            }
        }
    }

    // MARK: - List Header Row (click to sort, right-click to show/hide columns)
    private func listHeaderRow(columns: [LibraryListColumn]) -> some View {
        HStack(spacing: LibraryListLayout.columnSpacing(displayMetrics)) {
            ForEach(columns) { col in
                Button {
                    applySort(col.key)
                } label: {
                    HStack(spacing: displayMetrics.space(3)) {
                        Text(col.title)
                            .font(displayMetrics.font(12, weight: .semibold))
                            .lineLimit(1)
                        if sortKey == col.key {
                            Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                                .font(displayMetrics.font(8, weight: .bold))
                        }
                    }
                    .frame(maxWidth: col.width == nil ? .infinity : nil, alignment: .center)
                    .frame(width: col.width, alignment: .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(isDarkAppearance ? (sortKey == col.key ? primaryTextColor : secondaryTextColor) : .black)
                .contextMenu {
                    headerContextMenu
                }
                .overlay {
                    if LibraryColumnWidth.isResizable(col.key) {
                        GeometryReader { geometry in
                            HStack(spacing: 0) {
                                Spacer(minLength: 0)
                                Color.clear
                                    .frame(width: 8)
                                    .contentShape(Rectangle())
                                    .overlay {
                                        Rectangle()
                                            .fill(
                                                activeColumnResize?.key == col.key
                                                    ? Color.accentColor.opacity(0.9)
                                                    : separatorTintColor.opacity(0.55)
                                            )
                                            .frame(width: activeColumnResize?.key == col.key ? 2 : 1)
                                            .allowsHitTesting(false)
                                    }
                                    .onHover { hovering in
                                        if hovering {
                                            NSCursor.resizeLeftRight.set()
                                        } else {
                                            NSCursor.arrow.set()
                                        }
                                    }
                                    .highPriorityGesture(
                                        // Measure against the fixed window coordinate space. The handle
                                        // moves when the column width changes, so local coordinates feed
                                        // that layout movement back into the next drag value and jitter.
                                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                            .onChanged { value in
                                                updateListColumnResize(
                                                    col.key,
                                                    measuredWidth: geometry.size.width,
                                                    translation: value.translation.width
                                                )
                                            }
                                            .onEnded { _ in
                                                finishListColumnResize(col.key)
                                            }
                                    )
                                    .accessibilityLabel("\(col.title)カラムの幅")
                                    .accessibilityHint("左右にドラッグして幅を変更できます")
                            }
                        }
                    }
                }
                .accessibilityHint(
                    LibraryColumnWidth.isResizable(col.key)
                        ? "ドラッグで位置を変更し、右端をドラッグして幅を変更できます"
                        : "ドラッグしてカラムの位置を変更できます"
                )
                .onDrag {
                    draggingListColumn = col.key
                    return NSItemProvider(object: col.key.rawValue as NSString)
                }
                .onDrop(
                    of: [.plainText],
                    delegate: ListColumnDropDelegate(
                        target: col.key,
                        draggingColumn: $draggingListColumn,
                        moveAction: moveListColumn(_:across:)
                    )
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, LibraryListLayout.contentInset(displayMetrics))
        .padding(.vertical, displayMetrics.rowSpace(7))
        .background(subtleFillColor)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(separatorTintColor)
                .frame(height: 1)
        }
        .contextMenu {
            headerContextMenu
        }
    }

    /// Header right-click menu: sort submenu + column show/hide checklist
    /// (mirrors the classic Stackroom header menu).
    @ViewBuilder
    private var headerContextMenu: some View {
        Menu("並び替え") {
            sortMenuItems
        }
        Divider()
        ForEach(Self.toggleableColumns, id: \.rawValue) { key in
            Button {
                toggleColumn(key)
            } label: {
                if visibleColumnKeys.contains(key.rawValue) {
                    Label(key.label, systemImage: "checkmark")
                } else {
                    Text(key.label)
                }
            }
        }
    }

    // MARK: - Detail Pane (Classic Right Inspector sidepanel)
    private var detailPane: some View {
        Group {
            if let item = selectedItem {
                classicInspectorView(item: item)
            } else {
                VStack {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 28))
                        .foregroundStyle(inspectorTextColor)
                    Text("本棚から本を選択してください。")
                        .font(.caption)
                        .foregroundStyle(inspectorTextColor)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(modernPanelColor)
            }
        }
    }

    private func classicInspectorView(item: Item) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: displayMetrics.space(16)) {
                // Large cover image on top
                HStack {
                    Spacer()
                    CoverImageView(item: item)
                        .frame(width: displayMetrics.size(176), height: displayMetrics.size(224))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(separatorTintColor, lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(isDarkAppearance ? 0.35 : 0.16), radius: 12, x: 0, y: 6)
                    Spacer()
                }
                .padding(.top, displayMetrics.space(20))

                Text(inspectorDraftItemID == item.id ? inspectorDraft.title : item.title)
                    .font(displayMetrics.font(18, weight: .bold))
                    .foregroundStyle(inspectorTextColor)
                    .lineLimit(2)
                    .padding(.horizontal, displayMetrics.space(20))

                Toggle("未読にする", isOn: Binding(
                    get: { item.isUnread },
                    set: {
                        item.isUnread = $0
                        commitEdits(to: [item])
                    }
                ))
                .toggleStyle(.checkbox)
                .font(displayMetrics.font(13))
                .foregroundStyle(inspectorTextColor)
                .padding(.horizontal, displayMetrics.space(20))

                Divider().overlay(separatorTintColor).padding(.horizontal, displayMetrics.space(20))

                // Form with customized labels from Customize Settings Tab!
                VStack(spacing: displayMetrics.space(8)) {
                    inspectorFieldRow(
                        label: "タイトル:", field: .title,
                        text: inspectorBinding(for: .title, item: item), item: item
                    )

                    inspectorFieldRow(
                        label: customName(fieldAuthor, default: "作者") + ":", field: .author,
                        text: inspectorBinding(for: .author, item: item), item: item
                    )

                    HStack {
                        Text("レート:")
                            .font(displayMetrics.font(11))
                            .foregroundStyle(inspectorTextColor)
                            .frame(width: displayMetrics.size(78), alignment: .trailing)
                        RatingView(rating: Binding(
                            get: { item.rating },
                            set: {
                                item.rating = $0
                                commitEdits(to: [item])
                            }
                        ))
                        Spacer()
                    }

                    inspectorFieldRow(
                        label: customName(fieldKeywordA, default: "キーワードA") + ":", field: .keywordA,
                        text: inspectorBinding(for: .keywordA, item: item), item: item
                    )

                    inspectorFieldRow(
                        label: customName(fieldKeywordB, default: "キーワードB") + ":", field: .keywordB,
                        text: inspectorBinding(for: .keywordB, item: item), item: item
                    )

                    inspectorFieldRow(
                        label: "メモ:", field: .memo,
                        text: inspectorBinding(for: .memo, item: item), item: item
                    )

                    inspectorFieldRow(
                        label: customName(fieldGenre, default: "ジャンル") + ":", field: .genre,
                        text: inspectorBinding(for: .genre, item: item), item: item
                    )

                    inspectorFieldRow(
                        label: customName(fieldRelation, default: "関連") + ":", field: .relation,
                        text: inspectorBinding(for: .relation, item: item), item: item
                    )
                }
                .padding(.horizontal, 14)

                Divider().overlay(separatorTintColor).padding(.horizontal, displayMetrics.space(20))

                VStack(alignment: .leading, spacing: displayMetrics.space(4)) {
                    Text("登録日: \(item.addedDate.formatted(date: .numeric, time: .omitted))")
                    if let lastRead = item.lastReadDate {
                        Text("読込日: \(lastRead.formatted(date: .numeric, time: .omitted))")
                    }
                    if item.pages > 0 {
                        Text("ページ数: \(item.pages)p")
                    }
                }
                .font(displayMetrics.font(11))
                .foregroundStyle(inspectorTextColor)
                .padding(.horizontal, displayMetrics.space(20))
            }
            .padding(.bottom, displayMetrics.space(20))
        }
        .background(modernPanelColor)
        .task(id: item.id) {
            prepareInspectorDraft(for: item)
        }
        .onChange(of: focusedInspectorField) { oldValue, newValue in
            if oldValue != nil, oldValue != newValue {
                commitInspectorDraft(for: item)
            }
        }
        .onDisappear {
            commitInspectorDraft(for: item)
        }
    }

    private func prepareInspectorDraft(for item: Item) {
        guard inspectorDraftItemID != item.id else { return }
        inspectorDraft = InspectorDraft(item: item)
        inspectorDraftItemID = item.id
        inspectorDraftIsDirty = false
    }

    private func inspectorBinding(for field: InspectorField, item: Item) -> Binding<String> {
        Binding(
            get: {
                guard inspectorDraftItemID == item.id else {
                    return InspectorDraft(item: item)[field]
                }
                return inspectorDraft[field]
            },
            set: { value in
                if inspectorDraftItemID != item.id {
                    inspectorDraft = InspectorDraft(item: item)
                    inspectorDraftItemID = item.id
                }
                inspectorDraft[field] = value
                inspectorDraftIsDirty = true
            }
        )
    }

    private func commitInspectorDraft(for item: Item) {
        guard inspectorDraftItemID == item.id, inspectorDraftIsDirty else { return }
        let draft = inspectorDraft
        item.title = draft.title
        item.author = draft.author
        item.keywordA = draft.keywordA
        item.keywordB = draft.keywordB
        item.memo = draft.memo
        item.genre = draft.genre
        item.relation = draft.relation
        if commitEdits(to: [item]) {
            inspectorDraftIsDirty = false
        }
    }

    private func inspectorFieldRow(
        label: String,
        field: InspectorField,
        text: Binding<String>,
        item: Item
    ) -> some View {
        VStack(alignment: .leading, spacing: displayMetrics.space(4)) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(displayMetrics.font(12))
                    .foregroundStyle(inspectorTextColor)
                    .frame(width: displayMetrics.size(78), alignment: .trailing)

                TextField("", text: text)
                    .focused($focusedInspectorField, equals: field)
                    .onSubmit { commitInspectorDraft(for: item) }
                    .textFieldStyle(.plain)
                    .font(displayMetrics.font(13))
                    .foregroundStyle(inspectorTextColor)
                    .accessibilityLabel(label.replacingOccurrences(of: ":", with: ""))
                    .padding(.horizontal, displayMetrics.space(10))
                    .frame(height: displayMetrics.size(30))
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(controlFillColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(separatorTintColor, lineWidth: 1)
                    )
            }

            keywordSearchButton(field: field, text: text.wrappedValue)
                .padding(.leading, displayMetrics.size(78) + displayMetrics.space(8))
        }
    }

    @ViewBuilder
    private func keywordSearchButton(field: InspectorField, text: String) -> some View {
        let keyword = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty && field != .title {
            Menu {
                Button("キーワードを検索") {
                    searchKeyword(keyword, inLibrary: false)
                }
                Button("キーワードをライブラリで検索") {
                    searchKeyword(keyword, inLibrary: true)
                }
                if let equivalenceField = keywordEquivalenceField(for: field) {
                    Divider()
                    Button("他のキーワードと同一視...") {
                        openKeywordEquivalenceSettings(field: equivalenceField, term: keyword)
                    }
                }
            } label: {
                HStack(spacing: displayMetrics.space(6)) {
                    Image(systemName: "magnifyingglass")
                        .font(displayMetrics.font(11, weight: .semibold))
                    Text(keyword)
                        .font(displayMetrics.font(12, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(displayMetrics.font(8, weight: .bold))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, displayMetrics.space(10))
                .frame(maxWidth: .infinity, minHeight: displayMetrics.size(25), alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.accentColor.opacity(0.45))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .help("キーワードを検索")
        }
    }

    private func searchKeyword(_ keyword: String, inLibrary: Bool) {
        if inLibrary {
            sidebarSelection = .allBooks
        }
        searchText = keyword
        selectedItemID = nil
        selectedItemIDs.removeAll()
        selectionAnchorItemID = nil
        selectedDisplayIndex = nil
    }

    private func keywordEquivalenceField(for field: InspectorField) -> KeywordEquivalenceField? {
        switch field {
        case .author: return .author
        case .keywordA: return .keywordA
        case .keywordB: return .keywordB
        case .memo: return .memo
        case .genre: return .genre
        case .relation: return .relation
        case .title: return nil
        }
    }

    private func openKeywordEquivalenceSettings(field: KeywordEquivalenceField, term: String) {
        KeywordEquivalenceEditRequest.store(field: field, term: term)
        NotificationCenter.default.post(name: .keywordEquivalenceEditRequested, object: nil)
        openSettings()
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Classic Status Bar (Bottom Bar)
    private var classicStatusBarView: some View {
        HStack {
            Text("合計: \(displayListRows.count)件の本 / \(libraryItemCount)冊中")
                .font(.system(size: 10))
                .foregroundColor(.secondary)

            if dropQueueRemaining > 0 {
                Text("｜ ファイルを登録中... 残り\(dropQueueRemaining)件")
                    .font(.system(size: 10))
                    .foregroundColor(.blue)
            }

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - Import Progress Overlay with Detailed Item Counts
    private var importProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                ProgressView()
                    .scaleEffect(1.2)

                Text(importMessage)
                    .font(.body)
                    .fontWeight(.medium)
                    .multilineTextAlignment(.center)

                if totalBooks > 0 {
                    // Show exact detailed current indices
                    VStack(spacing: 4) {
                        Text("書籍: \(processedBooks) / \(totalBooks) 件")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        if totalPlaylists > 0 {
                            Text("シェルフ: \(processedPlaylists) / \(totalPlaylists) 件")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(NSColor.windowBackgroundColor)))
            .frame(width: 340)
            .shadow(radius: 12)
        }
    }

    // MARK: - Filter Evaluation Logic
    /// A cheap token that changes whenever the filtered/sorted result should
    /// be recomputed. Selection changes are intentionally NOT included, so
    /// selecting rows never re-runs the (expensive) filter+sort over 20k items.
    private var displayToken: String {
        let sidebarKey: String
        switch sidebarSelection {
        case .allBooks: sidebarKey = "all"
        case .unreadBooks: sidebarKey = "unread"
        case .shelf(let id): sidebarKey = "shelf-\(id)"
        case nil: sidebarKey = "none"
        }
        return [
            sidebarKey,
            searchText,
            keywordEquivalenceRulesJson,
            String(unreadFilterSelection),
            ratingFilterSelection.sorted().map(String.init).joined(separator: ","),
            typeFilterSelection.sorted().map(String.init).joined(separator: ","),
            sortKey.rawValue,
            String(sortAscending),
            String(shelves.count)
        ].joined(separator: "|")
    }

    private func isEntity(_ identifier: PersistentIdentifier, named name: String) -> Bool {
        identifier.entityName == name || identifier.entityName.hasSuffix(".\(name)")
    }

    /// Ignores saves that only touched device-local cover/bookmark bookkeeping.
    /// A single Item update patches the cached value snapshot in place; inserts,
    /// deletes and Shelf changes rebuild because they can alter ordering or
    /// membership throughout the library.
    private func handleModelSave(_ event: LibrarySaveEvent) {
        // ModelContext.didSave is process-wide. Ignore scratch/import/test stores:
        // their persistent identifiers cannot be resolved by this container and
        // are unrelated to the visible library in any case.
        guard event.containerID == ObjectIdentifier(modelContext.container) else { return }

        let inserted = event.inserted
        let updated = event.updated
        let deleted = event.deleted
        let invalidated = event.invalidated
        let allChanged = inserted + updated + deleted + invalidated

        guard !allChanged.isEmpty else {
            if event.contextID == ObjectIdentifier(modelContext) {
                markLibrarySnapshotDirty()
                scheduleLibraryRefresh()
            }
            return
        }

        let itemName = String(describing: Item.self)
        let shelfName = String(describing: Shelf.self)
        let relevant = allChanged.filter {
            isEntity($0, named: itemName) || isEntity($0, named: shelfName)
        }
        guard !relevant.isEmpty else { return }

        let structuralChange = !(inserted + deleted + invalidated).filter {
            isEntity($0, named: itemName) || isEntity($0, named: shelfName)
        }.isEmpty || updated.contains { isEntity($0, named: shelfName) }
        let updatedItemIdentifiers = updated.filter { isEntity($0, named: itemName) }

        libraryGeneration &+= 1

        // A save of this app's own carries which objects it touched, so the list
        // can be brought up to date by changing the rows that changed. Reading
        // the library again — four seconds of it — is for when that is not
        // possible.
        let insertedItems = inserted.filter { isEntity($0, named: itemName) }
        let removedItems = (deleted + invalidated).filter { isEntity($0, named: itemName) }
        let shelvesTouched = (inserted + deleted + invalidated + updated)
            .contains { isEntity($0, named: shelfName) }

        if LibraryRefreshDecision.canFoldStructuralChange(
            hasSnapshot: snapshotGeneration != 0,
            insertedItemCount: insertedItems.count,
            removedItemCount: removedItems.count
        ) {
            let arrived = insertedItems.compactMap { modelContext.model(for: $0) as? Item }
            if arrived.count == insertedItems.count {
                for item in arrived {
                    pendingInsertedItemIDs.insert(item.id)
                    registrationIndex.update(item, relativePath: item.relativePath)
                    models.remember(item)
                }
                pendingShelfReload = pendingShelfReload || shelvesTouched
                scheduleLibraryRefresh()
                return
            }
            requiresFullProjectionSnapshot = true
        } else if structuralChange {
            if removedItems.count > 0, selfRemovedItemCount >= removedItems.count {
                // This view deleted them and has already taken them off the
                // screen. Reading the library again would only confirm what is
                // already shown.
                selfRemovedItemCount -= removedItems.count
                pendingShelfReload = pendingShelfReload || shelvesTouched
                scheduleLibraryRefresh()
                return
            }
            // Books that have gone cannot say which ones they were: reading any
            // property of a deleted model traps, including its identifier. The
            // library is read again, which is what deletion still costs.
            requiresFullProjectionSnapshot = true
        }

        if LibraryRefreshPolicy.requiresFullSnapshot(
            hasStructuralChange: structuralChange,
            updatedItemCount: updatedItemIdentifiers.count,
            relevantChangeCount: relevant.count
        ) {
            requiresFullProjectionSnapshot = true
            pendingUpdatedItemIDs.removeAll()
        } else {
            let changedItems = updatedItemIdentifiers.compactMap { identifier -> UUID? in
                guard let item = modelContext.model(for: identifier) as? Item else { return nil }
                return item.id
            }
            if changedItems.count == updatedItemIdentifiers.count {
                pendingUpdatedItemIDs.formUnion(changedItems)
            } else {
                requiresFullProjectionSnapshot = true
                pendingUpdatedItemIDs.removeAll()
            }
        }
        // A save of our own — a drop, an edit — goes through the same settling
        // as one arriving from iCloud. During an import both are happening at
        // once, and it is the pile of them that starves the list.
        scheduleLibraryRefresh()
    }

    private func markLibrarySnapshotDirty() {
        libraryGeneration &+= 1
        requiresFullProjectionSnapshot = true
        pendingUpdatedItemIDs.removeAll()
        pendingInsertedItemIDs.removeAll()
        pendingShelfReload = false
    }

    /// How many files are registered between two redraws of the drop counter.
    private static let dropProgressStride = 16

    /// How long the library is left to settle before the list is rebuilt from it.
    ///
    /// An iCloud import arrives as a stream of changes rather than one, and
    /// rebuilding on each is both wasted work and, worse, self-defeating: the
    /// rebuild takes longer than the gap between notifications, so it is
    /// cancelled and restarted forever and the list never changes at all.
    private static let librarySettleInterval = Duration.milliseconds(900)

    /// Asks for a rebuild from the library, at most one at a time.
    ///
    /// Already waiting means the change is already covered — the snapshot is
    /// taken when the timer fires, not when it was set.
    private func scheduleLibraryRefresh() {
        guard libraryRefreshTask == nil else { return }
        guard !libraryReads.isReading else {
            libraryReads.deferAnother()
            return
        }
        libraryRefreshTask = Task { @MainActor in
            try? await Task.sleep(for: Self.librarySettleInterval)
            libraryRefreshTask = nil
            guard !Task.isCancelled else { return }
            refreshDisplayItems(reason: .library, settleFirst: false)
        }
    }



    /// Capture SwiftData only when the library generation changes. Search, filter
    /// and sort changes reuse the value snapshots and model lookup table, then run
    /// the projection off the UI actor.
    private func refreshDisplayItems(reason: LibraryRefreshReason = .request, settleFirst: Bool = false) {
        if reason == .library, !libraryReads.beginOrDefer() { return }
        projectionTask?.cancel()
        projectionTask = Task { @MainActor in
            defer {
                if reason == .library, libraryReads.finish() {
                    scheduleLibraryRefresh()
                }
            }
            do {
                // Only typing needs settling, and only because each keystroke
                // would otherwise project the whole library. Changing shelf is
                // one event and should be answered at once.
                if settleFirst {
                    try await Task.sleep(for: .milliseconds(120))
                }
                let generation = libraryGeneration

                let needsSnapshot = LibraryRefreshDecision.needsSnapshot(
                    reason: reason,
                    snapshotGeneration: snapshotGeneration,
                    libraryGeneration: generation,
                    requiresFullSnapshot: requiresFullProjectionSnapshot
                )

                if reason == .library { editedDuringRead.removeAll() }
                let snapshotStart = ContinuousClock.now
                if needsSnapshot, requiresFullProjectionSnapshot || snapshotGeneration == 0 {
                    let structure = ownStructureRevision
                    let snapshot = try await LibrarySnapshotLoader.read(
                        modelContainer: modelContext.container
                    )
                    DropPerformanceLog.rebuild("snapshot read \(snapshot.items.count)", took: snapshotStart.duration(to: ContinuousClock.now))
                    LaunchLog.mark("library read")
                    let tables = await LibrarySnapshotTables.make(from: snapshot.items)
                    try Task.checkCancellation()
                    // Changes from iCloud arriving meanwhile do not spoil this:
                    // it is still newer than what is shown, and another read is
                    // due for them. Waiting for one that nothing overtakes is
                    // waiting for the sync to end. A change made here is another
                    // matter — see `ownStructureRevision`.
                    guard structure == ownStructureRevision else {
                        scheduleLibraryRefresh()
                        return
                    }

                    models.keepOnly { tables.indices[$0] != nil }
                    projectionItems = snapshot.items
                    projectionIndices = tables.indices
                    LibraryEditPatch.apply(
                        models.items(Array(editedDuringRead), in: modelContext).map { LibraryItemSnapshot($0) },
                        to: &projectionItems, indices: projectionIndices
                    )
                    editedDuringRead.removeAll()
                    registrationIndex.replace(paths: tables.paths) { [models, modelContext] id in
                        models.item(id, in: modelContext)
                    }
                    projectionShelves = snapshot.shelves
                    projectionRevision &+= 1
                    requiresFullProjectionSnapshot = generation != libraryGeneration
                    pendingUpdatedItemIDs.removeAll()
                    pendingInsertedItemIDs.removeAll()
                    pendingShelfReload = false
                    snapshotGeneration = generation
                } else if needsSnapshot, snapshotGeneration != generation {
                    // Books this app added or removed: a few rows, not a library.
                    if !pendingInsertedItemIDs.isEmpty {
                        for itemID in pendingInsertedItemIDs {
                            guard let item = models.item(itemID, in: modelContext) else {
                                requiresFullProjectionSnapshot = true
                                break
                            }
                            // A read may have brought it already.
                            guard projectionIndices[itemID] == nil else { continue }
                            projectionItems.append(LibraryItemSnapshot(item))
                        }
                        var rebuiltIndices: [UUID: Int] = [:]
                        rebuiltIndices.reserveCapacity(projectionItems.count)
                        for (position, item) in projectionItems.enumerated() {
                            rebuiltIndices[item.id] = position
                        }
                        projectionIndices = rebuiltIndices
                        pendingInsertedItemIDs.removeAll()
                    }

                    if pendingShelfReload, !requiresFullProjectionSnapshot {
                        projectionShelves = try await LibrarySnapshotLoader.readShelves(
                            modelContainer: modelContext.container
                        )
                        pendingShelfReload = false
                    }

                    for itemID in pendingUpdatedItemIDs {
                        guard let index = projectionIndices[itemID],
                              projectionItems.indices.contains(index),
                              let item = models.item(itemID, in: modelContext) else {
                            requiresFullProjectionSnapshot = true
                            break
                        }
                        projectionItems[index] = LibraryItemSnapshot(item)
                    }
                    if requiresFullProjectionSnapshot {
                        scheduleLibraryRefresh()
                        return
                    }
                    pendingUpdatedItemIDs.removeAll()
                    snapshotGeneration = generation
                    projectionRevision &+= 1
                }

                guard try await projectAndShow() else {
                    return
                }
                // The library may have moved while this was projected. What was
                // asked for is still what is wanted, so it is shown; the pending
                // library refresh will bring the rest along. Discarding it here
                // is what left the list frozen on the old shelf for as long as a
                // sync lasted.
                if generation != libraryGeneration {
                    scheduleLibraryRefresh()
                }
            } catch is CancellationError {
                // The replacement task owns the progress indicator. But it only
                // re-projects what is in hand: a read it interrupted still has
                // to happen, or what that read was for never appears.
                if reason == .library { libraryReads.deferAnother() }
            } catch {
                Self.logger.error("Could not refresh the list: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Shows the library when the window opens: the list as it was last seen at
    /// once, and then whatever has changed since, read in the background.
    private func openLibrary() {
        guard snapshotGeneration == 0 else {
            refreshDisplayItems()
            return
        }
        Task { @MainActor in
            let saved = await libraryStore.savedList?.value
            guard let saved, !saved.items.isEmpty, snapshotGeneration == 0, !libraryReads.isReading else {
                if snapshotGeneration == 0 { refreshDisplayItems(reason: .library) }
                return
            }
            projectionItems = saved.items
            projectionShelves = saved.shelves
            projectionIndices = Dictionary(
                saved.items.enumerated().map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            projectionRevision &+= 1
            snapshotGeneration = libraryGeneration
            // `requiresFullProjectionSnapshot` is still set, so the refresh below
            // reads the library whatever the generations say.
            _ = try? await projectAndShow()

            // The rows are drawn before the reading starts competing for the disk.
            try? await Task.sleep(for: .milliseconds(200))
            refreshDisplayItems(reason: .library)
            #if DEBUG
            if LibraryStore.launchMeasurementDirectory != nil { await measureResponsiveness() }
            #endif
        }
    }

    #if DEBUG
    /// Fetches books the way clicking on them does while the library is being
    /// read behind the window, and logs the longest the main actor was held up.
    private func measureResponsiveness() async {
        let clock = ContinuousClock()
        let ids = displayListRows.map(\.id)
        var longestGap = Duration.zero, longestFetch = Duration.zero
        let began = clock.now
        var last = began, position = 0
        while clock.now - began < .seconds(5) {
            try? await Task.sleep(for: .milliseconds(5))
            longestGap = max(longestGap, clock.now - last)
            let fetchBegan = clock.now
            position = (position + 997) % ids.count
            _ = shownItem(ids[position], near: position)
            longestFetch = max(longestFetch, clock.now - fetchBegan)
            try? await Task.sleep(for: .milliseconds(20))
            last = clock.now
        }
        LaunchLog.mark("while reading: longest pause \(longestGap), longest fetch \(longestFetch)")
    }
    #endif

    /// Saves the list for the next launch, a while after it last changed.
    ///
    /// One save covers everything that happened in the meantime, so a sync does
    /// not rewrite the file every few seconds. Quitting before it runs costs the
    /// next launch a moment of showing the list as it was a little earlier.
    private func scheduleListSave() {
        guard listSaveTask == nil else { return }
        listSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            listSaveTask = nil
            guard !Task.isCancelled, hasLoadedLibrary else { return }
            let items = await LibraryProjectionWorker.shared.sortedItems(forGeneration: projectionRevision)
                ?? projectionItems
            await libraryStore.saveList(LibraryListCache(items: items, shelves: projectionShelves))
        }
    }

    /// Projects the copies in hand and puts the result on screen.
    ///
    /// Answers false when what was asked for changed meanwhile — another shelf,
    /// another search — in which case that request shows its own.
    private func projectAndShow() async throws -> Bool {
        let requestToken = displayToken
        while true {
            let revision = projectionRevision
            let itemCount = projectionItems.count
            let request = LibraryProjectionRequest(
                selection: sidebarSelection, search: searchText,
                equivalenceJSON: keywordEquivalenceRulesJson,
                unreadOnly: unreadFilterSelection == 1,
                ratings: ratingFilterSelection, types: typeFilterSelection,
                sortKey: sortKey, ascending: sortAscending
            )
            let projectionStart = ContinuousClock.now
            let result = try await LibraryProjectionWorker.shared.project(
                projectionItems,
                shelves: projectionShelves,
                request: request,
                // The revision of the copies, not the library's generation. The
                // worker keeps a sorted copy of what it was last given, and the
                // library's number changes with every arriving sync change —
                // handing it that threw the sort away on each projection and
                // re-sorted twenty thousand books to change shelf.
                generation: revision
            )
            try Task.checkCancellation()
            guard requestToken == displayToken else { return false }
            // A book was edited while this was being worked out, and is already
            // shown as edited. These rows would put the old value back.
            guard revision == projectionRevision else { continue }

            lastProjectedSearchText = searchText
            DropPerformanceLog.rebuild("project \(itemCount)", took: projectionStart.duration(to: ContinuousClock.now))
            // Reading the library usually finds it as it was. Leaving the table
            // alone then is what keeps a sync from being felt while scrolling.
            if displayListRows != result.listRows {
                displayListRows = result.listRows
                displayListGeneration &+= 1
            }
            libraryItemCount = projectionItems.count
            if !hasLoadedLibrary { LaunchLog.mark("first rows (\(itemCount))") }
            hasLoadedLibrary = true
            unreadCount = result.unreadCount
            shelfCounts = result.shelfCounts
            refreshSelectedDisplayIndex()

            // A book registered a moment ago has a row only now. This is the
            // first point at which there is something to scroll to.
            if let revealed = selection.consumePendingReveal(visibleIDs: Set(result.ids)) {
                selection.scrollTargetID = revealed
            }
            scheduleListSave()
            return true
        }
    }

    private func gridKeyboardStep(for width: CGFloat) -> Int {
        max(1, Int((width - 32) / 126))
    }

    private func isItemSelected(_ item: Item) -> Bool {
        selectedItemIDs.contains(item.id)
    }

    /// Moves the selection within the displayed items (keyboard nav) and keeps
    /// the newly selected row/card visible.
    private func moveSelection(by delta: Int, extending: Bool = false) {
        guard !displayListRows.isEmpty else { return }
        let currentIndex = selectedDisplayIndex ?? displayListRows.firstIndex { $0.id == selectedItemID } ?? -1
        guard let newIndex = LibraryKeyboardNavigation.destination(
            from: currentIndex, by: delta, count: displayListRows.count
        ) else { return }
        let id = displayListRows[newIndex].id
        selectedItemID = id
        selectedDisplayIndex = newIndex
        if extending {
            let anchorID = selectionAnchorItemID ?? displayListRows[max(currentIndex, 0)].id
            selectionAnchorItemID = anchorID
            selectedItemIDs = selectionSet(from: anchorID, to: id)
        } else {
            selectionAnchorItemID = id
            selectedItemIDs = [id]
        }

        lastKeyboardScrollIndex = newIndex
        keyboardScrollTargetID = id
        prefetchNeighborCovers()
    }

    /// How many covers on each side of the cursor are warmed up in advance, so a
    /// window of 50 rows around the selection is already in memory.
    private static let coverPrefetchRadius = 25

    /// Loads the covers around the cursor into memory so the inspector image is
    /// already decoded by the time the selection reaches it.
    ///
    /// The window is built only once the cursor settles: reading 50 items out of
    /// SwiftData on every keypress would cost more on the main thread than the
    /// prefetching saves.
    private func prefetchNeighborCovers() {
        coverPrefetchTask?.cancel()
        coverPrefetchTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let index = selectedDisplayIndex else { return }

            let neighbours = CoverPrefetchWindow
                .indices(around: index, count: displayListRows.count, radius: Self.coverPrefetchRadius)
                .map { displayListRows[$0].id }
            let requests = models.items(neighbours, in: modelContext).map { ThumbnailRequest(item: $0) }
            guard !requests.isEmpty, !Task.isCancelled else { return }

            await ThumbnailCache.shared.prefetch(requests)
        }
    }

    private func refreshSelectedDisplayIndex() {
        guard let selectedItemID else {
            selectedDisplayIndex = nil
            lastKeyboardScrollIndex = nil
            selectedItemIDs.removeAll()
            selectionAnchorItemID = nil
            return
        }
        selectedDisplayIndex = displayListRows.firstIndex { $0.id == selectedItemID }
        guard selectedDisplayIndex != nil else {
            self.selectedItemID = nil
            selectedItemIDs.removeAll()
            selectionAnchorItemID = nil
            lastKeyboardScrollIndex = nil
            return
        }
        lastKeyboardScrollIndex = selectedDisplayIndex
        let visibleIDs = Set(displayListRows.map(\.id))
        selectedItemIDs.formIntersection(visibleIDs)
        if selectedItemIDs.isEmpty {
            selectedItemIDs = [selectedItemID]
        }
        prefetchNeighborCovers()
    }

    private func clickOverlay(for item: Item) -> some View {
        PrimaryClickOverlay { modifiers in
            selectItemFromPointer(item, modifiers: modifiers)
        } onDoubleClick: {
            openItem(item)
        }
    }

    private func selectItemFromPointer(_ item: Item, modifiers: NSEvent.ModifierFlags) {
        // Shift takes everything between the last click and this one, the way
        // Finder does. The anchor is where the run started, not where the
        // cursor happens to be.
        if modifiers.contains(.shift), let anchor = selectionAnchorItemID ?? selectedItemID {
            let order = displayListRows.map(\.id)
            if let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: item.id) {
                let range = from <= to ? from...to : to...from
                selectedItemIDs = Set(order[range])
                selectedItemID = item.id
                selectedDisplayIndex = to
                lastKeyboardScrollIndex = to
                prefetchNeighborCovers()
                return
            }
        }

        let isCommandClick = modifiers.contains(.command)
        if isCommandClick {
            if selectedItemIDs.contains(item.id) {
                selectedItemIDs.remove(item.id)
                if selectedItemID == item.id {
                    selectedItemID = selectedItemIDs.compactMap { id in displayListRows.first { $0.id == id } }.last?.id
                }
            } else {
                selectedItemIDs.insert(item.id)
                selectedItemID = item.id
                selectionAnchorItemID = selectionAnchorItemID ?? item.id
            }
        } else {
            selectedItemIDs = [item.id]
            selectedItemID = item.id
            selectionAnchorItemID = item.id
        }

        if selectedItemID == nil {
            selectedDisplayIndex = nil
            lastKeyboardScrollIndex = nil
        } else {
            selectedDisplayIndex = displayListRows.firstIndex { $0.id == selectedItemID }
            lastKeyboardScrollIndex = selectedDisplayIndex
            prefetchNeighborCovers()
        }
    }

    private func applyTableSelection(_ ids: Set<UUID>, primaryID: UUID?) {
        selectedItemIDs = ids
        selectedItemID = primaryID
        selectionAnchorItemID = primaryID
        selectedDisplayIndex = primaryID.flatMap { id in
            displayListRows.firstIndex { $0.id == id }
        }
        lastKeyboardScrollIndex = selectedDisplayIndex
        if primaryID != nil {
            prefetchNeighborCovers()
        }
    }

    private func performTableAction(_ action: LibraryTableAction) {
        switch action {
        case .sort(let key):
            applySort(key)
        case .setSort(let key, let ascending):
            // The header has already decided which way; this is not a toggle.
            sortKey = key
            sortAscending = ascending
        case .toggleColumn(let key):
            toggleColumn(key)
        case .startSlideshow(let id):
            if let item = models.item(id, in: modelContext) { startSlideshow(item) }
        case .open(let id):
            if let item = models.item(id, in: modelContext) { openItem(item) }
        case .delete(let ids):
            deleteItems(books(ids), trashFiles: false)
        case .trash(let ids):
            deleteItems(books(ids), trashFiles: true)
        case .setRating(let ids, let rating):
            setRating(rating, for: books(ids))
        case .setBookType(let ids, let type):
            setBookType(type, for: books(ids))
        case .toggleUnread(let ids):
            toggleUnread(for: books(ids))
        case .revealInFinder(let id):
            if let item = models.item(id, in: modelContext) { revealInFinder(item) }
        case .moveFile(let id):
            if let item = models.item(id, in: modelContext) { moveItemFile(item) }
        case .renameFile(let id):
            if let item = models.item(id, in: modelContext) { renameItemFile(item) }
        case .editCover(let id):
            guard models.item(id, in: modelContext) != nil else { return }
            selectedItemID = id
            selectedItemIDs = [id]
            selectionAnchorItemID = id
            showCoverEditor = true
        case .reassignFile(let id):
            if let item = models.item(id, in: modelContext) { reassignItemFile(item) }
        }
    }

    private func selectionSet(from anchorID: UUID, to targetID: UUID) -> Set<UUID> {
        guard let anchorIndex = displayListRows.firstIndex(where: { $0.id == anchorID }),
              let targetIndex = displayListRows.firstIndex(where: { $0.id == targetID }) else {
            return [targetID]
        }
        let bounds = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
        return Set(displayListRows[bounds].map(\.id))
    }

    private struct SplitViewAutosave: NSViewRepresentable {
        let name: String

        func makeNSView(context: Context) -> AutosaveHostView {
            let view = AutosaveHostView()
            view.autosaveName = name
            return view
        }

        func updateNSView(_ nsView: AutosaveHostView, context: Context) {
            nsView.autosaveName = name
            nsView.installAutosaveName()
        }

        final class AutosaveHostView: NSView {
            var autosaveName = ""

            override func viewDidMoveToSuperview() {
                super.viewDidMoveToSuperview()
                installAutosaveName()
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                installAutosaveName()
            }

            func installAutosaveName() {
                guard !autosaveName.isEmpty else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          let splitView = self.enclosingSplitView() else {
                        return
                    }
                    splitView.autosaveName = NSSplitView.AutosaveName(self.autosaveName)
                }
            }

            private func enclosingSplitView() -> NSSplitView? {
                var view = superview
                while let current = view {
                    if let splitView = current as? NSSplitView {
                        return splitView
                    }
                    view = current.superview
                }
                return nil
            }
        }
    }

    /// Toggles direction when re-selecting the current key, else switches key.
    private func applySort(_ key: ItemSortKey) {
        if sortKey == key {
            sortAscending.toggle()
        } else {
            sortKey = key
            sortAscending = true
        }
    }

    // MARK: - Drag and Drop Handlers (batch queue)
    private func handleFileDrop(providers: [NSItemProvider], targetShelfID: UUID? = nil) {
        Task { @MainActor in
            // Everything that has to ask the file system happens first and off
            // this actor: the providers hand over their URLs, and each file is
            // asked once whether it exists, what it is, and for the bookmark
            // that keeps access to it. A share answers slowly, and none of it
            // needs the main actor.
            let clock = ContinuousClock()
            let began = clock.now
            var mark = began
            func elapsed(_ stage: String) {
                let now = clock.now
                DropPerformanceLog.stage(stage, took: mark.duration(to: now), since: began.duration(to: now))
                mark = now
            }

            let urls = await DroppedFileProviderLoader.urls(from: providers)
            elapsed("providers")
            let facts = await DroppedFilePreflight.inspect(urls: urls)
            elapsed("preflight")

            dropQueueRemaining = facts.count
            var lastAddedID: UUID?
            var registered: [Item] = []
            var pageCounts: [DroppedFilePageCountRequest] = []
            // The index is the projection's, already built. Only a drop that
            // beats the first projection has to pay for one.
            if registrationIndex.isEmpty {
                // From the context rather than the query, for the same reason:
                // a drop arriving before the first projection must still be
                // checked against books that are already there.
                let stored = (try? modelContext.fetch(FetchDescriptor<Item>())) ?? []
                if !stored.isEmpty {
                    registrationIndex.replace(
                        models: Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                        snapshots: []
                    )
                }
            }
            var volumesByPath = Dictionary(
                ((try? modelContext.fetch(FetchDescriptor<Volume>())) ?? []).map { ($0.lastKnownPath, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            let registrar = libraryRegistrar
            // Once for the drop, not once per file: this is a query against the
            // store, and a drop may be thousands of files long.
            let targetShelf = registrar.shelf(withID: targetShelfID)

            for (position, fact) in facts.enumerated() {
                guard let kind = registrar.kind(for: fact) else {
                    dropQueueRemaining -= 1
                    continue
                }

                let outcome = registrar.register(
                    fact: fact,
                    kind: kind,
                    targetShelf: targetShelf,
                    index: registrationIndex,
                    volumesByPath: &volumesByPath
                )
                if outcome.isNew { lastAddedID = outcome.itemID }
                if let item = registrationIndex.item(withID: outcome.itemID) { registered.append(item) }
                if let request = outcome.pageCount { pageCounts.append(request) }

                // The counter is a reassurance, not a readout, and every change
                // to it redraws. Moving it in steps — and yielding with it — is
                // what leaves the cursor's own animation a share of the actor it
                // is drawn on.
                if position.isMultiple(of: Self.dropProgressStride) || position == facts.count - 1 {
                    dropQueueRemaining = facts.count - position - 1
                    await Task.yield()
                }
            }
            dropQueueRemaining = 0
            elapsed("register \(facts.count)")

            BookmarkVault.shared.savePendingChanges()
            elapsed("bookmarks")
            do {
                try modelContext.save()
            } catch {
                DropPerformanceLog.note("save FAILED: \(error)")
            }
            elapsed("save")

            // Folded here, from the books in hand. The save notification cannot
            // be relied on for this: it arrives from a context that is not this
            // one and carries no identifiers, so nothing downstream ever learns
            // which books were added. Waiting for the library to be read back
            // instead is what left a drop invisible — under a running sync that
            // read never finishes.
            if !registered.isEmpty {
                for item in registered {
                    pendingInsertedItemIDs.insert(item.id)
                    models.remember(item)
                }
                // Which shelf holds what is a second thing the list is built
                // from, and dropping onto a shelf changes it. Left to be read
                // back, the books arrived in the library and not on the shelf
                // they were dropped on — which is where they were being looked
                // for.
                addToShelfSnapshot(registered.map(\.id), shelfID: targetShelfID)
                ownStructureRevision &+= 1
                libraryGeneration &+= 1
                scheduleLibraryRefresh()
            }
            if let lastAddedID {
                selection.selectRegisteredItem(lastAddedID)
            }

            // Counting pages means reading every archive, so it follows the
            // books into the window rather than holding them back.
            guard !pageCounts.isEmpty else { return }
            let updates = await DroppedFilePageCounter.count(pageCounts)
            elapsed("pages \(pageCounts.count)")
            for update in updates {
                registrar.apply(update, index: registrationIndex)
            }
            commitEdits(to: updates.compactMap { registrationIndex.item(withID: $0.itemID) })
        }
    }

    /// Registering a file is the same work wherever it is asked for — a drop, or
    /// the command line — so the view holds no copy of it. What it supplies is
    /// the settings it is done under, which it is already watching for changes.
    private var libraryRegistrar: LibraryRegistrar {
        LibraryRegistrar(
            context: modelContext,
            vault: .shared,
            settings: LibraryRegistrar.Settings(
                renameFormat: customRenameFormat,
                typeNames: typeNames,
                helperExtensions: LibraryRegistrar.Settings.extensions(in: helperExtensionsList)
            )
        )
    }

    private func currentStaticShelfID() -> UUID? {
        guard case .shelf(let shelfID) = sidebarSelection,
              shelves.contains(where: { $0.id == shelfID && $0.type == 0 }) else {
            return nil
        }
        return shelfID
    }







    private func runMaintenanceAction(_ action: MaintenanceAction) {
        switch action {
        case .manageVolumes:
            showVolumeManager = true
        case .importXMLLibrary:
            importXMLLibrary()
        case .migrateLegacyThumbnails:
            migrateLegacyThumbnails()
        case .repairThumbnails:
            repairThumbnails()
        case .repairEmptyTitles:
            repairEmptyTitles()
        }
    }

    // MARK: - Library Import & Merge Action with Progress Tracking
    private func importXMLLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.xml, .propertyList]
        panel.title = "Stackroom Library.xml をマージインポート"

        if panel.runModal() == .OK, let url = panel.url {
            // Under the App Sandbox the legacy thumbnails folder must be granted
            // explicitly. Ask once here (cancel = import without thumbnails).
            let legacyAssetsRoot = askForLegacyAssetsFolder()

            isImporting = true
            importMessage = "ライブラリXMLを展開しています..."
            totalBooks = 0
            processedBooks = 0
            totalPlaylists = 0
            processedPlaylists = 0

            Task {
                let container = modelContext.container
                let importer = LibraryImporter(modelContainer: container)

                do {
                    let results = try await importer.importLibrary(from: url, legacyAssetsRoot: legacyAssetsRoot) { pBooks, tBooks, pPlays, tPlays in
                        // Real-time detailed counts update callback!
                        self.totalBooks = tBooks
                        self.processedBooks = pBooks
                        self.totalPlaylists = tPlays
                        self.processedPlaylists = pPlays
                        if pPlays > 0 {
                            self.importMessage = "シェルフをインポート中..."
                        } else if pBooks > 0 {
                            self.importMessage = "書籍とサムネイル画像をインポート中..."
                        }
                    }

                    await MainActor.run {
                        self.importMessage = "マージインポートが完了しました！\n\nマージ処理件数:\n・新しく追加された本: \(results.booksCount)冊\n・追加されたシェルフ: \(results.playlistsCount)個"
                        self.isImporting = false
                        self.showImportResult = true
                    }
                } catch {
                    await MainActor.run {
                        self.importMessage = "インポートに失敗しました:\n\(error.localizedDescription)"
                        self.isImporting = false
                        self.showImportResult = true
                    }
                }
            }
        }
    }

    /// Asks the user to select the legacy "Stackroom Library" thumbnails folder
    /// so the sandboxed app can migrate `[ID]/thumbnail.jpg` assets.
    /// Returns nil when the user cancels (= skip thumbnail migration).
    private func askForLegacyAssetsFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Stackroomサムネイルフォルダの選択"
        panel.message = "表紙サムネイルを移行するには、Stackroomの「Stackroom Library」フォルダを選択してください。（キャンセルするとサムネイルなしでインポートします）"
        panel.prompt = "このフォルダを移行"
        // The real (non-container) legacy location as the starting point
        panel.directoryURL = URL(fileURLWithPath: "/Users/\(NSUserName())/Library/Application Support/Stackroom")

        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// Bulk-copies legacy `[ID]/thumbnail.jpg` assets into the app's thumbnail
    /// cache for ALL items with a legacy ID (works for already-imported items,
    /// unlike the copy that runs during XML import).
    private func migrateLegacyThumbnails() {
        guard let root = askForLegacyAssetsFolder() else { return }

        // Snapshot (legacyID, itemID) pairs so the background task doesn't touch models
        let pairs: [(legacyID: Int, itemID: UUID)] = storedItems().compactMap { item in
            item.legacyID.map { ($0, item.id) }
        }

        isImporting = true
        importMessage = "サムネイル画像を移行しています..."
        totalBooks = pairs.count
        processedBooks = 0
        totalPlaylists = 0
        processedPlaylists = 0

        Task.detached(priority: .userInitiated) {
            let scoped = root.startAccessingSecurityScopedResource()
            defer {
                if scoped { root.stopAccessingSecurityScopedResource() }
            }

            let cacheDir = ThumbnailCache.diskCacheDirectory
            let fileManager = FileManager.default
            var copied = 0
            var missing = 0
            var copiedIDs: Set<UUID> = []

            for (index, pair) in pairs.enumerated() {
                let source = root.appendingPathComponent("\(pair.legacyID)/thumbnail.jpg")
                let destination = cacheDir.appendingPathComponent("\(pair.itemID.uuidString).jpg")

                if fileManager.fileExists(atPath: destination.path) {
                    // already migrated
                } else if fileManager.fileExists(atPath: source.path) {
                    try? fileManager.copyItem(at: source, to: destination)
                    copied += 1
                    copiedIDs.insert(pair.itemID)
                } else {
                    missing += 1
                }

                if index % 200 == 0 {
                    let current = index
                    await MainActor.run {
                        self.processedBooks = current
                    }
                }
            }

            let copiedCount = copied
            let missingCount = missing
            let changedIDs = copiedIDs
            await ThumbnailCache.shared.invalidate(itemIDs: changedIDs)
            await MainActor.run {
                self.isImporting = false
                self.importMessage = "サムネイル移行が完了しました。\n\n・コピーした画像: \(copiedCount)件\n・旧アセットが見つからない本: \(missingCount)件"
                self.showImportResult = true
                NotificationCenter.default.post(name: .coverDidChange, object: changedIDs)
            }
        }
    }

    /// Generates the covers that are missing, and re-picks the ones that look like
    /// the wrong page — landscape (a spread) or monochrome (an inside page). A
    /// thumbnail that is already a good portrait cover is left alone, so browsing a
    /// large library is not what fills the cache, one archive at a time.
    private func repairThumbnails() {
        let items = storedItems()
        isImporting = true
        importMessage = "サムネイルを検査しています..."
        totalBooks = items.count
        processedBooks = 0
        totalPlaylists = 0
        processedPlaylists = 0

        Task {
            let cacheDir = ThumbnailCache.diskCacheDirectory
            let itemIDs = items.map(\.id)

            // The record of what generation has already concluded, kept in its own
            // table and read by nothing else.
            let store = CoverExtractionStore(modelContainer: modelContext.container)
            await store.importLegacyLogs()
            let archiveItemIDs = Set(items.lazy.filter {
                ArchiveReader.handles(URL(fileURLWithPath: $0.relativePath))
            }.map(\.id))
            let alreadyAttempted = await store.attemptedItemIDs(archiveItemIDs: archiveItemIDs)

            let scanResult = await Task.detached(priority: .userInitiated) {
                await Self.scanThumbnailRepairTargets(
                    itemIDs: itemIDs,
                    cacheDir: cacheDir,
                    alreadyAttempted: alreadyAttempted
                )
            }.value

            let targetIDs = Set(scanResult.itemIDs)
            let targetItems = items.filter { targetIDs.contains($0.id) }
            let healthyThumbnails = items.count - targetItems.count
            totalBooks = targetItems.count
            processedBooks = 0

            // Capture what the workers need while still on the main actor: the
            // SwiftData models cannot be read from the tasks doing the extraction.
            let requests = targetItems.map { ThumbnailRequest(item: $0) }

            let outcome = await ThumbnailCache.generateThumbnails(for: requests) { completed in
                processedBooks = completed
            }

            // Every book this run touched is now settled, whatever came of it, so
            // the next run starts from what is on record instead of opening the
            // same archives again.
            await store.record(outcome, archiveItemIDs: archiveItemIDs)
            await store.prune(keeping: Set(itemIDs))

            // Items whose cover failed to load earlier in the session are
            // remembered as having none; clear that so the reload below picks up
            // what was just generated for them.
            let generatedIDs = Set(outcome.generated)
            await ThumbnailCache.shared.invalidate(itemIDs: generatedIDs)

            isImporting = false
            processedBooks = totalBooks
            importMessage = "サムネイルの一括生成が完了しました。\n\n・対象外（処理済み・問題なし）: \(healthyThumbnails)件\n・未生成: \(scanResult.missingCount)件\n・モノクロ: \(scanResult.monochromeCount)件\n・横長（ゴミ画像疑い）: \(scanResult.landscapeCount)件\n・生成した画像: \(outcome.generated.count)件\n・使える表紙が無い: \(outcome.withoutCover.count)件\n・ファイルを開けず（未接続など）: \(outcome.unreachable.count)件"
            showImportResult = true
            NotificationCenter.default.post(name: .coverDidChange, object: generatedIDs)
        }
    }

    nonisolated private static func scanThumbnailRepairTargets(
        itemIDs: [UUID],
        cacheDir: URL,
        alreadyAttempted: Set<UUID>
    ) async -> ThumbnailRepairScanResult {
        guard !itemIDs.isEmpty else { return ThumbnailRepairScanResult() }

        let workerCount = max(1, ProcessInfo.processInfo.activeProcessorCount)
        let chunkSize = max(100, itemIDs.count / max(1, workerCount * 2))

        return await withTaskGroup(of: ThumbnailRepairScanResult.self) { group in
            for start in stride(from: 0, to: itemIDs.count, by: chunkSize) {
                let end = min(start + chunkSize, itemIDs.count)
                let chunk = Array(itemIDs[start..<end])
                group.addTask(priority: .utility) {
                    var result = ThumbnailRepairScanResult()
                    for itemID in chunk {
                        // Attempted once, left alone from then on: a second pass
                        // would re-read the archive to reach the answer already on
                        // record.
                        guard !alreadyAttempted.contains(itemID) else { continue }

                        let thumbURL = cacheDir.appendingPathComponent("\(itemID.uuidString).jpg")
                        guard let reasons = thumbnailRepairReasons(at: thumbURL) else { continue }
                        result.itemIDs.append(itemID)
                        if reasons.isMonochrome {
                            result.monochromeCount += 1
                        }
                        if reasons.isLandscape {
                            result.landscapeCount += 1
                        }
                        if reasons.isMissing {
                            result.missingCount += 1
                        }
                    }
                    return result
                }
            }

            var merged = ThumbnailRepairScanResult()
            for await result in group {
                merged = merged.merged(with: result)
            }
            return merged
        }
    }

    /// Why a cover has to be generated, or nil to leave the thumbnail alone.
    ///
    /// Only asked about books generation has not been run against yet — see
    /// `CoverExtractionRecord` for why it is asked once and not again. A landscape
    /// thumbnail is usually a spread picked by mistake, and a monochrome one
    /// usually an inside page rather than the cover; a good portrait cover is left
    /// as it is.
    nonisolated static func thumbnailRepairReasons(
        at thumbURL: URL
    ) -> (isMonochrome: Bool, isLandscape: Bool, isMissing: Bool)? {
        // Nothing there yet, an empty file from an interrupted write, or an image
        // that cannot be read back: generate it.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: thumbURL.path),
              let byteSize = attributes[.size] as? Int,
              byteSize > 0,
              let size = CoverSelector.imagePixelSize(at: thumbURL) else {
            return (isMonochrome: false, isLandscape: false, isMissing: true)
        }

        if size.width > size.height {
            return (isMonochrome: false, isLandscape: true, isMissing: false)
        }

        if CoverSelector.imageIsMonochrome(at: thumbURL) {
            return (isMonochrome: true, isLandscape: false, isMissing: false)
        }

        return nil
    }

    /// Fills empty display metadata by parsing the file name with the
    /// customizable format. Falls back to the classic
    /// 「(ジャンル)[作者名]タイトル.zip」 naming convention.
    private func repairEmptyTitles() {
        var updated: [Item] = []

        for item in storedItems() {
            guard item.title.trimmingCharacters(in: .whitespaces).isEmpty else { continue }

            let fileName = (item.relativePath as NSString).lastPathComponent
            let parsed = FileNameParser.parse(fileName: fileName, format: customRenameFormat)

            // Never leave the title empty: fall back to the bare file name
            let newTitle = parsed.title.isEmpty
                ? (fileName as NSString).deletingPathExtension
                : parsed.title
            guard !newTitle.isEmpty else { continue }

            item.title = newTitle
            if item.author.isEmpty { item.author = parsed.author }
            if item.genre.isEmpty { item.genre = parsed.genre }
            if item.relation.isEmpty { item.relation = parsed.relation }
            if item.keywordA.isEmpty { item.keywordA = parsed.keywordA }
            if item.keywordB.isEmpty { item.keywordB = parsed.keywordB }
            if let parsedBookType = libraryRegistrar.bookTypeIndex(for: parsed.type) {
                item.bookType = parsedBookType
            }
            updated.append(item)
        }

        commitEdits(to: updated)
        importMessage = "タイトルの補完が完了しました。\n\n・ファイル名から補完した本: \(updated.count)件"
        showImportResult = true
    }

    // MARK: - Item Context Menu (right-click, classic Stackroom)

    /// The books an identifier list stands for, in the order they are shown.
    private func books(_ ids: [UUID]) -> [Item] {
        let wanted = Set(ids)
        return models.items(displayListRows.map(\.id).filter(wanted.contains), in: modelContext)
    }

    /// The books a context menu acts on: the selection when the click landed
    /// inside it, and otherwise the one book clicked.
    private func contextTargets(for item: Item) -> [Item] {
        let ids = Set(LibraryContextTarget.ids(clicked: item.id, selection: selectedItemIDs))
        guard ids.count > 1 else { return [item] }
        return books(Array(ids))
    }

    /// Shows edited books as they now are, then saves them.
    ///
    /// In that order: the save is what iCloud picks up, and nobody should wait
    /// on either to see the star they just clicked.
    @discardableResult
    private func commitEdits(to items: [Item]) -> Bool {
        showEdits(to: items)
        do {
            try modelContext.save()
            return true
        } catch {
            openErrorMessage = "属性情報を保存できませんでした。\n\n\(error.localizedDescription)"
            return false
        }
    }

    /// Puts edits on screen without waiting for the store.
    private func showEdits(to items: [Item]) {
        // The inspector commits its draft on the way out, which may be because
        // the book was deleted. Reading anything of a deleted model traps.
        let edits = items
            .filter { $0.modelContext != nil && !$0.isDeleted }
            .map { LibraryItemSnapshot($0) }
        guard !edits.isEmpty else { return }
        if libraryReads.isReading {
            editedDuringRead.formUnion(edits.map(\.id))
        }
        LibraryEditPatch.apply(edits, to: &projectionItems, indices: projectionIndices)
        LibraryEditPatch.apply(edits, to: &displayListRows)
        displayListGeneration &+= 1
        projectionRevision &+= 1

        // The rows are right already. What follows from the edit — the sort
        // order, the filters, the counts in the sidebar — is worked out off the
        // main actor.
        editProjectionTask?.cancel()
        editProjectionTask = Task { @MainActor in
            guard snapshotGeneration != 0 else { return }
            _ = try? await projectAndShow()
        }
    }

    private func setRating(_ rating: Int, for items: [Item]) {
        let changed = items.filter { $0.rating != rating }
        guard !changed.isEmpty else { return }
        for item in changed { item.rating = rating }
        commitEdits(to: changed)
    }

    private func setBookType(_ type: Int, for items: [Item]) {
        let changed = items.filter { $0.bookType != type }
        guard !changed.isEmpty else { return }
        for item in changed { item.bookType = type }
        commitEdits(to: changed)
    }

    /// Marks them all read, or all unread.
    ///
    /// Toggling each one separately would leave a mixed selection mixed, only
    /// the other way round, which is not what anyone means by it. The majority
    /// decides, so the menu always changes something.
    private func toggleUnread(for items: [Item]) {
        guard !items.isEmpty else { return }
        let markUnread = LibraryUnreadToggle.marksUnread(
            unreadCount: items.filter(\.isUnread).count,
            total: items.count
        )
        let changed = items.filter { $0.isUnread != markUnread }
        guard !changed.isEmpty else { return }
        for item in changed { item.isUnread = markUnread }
        commitEdits(to: changed)
    }

    /// Deletes several at once, taking their files to the Trash first when asked.
    private func deleteItems(_ items: [Item], trashFiles: Bool) {
        guard !items.isEmpty else { return }
        guard trashFiles else {
            deleteItemsFromLibrary(items)
            return
        }

        let resolved = items.compactMap { item -> (Item, ResolvedItemFile)? in
            ItemFileAccess.resolve(item: item).map { (item, $0) }
        }
        guard !resolved.isEmpty else {
            showMissingFileAlert = true
            return
        }

        isPerformingFileOperation = true
        let urls = resolved.map { ($0.0.id, $0.1.url) }
        Task {
            let failures = await Task.detached(priority: .userInitiated) {
                var failed: [UUID] = []
                for (id, url) in urls {
                    do {
                        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    } catch {
                        failed.append(id)
                    }
                }
                return Set(failed)
            }.value
            for (_, access) in resolved { access.release() }
            isPerformingFileOperation = false

            let trashed = resolved.map(\.0).filter { !failures.contains($0.id) }
            if !trashed.isEmpty { deleteItemsFromLibrary(trashed) }
            if !failures.isEmpty {
                openErrorMessage = "\(failures.count.formatted())件のファイルをゴミ箱に移動できませんでした。\n\n該当する書籍はライブラリに残しています。"
            }
        }
    }

    @ViewBuilder
    private func itemContextMenu(_ item: Item) -> some View {
        let targets = contextTargets(for: item)

        if targets.count > 1 {
            // Several books in hand: only what applies to all of them. Opening
            // one, renaming one, editing one cover are about a single book, and
            // leaving them here would only raise the question of which.
            Text("\(targets.count.formatted())件を選択中")
            Divider()
            Button("削除") { deleteItems(targets, trashFiles: false) }
            Button("ゴミ箱に入れる...") { deleteItems(targets, trashFiles: true) }
            Divider()
            ratingMenu(for: targets)
            bookTypeMenu(for: targets)
            Button("未読チェック") { toggleUnread(for: targets) }
        } else {
            singleItemContextMenu(item, targets: targets)
        }
    }

    @ViewBuilder
    private func ratingMenu(for targets: [Item]) -> some View {
        Menu("レート") {
            Button("なし") { setRating(0, for: targets) }
            ForEach(1...5, id: \.self) { rating in
                Button(String(repeating: "★", count: rating)) { setRating(rating, for: targets) }
            }
        }
    }

    @ViewBuilder
    private func bookTypeMenu(for targets: [Item]) -> some View {
        Menu("種類") {
            ForEach(0..<BookTypeInfo.count, id: \.self) { index in
                Button(typeNames[index]) { setBookType(index, for: targets) }
            }
        }
    }

    @ViewBuilder
    private func singleItemContextMenu(_ item: Item, targets: [Item]) -> some View {
        Button("スライドショー") { startSlideshow(item) }
        Button("このヘルパーで開く") { openItem(item) }

        Divider()

        Button("削除") { deleteItems(targets, trashFiles: false) }
        Button("ゴミ箱に入れる...") { deleteItems(targets, trashFiles: true) }

        ratingMenu(for: targets)
        bookTypeMenu(for: targets)
        Button("未読チェック") { toggleUnread(for: targets) }

        Divider()

        Button("Finderで表示") { revealInFinder(item) }
        Button("ファイルを移動...") { moveItemFile(item) }
        Button("ファイルをリネーム...") { renameItemFile(item) }
        Button("表紙を編集...") {
            selectedItemID = item.id
            selectedItemIDs = [item.id]
            selectionAnchorItemID = item.id
            showCoverEditor = true
        }
        Button("ファイルを再指定...") { reassignItemFile(item) }

        Divider()

        Menu("並び替え") {
            ForEach(ItemSortKey.allCases) { key in
                Button {
                    applySort(key)
                } label: {
                    if sortKey == key {
                        Label(key.label, systemImage: sortAscending ? "chevron.up" : "chevron.down")
                    } else {
                        Text(key.label)
                    }
                }
            }
        }
    }

    // MARK: - File Operations (move / rename / reassign / trash)

    private func selectedItemsForAction() -> [Item] {
        let selectedIDs = selectedItemIDs.isEmpty
            ? Set(selectedItemID.map { [$0] } ?? [])
            : selectedItemIDs
        return books(Array(selectedIDs))
    }

    /// What a press of delete is about to do, held until it is confirmed.
    ///
    /// A keystroke carries no second thought of its own — the hand is already
    /// moving — so the question is asked before anything goes. The menu and the
    /// context menu are deliberate acts and keep their own behaviour.
    struct PendingDeletion: Identifiable {
        let id = UUID()
        let itemIDs: [UUID]
        /// The shelf to take them off, or nil to delete them from the library.
        let shelfID: UUID?

        var prompt: String {
            let count = itemIDs.count.formatted()
            return shelfID == nil
                ? "\(count)件をライブラリから削除しますか？"
                : "\(count)件をこのシェルフから外しますか？"
        }

        var explanation: String {
            shelfID == nil
                ? "書籍の情報がライブラリから削除されます。ファイル自体は残ります。"
                : "シェルフから外れるだけで、ライブラリには残ります。"
        }

        var confirmTitle: String { shelfID == nil ? "削除" : "外す" }
    }

    private func deleteSelectedItemsFromKeyboard() {
        let items = selectedItemsForAction()
        guard !items.isEmpty else { return }

        if case .shelf(let shelfID) = sidebarSelection,
           shelves.contains(where: { $0.id == shelfID && $0.type == 0 }) {
            pendingDeletion = PendingDeletion(itemIDs: items.map(\.id), shelfID: shelfID)
        } else {
            pendingDeletion = PendingDeletion(itemIDs: items.map(\.id), shelfID: nil)
        }
    }

    /// Carries out what was asked for, against the books that are still there.
    private func performPendingDeletion(_ deletion: PendingDeletion) {
        let items = books(deletion.itemIDs)
        guard !items.isEmpty else { return }

        if let shelfID = deletion.shelfID,
           let shelf = shelves.first(where: { $0.id == shelfID && $0.type == 0 }) {
            remove(items, from: shelf)
        } else {
            deleteItemsFromLibrary(items)
        }
    }

    private func remove(_ items: [Item], from shelf: Shelf) {
        let ids = Set(items.map(\.id))
        shelf.items = (shelf.items ?? []).filter { !ids.contains($0.id) }
        removeFromShelfSnapshot(ids, shelfID: shelf.id)
        clearSelection(afterRemoving: ids)
        // Taken off this shelf, not out of the library: the rows go because the
        // shelf is what is being looked at.
        if case .shelf = sidebarSelection {
            takeOutOfView(ids)
        }
        try? modelContext.save()
    }

    private func deleteItemsFromLibrary(_ items: [Item]) {
        let ids = Set(items.map(\.id))
        // The rows go first. Saving, and the sync that follows it, take as long
        // as they take; a person who pressed delete should not have to wonder
        // whether it happened.
        clearSelection(afterRemoving: ids)
        takeOutOfView(ids)

        for item in items {
            modelContext.delete(item)
        }
        selfRemovedItemCount += items.count
        try? modelContext.save()
    }

    /// Records on the shelf's own snapshot that these books are now on it.
    ///
    /// The shelf membership the list filters by is a value copy, taken when the
    /// library was last read. Adding to the shelf in the store does not change
    /// that copy, and reading it back takes a round trip the person is waiting
    /// through — so it is amended here, where what changed is known.
    private func addToShelfSnapshot(_ itemIDs: [UUID], shelfID: UUID?) {
        amendShelfSnapshot(shelfID) { $0.adding(itemIDs) }
    }

    /// Records that these books have left the shelf, for the same reason.
    private func removeFromShelfSnapshot(_ itemIDs: Set<UUID>, shelfID: UUID?) {
        amendShelfSnapshot(shelfID) { $0.removing(itemIDs) }
    }

    private func amendShelfSnapshot(
        _ shelfID: UUID?,
        _ amend: (LibraryShelfSnapshot) -> LibraryShelfSnapshot
    ) {
        guard let shelfID,
              let position = projectionShelves.firstIndex(where: { $0.id == shelfID }) else { return }
        projectionShelves[position] = amend(projectionShelves[position])
        projectionRevision &+= 1
        ownStructureRevision &+= 1
    }

    /// Takes books out of what is on screen, without waiting for the store.
    ///
    /// Everything here is value snapshots and dictionaries this view owns, so it
    /// is immediate. The store catches up on its own schedule, and the next rebuild
    /// agrees with what is already shown.
    private func takeOutOfView(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }

        editedDuringRead.subtract(ids)
        projectionRevision &+= 1
        ownStructureRevision &+= 1
        projectionItems.removeAll { ids.contains($0.id) }
        displayListRows.removeAll { ids.contains($0.id) }
        displayListGeneration &+= 1

        var rebuiltIndices: [UUID: Int] = [:]
        rebuiltIndices.reserveCapacity(projectionItems.count)
        for (position, item) in projectionItems.enumerated() {
            rebuiltIndices[item.id] = position
        }
        projectionIndices = rebuiltIndices

        for id in ids {
            registrationIndex.remove(id)
        }
        models.forget(ids)
        libraryItemCount = max(0, libraryItemCount - ids.count)
    }

    private func clearSelection(afterRemoving removedIDs: Set<UUID>) {
        selectedItemIDs.subtract(removedIDs)
        if let selectedItemID, removedIDs.contains(selectedItemID) {
            self.selectedItemID = selectedItemIDs.compactMap { id in displayListRows.first { $0.id == id } }.first?.id
        }
        if let selectionAnchorItemID, removedIDs.contains(selectionAnchorItemID) {
            self.selectionAnchorItemID = selectedItemID
        }
    }

    /// Deletes an item from the library. When trashFile is true the actual
    /// file is also moved to the Trash.
    private func deleteItem(_ item: Item, trashFile: Bool) {
        guard trashFile else {
            deleteItemModel(item)
            return
        }

        guard let resolved = ItemFileAccess.resolve(item: item) else {
            showMissingFileAlert = true
            return
        }
        isPerformingFileOperation = true
        let fileURL = resolved.url
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                do {
                    try FileManager.default.trashItem(at: fileURL, resultingItemURL: nil)
                    return FileOperationOutcome.success
                } catch {
                    return FileOperationOutcome.failure(error)
                }
            }.value
            resolved.release()
            isPerformingFileOperation = false
            guard outcome.succeeded else {
                openErrorMessage = "ファイルをゴミ箱に移動できませんでした。\n\n\(outcome.errorDescription ?? "不明なエラー")"
                return
            }
            deleteItemModel(item)
        }
    }

    private func deleteItemModel(_ item: Item) {
        clearSelection(afterRemoving: [item.id])
        takeOutOfView([item.id])
        modelContext.delete(item)
        selfRemovedItemCount += 1
        try? modelContext.save()
    }

    /// Moves the item's file into a user-selected folder, updating its
    /// volume / relative path / bookmark.
    private func moveItemFile(_ item: Item) {
        guard let resolved = ItemFileAccess.resolve(item: item) else {
            showMissingFileAlert = true
            return
        }
        let sourceURL = resolved.url

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "移動先フォルダを選択"
        panel.prompt = "ここへ移動"

        guard panel.runModal() == .OK, let destDir = panel.url else {
            resolved.release()
            return
        }
        let scoped = destDir.startAccessingSecurityScopedResource()

        let destURL = destDir.appendingPathComponent(sourceURL.lastPathComponent)
        isPerformingFileOperation = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                do {
                    try FileManager.default.moveItem(at: sourceURL, to: destURL)
                    return FileOperationOutcome.success
                } catch {
                    return FileOperationOutcome.failure(error)
                }
            }.value
            resolved.release()
            isPerformingFileOperation = false
            guard outcome.succeeded else {
                if scoped { destDir.stopAccessingSecurityScopedResource() }
                openErrorMessage = "ファイルを移動できませんでした。\n\n\(outcome.errorDescription ?? "不明なエラー")"
                return
            }
            updateItemLocation(item, to: destURL)
            if scoped { destDir.stopAccessingSecurityScopedResource() }
        }
    }

    /// Renames the item's file on disk (keeping it in the same folder).
    private func renameItemFile(_ item: Item) {
        guard let resolved = ItemFileAccess.resolve(item: item) else {
            showMissingFileAlert = true
            return
        }
        let sourceURL = resolved.url

        let currentName = sourceURL.lastPathComponent
        guard let newName = promptForText(
            title: "ファイルをリネーム",
            message: "新しいファイル名を入力してください。",
            defaultValue: currentName
        )?.trimmingCharacters(in: .whitespaces), !newName.isEmpty, newName != currentName else {
            resolved.release()
            return
        }

        let destURL = sourceURL.deletingLastPathComponent().appendingPathComponent(newName)
        isPerformingFileOperation = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                do {
                    try FileManager.default.moveItem(at: sourceURL, to: destURL)
                    return FileOperationOutcome.success
                } catch {
                    return FileOperationOutcome.failure(error)
                }
            }.value
            isPerformingFileOperation = false
            guard outcome.succeeded else {
                resolved.release()
                openErrorMessage = "ファイル名を変更できませんでした。\n\n\(outcome.errorDescription ?? "不明なエラー")"
                return
            }
            updateItemLocation(item, to: destURL)
            resolved.release()
        }
    }

    /// Re-points the item at a different file/folder the user selects
    /// (「ファイルを再指定...」), e.g. when the original was moved manually.
    private func reassignItemFile(_ item: Item) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "この本に対応するファイルを選択"
        panel.prompt = "再指定"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        updateItemLocation(item, to: url)
    }

    /// Updates an item's volume / relative path / security-scoped bookmark to
    /// point at `url`. The caller must hold security-scoped access to `url`.
    private func updateItemLocation(_ item: Item, to url: URL) {
        let (volumePath, volumeName, relativePath) = PathParser.split(url.path)

        let volFetch = FetchDescriptor<Volume>(predicate: #Predicate { $0.lastKnownPath == volumePath })
        let volume: Volume
        if let existingVol = try? modelContext.fetch(volFetch).first {
            volume = existingVol
        } else {
            let newVol = Volume(name: volumeName, lastKnownPath: volumePath)
            modelContext.insert(newVol)
            volume = newVol
        }

        item.volume = volume
        item.relativePath = relativePath
        if let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            BookmarkVault.shared.setBookmark(bookmark, for: item.id)
        }
        try? modelContext.save()

        // Refresh the cover from the new location
        NotificationCenter.default.post(name: .coverDidChange, object: item.id)
    }

    /// Shows a simple modal text-input prompt (AppKit NSAlert accessory).
    private func promptForText(title: String, message: String, defaultValue: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "キャンセル")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultValue
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    // MARK: - App Actions
    private func deleteShelf(_ shelf: Shelf) {
        let type = shelf.type
        if case .shelf(let id) = sidebarSelection, id == shelf.id {
            sidebarSelection = .allBooks
        }
        modelContext.delete(shelf)
        try? modelContext.save()
        normalizeShelfOrder(type: type)
    }

    private func reorderShelfByDrag(sourceID: UUID, targetID: UUID, type: Int) {
        var orderIDs = shelfOrderIDs(type: type)
        if orderIDs.isEmpty {
            orderIDs = orderedShelves(type: type).map(\.id)
        }

        guard let sourceIndex = orderIDs.firstIndex(of: sourceID),
              let targetIndex = orderIDs.firstIndex(of: targetID),
              sourceIndex != targetIndex else {
            return
        }

        let movedShelfID = orderIDs.remove(at: sourceIndex)
        orderIDs.insert(movedShelfID, at: targetIndex)

        if type == 0 {
            staticShelfOrderIDs = orderIDs
        } else {
            smartShelfOrderIDs = orderIDs
        }
    }

    private func commitShelfDrag(type: Int) {
        let orderIDs = shelfOrderIDs(type: type)
        let byID = Dictionary(uniqueKeysWithValues: shelves.filter { $0.type == type }.map { ($0.id, $0) })
        let ordered = orderIDs.compactMap { byID[$0] }
        guard !ordered.isEmpty else { return }
        applyShelfOrder(ordered)
    }

    private func normalizeShelfOrder(type: Int) {
        applyShelfOrder(orderedShelves(type: type))
    }

    private func applyShelfOrder(_ ordered: [Shelf]) {
        for (index, shelf) in ordered.enumerated() {
            shelf.sortOrder = index * 10
        }
        try? modelContext.save()
    }

    private func nextShelfSortOrder(type: Int) -> Int {
        let existing = orderedShelves(type: type)
        guard let last = existing.last else { return 0 }
        return last.sortOrder + 10
    }

    /// Starts a slideshow for the item (toolbar スライドショー button) by
    /// launching the external slideshow helper with the file's full path.
    private func startSlideshow(_ item: Item) {
        guard let resolved = openableFile(for: item) else { return }

        guard let appURL = helperAppURL(fullPath: slideshowHelperFullPath, name: slideshowHelperName) else {
            resolved.release()
            openErrorMessage = "スライドショーで開くための外部ビューアが設定されていません。\n\n環境設定 > スライドショー で「スライドショーヘルパー」を指定してください。"
            return
        }
        open(fileURL: resolved.url, withApp: appURL, releasing: resolved)
        markRead(item)
    }

    /// Opens an item (double-click / このヘルパーで開く) with an external app:
    /// extension helper → ZIP helper (.zip) → slideshow helper (folder) →
    /// system default. This app has no built-in viewer.
    private func openItem(_ item: Item) {
        guard let resolved = openableFile(for: item) else { return }
        let fileURL = resolved.url
        let ext = fileURL.pathExtension.lowercased()

        var isDir: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir)

        // 1. Extension-specific helper (環境設定 > ヘルパー)
        if !ext.isEmpty, let appURL = helperApp(forExtension: ext) {
            open(fileURL: fileURL, withApp: appURL, releasing: resolved)
            markRead(item)
            return
        }

        // 2. ZIP: external ZIP archive helper
        if ext == "zip" {
            guard let appURL = helperAppURL(fullPath: zipHelperFullPath, name: zipHelperName) else {
                resolved.release()
                openErrorMessage = "Zip アーカイブを開くための外部ビューアが設定されていません。\n\n環境設定 > スライドショー で「Zip アーカイブヘルパー」を指定してください。"
                return
            }
            open(fileURL: fileURL, withApp: appURL, releasing: resolved)
            markRead(item)
            return
        }

        // 3. Image folder: external slideshow helper
        if isDir.boolValue {
            guard let appURL = helperAppURL(fullPath: slideshowHelperFullPath, name: slideshowHelperName) else {
                resolved.release()
                openErrorMessage = "画像フォルダを開くための外部ビューアが設定されていません。\n\n環境設定 > スライドショー で「スライドショーヘルパー」を指定してください。"
                return
            }
            open(fileURL: fileURL, withApp: appURL, releasing: resolved)
            markRead(item)
            return
        }

        // 4. Anything else: system default application
        if !NSWorkspace.shared.open(fileURL) {
            openErrorMessage = "システムデフォルトのアプリケーションで「\(fileURL.lastPathComponent)」を開けませんでした。"
        }
        releaseLater(resolved)
        markRead(item)
    }

    /// Resolves an item's file and verifies read access, showing the missing
    /// file alert (with diagnostics) on failure. Caller owns the returned file.
    private func openableFile(for item: Item) -> ResolvedItemFile? {
        guard let resolved = ItemFileAccess.resolve(item: item) else {
            missingFileDetail = diagnostic(for: item, resolved: nil, reason: "ファイルの場所を解決できません（ボリューム/ブックマーク未設定）")
            showMissingFileAlert = true
            return nil
        }
        if !FileManager.default.fileExists(atPath: resolved.url.path) {
            missingFileDetail = diagnostic(for: item, resolved: resolved, reason: "その場所にファイルが存在しません")
            resolved.release()
            showMissingFileAlert = true
            return nil
        }
        if !FileManager.default.isReadableFile(atPath: resolved.url.path) {
            missingFileDetail = diagnostic(for: item, resolved: resolved, reason: "アクセス権がありません（サンドボックス）")
            resolved.release()
            showMissingFileAlert = true
            return nil
        }
        return resolved
    }

    /// Builds a diagnostic string to help pinpoint why a file could not open.
    private func diagnostic(for item: Item, resolved: ResolvedItemFile?, reason: String) -> String {
        let volume = item.volume
        return """
        [診断情報]
        理由: \(reason)
        ボリューム名: \(volume?.name ?? "（なし）")
        マウントパス: \(volume?.lastKnownPath ?? "-")
        ボリュームのアクセス権: \(volume.map { BookmarkVault.shared.hasBookmark(for: $0.id) } == true ? "保存済み" : "未保存")
        アイテム個別のアクセス権: \(BookmarkVault.shared.hasBookmark(for: item.id) ? "あり" : "なし")
        相対パス: \(item.relativePath)
        解決したフルパス: \(resolved?.url.path ?? "-")
        """
    }

    private func markRead(_ item: Item) {
        item.isUnread = false
        item.lastReadDate = Date()
        commitEdits(to: [item])
    }

    private func open(fileURL: URL, withApp appURL: URL, releasing resolved: ResolvedItemFile) {
        NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            Task { @MainActor in
                if let error {
                    // Surface helper launch failures instead of failing silently
                    openErrorMessage = "「\(appURL.deletingPathExtension().lastPathComponent)」で「\(fileURL.lastPathComponent)」を開けませんでした。\n\n\(error.localizedDescription)"
                }
                releaseLater(resolved)
            }
        }
    }

    /// Keeps security-scoped access alive briefly so the external viewer can
    /// open the file, then releases it.
    private func releaseLater(_ resolved: ResolvedItemFile) {
        Task {
            try? await Task.sleep(for: .seconds(10))
            resolved.release()
        }
    }

    /// Looks up a helper application registered for a file extension
    /// (環境設定 > ヘルパー tab lists).
    private func helperApp(forExtension ext: String) -> URL? {
        let extLines = helperExtensionsList.components(separatedBy: "\n")
        let appLines = helperApplicationsList.components(separatedBy: "\n")

        for (idx, line) in extLines.enumerated() {
            if helperExtensions(in: line).contains(normalizedExtension(ext)), idx < appLines.count {
                return helperAppURL(fullPath: appLines[idx], name: appLines[idx])
            }
        }
        return nil
    }

    private func helperExtensionIsRegistered(_ ext: String) -> Bool {
        let normalized = normalizedExtension(ext)
        guard !normalized.isEmpty else { return false }
        return helperExtensionsList
            .components(separatedBy: "\n")
            .contains { helperExtensions(in: $0).contains(normalized) }
    }

    private func helperExtensions(in line: String) -> [String] {
        line.components(separatedBy: ",")
            .map { normalizedExtension($0) }
            .filter { !$0.isEmpty }
    }

    private func normalizedExtension(_ ext: String) -> String {
        ext.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
    }

    /// Resolves a helper app reference (full path preferred, plain app name as fallback).
    private func helperAppURL(fullPath: String, name: String) -> URL? {
        if !fullPath.isEmpty, fullPath.hasPrefix("/"), FileManager.default.fileExists(atPath: fullPath) {
            return URL(fileURLWithPath: fullPath)
        }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else { return nil }
        let candidates = [
            "/Applications/\(trimmedName).app",
            NSHomeDirectory() + "/Applications/\(trimmedName).app"
        ]
        for candidate in candidates where FileManager.default.fileExists(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }
        return nil
    }

    private func revealInFinder(_ item: Item) {
        guard let resolved = ItemFileAccess.resolve(item: item) else { return }
        NSWorkspace.shared.selectFile(resolved.url.path, inFileViewerRootedAtPath: "")
        releaseLater(resolved)
    }

    private func createStaticShelf() {
        let newShelf = Shelf(title: "新規シェルフ", icon: 0, type: 0, sortOrder: nextShelfSortOrder(type: 0))
        modelContext.insert(newShelf)
        try? modelContext.save()

        var orderIDs = staticShelfOrderIDs.isEmpty ? orderedShelves(type: 0).map(\.id) : staticShelfOrderIDs
        orderIDs.removeAll { $0 == newShelf.id }
        orderIDs.append(newShelf.id)
        staticShelfOrderIDs = orderIDs

        sidebarSelection = .shelf(newShelf.id)
        editingShelfID = newShelf.id
        editingShelfTitle = newShelf.title
        pendingSidebarScrollShelfID = newShelf.id
    }

    private func commitEditingShelfTitle(_ shelf: Shelf) {
        let trimmedTitle = editingShelfTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        shelf.title = trimmedTitle.isEmpty ? "新規シェルフ" : trimmedTitle
        try? modelContext.save()
        editingShelfID = nil
        editingShelfTitle = ""
        focusedShelfTitleID = nil
    }

    // MARK: - Dialog views
    private var importResultView: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 40))
                .foregroundColor(.green)

            Text("インポート処理完了")
                .font(.title3)
                .fontWeight(.bold)

            Text(importMessage)
                .font(.body)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button("OK") {
                showImportResult = false
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 360, height: 260)
    }
}
