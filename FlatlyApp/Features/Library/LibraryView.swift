import SwiftUI
import FlatlyCore

/// The library lists active documents. Its resume card opens the first page of the most recently
/// modified document, while regular rows open the document workspace. Search covers all folders.
private struct LibraryEditorRoute: Hashable {
    let documentID: UUID
    let pageID: UUID
}

private enum LibraryTool: String, Identifiable, Hashable {
    case idCard, book, collage
    var id: String { rawValue }
    var name: String {
        switch self {
        case .idCard: "证件正反面"
        case .book: "书籍展平"
        case .collage: "拼图"
        }
    }
}

private struct LibraryToolRoute: Hashable {
    let tool: LibraryTool
    let documentID: UUID
}

struct LibraryView: View {
    let folder: Folder?

    @Environment(DocumentStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private static let matcher = SearchMatcher()
    @Environment(QuickActionInbox.self) private var quickActions
    @Environment(AppLockManager.self) private var lock
    @AppStorage("librarySort") private var sort: SortOption = .dateModifiedDescending

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("libraryGridView") private var usesGrid = true
    @State private var toolPicker: LibraryTool?
    @State private var requestedTool: LibraryTool?
    @State private var toolRoute: LibraryToolRoute?
    @State private var toolCapture: LibraryCaptureFlow?
    @State private var libraryVisible = false
    @State private var editorRoute: LibraryEditorRoute?
    @State private var unfiledOnly = false
    @State private var favoriteOnly = false
    @State private var tagFilter = ""
    @State private var recentDays = 0

    private var isFiltering: Bool { favoriteOnly || !tagFilter.isEmpty || recentDays > 0 }
    private func clearFilters() { unfiledOnly = false; favoriteOnly = false; tagFilter = ""; recentDays = 0 }
    @State private var showArchive = false
    @State private var showPDFDesk = false
    @State private var query = ""
    /// The search field is active (focused or showing a query). Observed, never set from code.
    @State private var isSearchPresented = false
    @State private var captureFlow: LibraryCaptureFlow?
    @State private var sheet: LibrarySheet?
    /// Document to open once the capture cover has finished dismissing.
    @State private var pendingDocumentID: UUID?
    @State private var textPrompt: LibraryTextPrompt?
    @State private var promptText = ""
    @State private var documentPendingDeletion: ScanDocument?
    @State private var folderPendingDeletion: Folder?
    /// Set to start the one-tap "Share PDF".
    @State private var sharePDFDocumentID: UUID?
    @State private var isSelecting = false
    /// Selected documents, in the order they were selected (Merge appends in this order).
    @State private var selection = OrderedSelection<UUID>()
    /// Set to share the selected documents' PDFs in one share sheet.
    @State private var shareDocumentIDs: [UUID] = []
    @State private var isConfirmingMerge = false
    @State private var isConfirmingBulkDelete = false

    init(folder: Folder?) {
        self.folder = folder
    }

    var body: some View {
        // Search ranking and selection use the same visible set.
        let documents = visibleDocuments
        withDialogs(base(documents))
            .onChange(of: quickActions.pending, initial: true) { _, _ in handleQuickAction() }
            .onChange(of: lock.isLocked) { _, _ in handleQuickAction() }
            .onChange(of: scenePhase) { _, _ in handleQuickAction() }
            .onAppear { libraryVisible = true; handleQuickAction() }
            .onDisappear { libraryVisible = false }
            .onChange(of: readyForShortcut) { _, ready in if ready { handleQuickAction() } }
            .onChange(of: documents.map(\.id)) { _, ids in
                // A search never leaves hidden documents selected.
                selection.retain(only: Set(ids))
                if ids.isEmpty { endSelection() }
            }
    }

    private func base(_ documents: [ScanDocument]) -> some View {
        content(documents)
            .background(Color.scanCanvas)
            .navigationTitle(isSelecting ? selectionTitle : (folder.map { Text(verbatim: $0.name) } ?? Text("My Documents")))
            .navigationBarTitleDisplayMode(isSelecting ? .inline : .large)
            .searchable(text: $query, isPresented: $isSearchPresented,
                        placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search documents"))
            .task(id: isSearchPresented) {
                // Normalise the library's text in the background as soon as the field opens, so the
                // first keystroke doesn't do it on the main thread.
                if isSearchPresented { await store.warmSearch() }
            }
            .toolbar { toolbarContent }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !(isSearching || isSearchPresented || isSelecting) { captureBar }
            }
            .navigationDestination(item: $editorRoute) { route in
                if let document = store.document(id: route.documentID) {
                    PageEditorView(document: document, pageID: route.pageID, startsWithAdjustments: true)
                } else {
                    ContentUnavailableView("Document Removed", systemImage: "doc")
                }
            }
            .navigationDestination(item: $toolRoute) { destination in
                if let document = store.document(id: destination.documentID) {
                    switch destination.tool {
                    case .book: PageStudio(document: document)
                    case .collage: CollageDesk(document: document, initialMode: .vertical)
                    case .idCard: CollageDesk(document: document, initialMode: .idCard)
                    }
                } else {
                    ContentUnavailableView("Document Removed", systemImage: "doc")
                }
            }
            .sheet(item: $toolPicker, onDismiss: finishToolSelection) { tool in
                toolSelection(tool)
            }
            .sheet(isPresented: $showArchive) { NavigationStack { LibraryArchiveView() } }
            .sheet(isPresented: $showPDFDesk) { NavigationStack { PDFDeskView() } }
            .quickPDFShare(documentID: $sharePDFDocumentID)
            .quickPDFShare(documentIDs: $shareDocumentIDs)
            .fullScreenCover(item: $captureFlow, onDismiss: openPendingDocument) { flow in
                captureView(for: flow)
            }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .settings: SettingsView()
                case .moveToFolder(let documents): MoveToFolderSheet(documents: documents, onMoved: { endSelection() })
                }
            }
    }

    private func withDialogs(_ content: some View) -> some View {
        content
            .alert(textPrompt?.title ?? Text(verbatim: ""), isPresented: isPresented($textPrompt)) {
                TextField(textPrompt?.placeholder ?? "", text: $promptText)
                Button("Cancel", role: .cancel) { textPrompt = nil }
                Button(textPrompt?.confirmTitle ?? "OK") { commitTextPrompt() }
            }
            .confirmationDialog(
                deleteDocumentTitle,
                isPresented: isPresented($documentPendingDeletion),
                titleVisibility: .visible,
                presenting: documentPendingDeletion
            ) { document in
                Button("Delete Document", role: .destructive) {
                    Haptics.warning()
                    store.moveToRecentlyDeleted([document])
                    // No exported copy of a deleted document may outlive it in the temporary folder.
                    ExportService.discardTemporaryFiles(for: [document.id])
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("It will be moved to Recently Deleted, where you can restore it for 30 days.")
            }
            .confirmationDialog(
                deleteFolderTitle,
                isPresented: isPresented($folderPendingDeletion),
                titleVisibility: .visible,
                presenting: folderPendingDeletion
            ) { folder in
                Button("Delete Folder", role: .destructive) { store.delete(folder) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Documents inside will be kept.")
            }
    }

    // MARK: Content

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var visibleDocuments: [ScanDocument] {
        // An active search looks through every document, regardless of the current folder.
        let matches = store.documents(in: folder, includeAll: isSearching || (folder == nil && !unfiledOnly), query: trimmedQuery, sort: sort)
        guard isFiltering else { return matches }
        let start = recentDays > 0 ? Calendar.current.date(byAdding: .day, value: 1 - recentDays, to: Calendar.current.startOfDay(for: .now)) : nil
        return matches.filter { doc in
            (!favoriteOnly || doc.isFavorite) && (tagFilter.isEmpty || doc.tags.contains { DocumentTags.key($0) == tagFilter })
                && (start.map { doc.modifiedAt >= $0 } ?? true)
        }
    }

    /// Shown while there are folders or deleted documents (the section's last row opens Recently
    /// Deleted). The search results and multiple-selection list contain documents only.
    private var showsFolders: Bool {
        folder == nil && !isSearching && !isSelecting && (!store.folders.isEmpty || !store.recentlyDeleted.isEmpty)
    }

    private var isHome: Bool { folder == nil && !isSelecting && !isSearchPresented && !isSearching }

    @ViewBuilder
    private func content(_ documents: [ScanDocument]) -> some View {
        if isFiltering && documents.isEmpty {
            ContentUnavailableView {
                Label("没有符合条件的文稿", systemImage: "line.3.horizontal.decrease.circle")
            } description: { Text(filterSummary) } actions: {
                Button("清除筛选条件") { clearFilters() }
            }
        } else if isSearching && documents.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
        } else if folder != nil && documents.isEmpty {
            emptyState
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if isHome && !isFiltering && !isSearching && !isSelecting {
                        backupNotice
                    }
                    if isFiltering {
                        Button { clearFilters() } label: {
                            Label("清除筛选 · " + filterSummary, systemImage: "xmark.circle")
                        }.buttonStyle(.bordered)
                    }
                    if isSearching {
                        HStack(spacing: 8) {
                            sectionHeader(Text("\(documents.count) results across all folders", comment: "Library search header: number of matching documents; search always covers every folder"))
                                .accessibilityIdentifier("library.searchScopeCaption")
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !isSelecting { selectButton(enabled: true) }
                        }
                    }
                    if isHome, !isFiltering, !unfiledOnly, let document = store.documents.first {
                        resumeSection(document)
                    }
                    if isHome && !isFiltering && !unfiledOnly { quickTools }
                    if !documents.isEmpty || (isHome && unfiledOnly && !store.documents.isEmpty) {
                        documentsSection(documents)
                    } else if folder == nil && !isSearching && store.documents.isEmpty {
                        emptyState
                    }
                    if showsFolders { foldersSection }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 20)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private var backupNotice: some View {
        let cloud = services.cloudBackup.automatic
        if let notice = cloud.libraryNotice {
            Button { showArchive = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "icloud").font(.title2)
                    Text(notice).font(.subheadline).multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.medium))
                }
                .padding(14)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("library.icloudStatus")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        Group {
            if folder == nil {
                LibraryStartPanel(photos: { captureFlow = .photos },
                    files: { captureFlow = .files }, bindPDF: { showPDFDesk = true }, backup: { showArchive = true })
            } else {
                ContentUnavailableView {
                    Label("This folder is empty", systemImage: "folder")
                } description: {
                    Text("Scan or import a document here, or move one in from the library.")
                } actions: {
                    // `finishCapture` files the import into this folder.
                    emptyFolderActions
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.emptyState")
    }

    /// These also import directly into the current folder.
    private var emptyFolderActions: some View {
        VStack(spacing: 12) {
            Button {
                captureFlow = .photos
            } label: {
                Label("Import from Photos", systemImage: "photo.on.rectangle")
            }
            .accessibilityIdentifier("library.empty.importPhotos")
            Button {
                captureFlow = .files
            } label: {
                Label("Import from Files", systemImage: "doc.badge.plus")
            }
            .accessibilityIdentifier("library.empty.importFiles")
        }
        .buttonStyle(.bordered)
    }

    private func resumeSection(_ document: ScanDocument) -> some View {
        VStack {
            LibraryResumeCard(document: document) {
                if let firstPage = document.pages.min(by: { $0.index < $1.index }) {
                    editorRoute = LibraryEditorRoute(documentID: document.id, pageID: firstPage.id)
                } else {
                    router.openDocument(id: document.id)
                }
            }
            .contextMenu {
                Button { router.openDocument(id: document.id) } label: {
                    Label("Document Details", systemImage: "doc.text")
                }
                documentMenu(for: document)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.recentSection")
    }

    private var quickTools: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 2 : 4), spacing: 14) {
            shortcut("证件", "person.text.rectangle", .teal, "card") { toolPicker = .idCard }
            shortcut("书籍", "book", .indigo, "book") { toolPicker = .book }
            shortcut("拼图", "rectangle.split.1x2", .orange, "collage") { toolPicker = .collage }
            shortcut("PDF 工具", "doc.on.doc", .blue, "pdf") { showPDFDesk = true }
        }
    }

    private func shortcut(_ title: String, _ symbol: String, _ color: Color, _ id: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.title3.weight(.medium))
                    .foregroundStyle(color).frame(width: 48, height: 48)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.primary)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("library.shortcut." + id)
    }

    private func toolSelection(_ tool: LibraryTool) -> some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        requestedTool = tool
                        toolCapture = .camera
                        toolPicker = nil
                    } label: { Label("扫描新文稿", systemImage: "camera.viewfinder") }
                    Button {
                        requestedTool = tool
                        toolCapture = .photos
                        toolPicker = nil
                    } label: { Label("从相册导入", systemImage: "photo.on.rectangle") }
                } footer: {
                    if tool == .idCard { Text("依次拍摄证件正面与反面，校对后排到同一张纸上。") }
                }
                Section("选择已有文稿") {
                    ForEach(store.documents.filter { !$0.pages.isEmpty }, id: \.id) { document in
                        Button {
                            pendingDocumentID = document.id
                            requestedTool = tool
                            toolPicker = nil
                        } label: {
                            HStack {
                                if let page = document.orderedPages.first { PageImageView(page: page).frame(width: 35, height: 46) }
                                Text(document.title).lineLimit(2).foregroundStyle(.primary)
                                Spacer()
                                Text("\(document.pages.count) 页").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(tool.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { toolPicker = nil } } }
        }
    }

    private func finishToolSelection() {
        if let flow = toolCapture {
            toolCapture = nil
            captureFlow = flow
        } else if pendingDocumentID != nil {
            openPendingDocument()
        }
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(Text("Folders"))
            VStack(spacing: 0) {
                ForEach(Array(store.folders.enumerated()), id: \.element.id) { offset, folder in
                    if offset > 0 {
                        Divider().padding(.leading, 56)
                    }
                    FolderRow(folder: folder)
                        .contextMenu { folderMenu(for: folder) }
                }
                if !store.recentlyDeleted.isEmpty {
                    if !store.folders.isEmpty {
                        Divider().padding(.leading, 56)
                    }
                    RecentlyDeletedFolderRow()
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func documentsSection(_ documents: [ScanDocument]) -> some View {
        let prepared = isSearching ? Self.matcher.prepare(query: trimmedQuery) : nil
        return VStack(alignment: .leading, spacing: 6) {
            if !isSelecting && !isSearching {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    sectionHeader(listTitle).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        sortMenu
                        if !dynamicTypeSize.isAccessibilitySize {
                            Button { usesGrid.toggle() } label: {
                                Image(systemName: usesGrid ? "list.bullet" : "square.grid.2x2")
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .accessibilityLabel(usesGrid ? "切换为列表" : "切换为网格")
                            .accessibilityIdentifier("library.toggleLayout")
                        }
                        selectButton(enabled: !documents.isEmpty)
                    }
                }
            }
            if let prepared {
                searchResults(documents, query: prepared)
            } else if documents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No Unfiled Documents").font(.headline)
                    Button("Show All Documents") { unfiledOnly = false }
                        .frame(minHeight: 44)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            } else if usesGrid && !isSelecting && !dynamicTypeSize.isAccessibilitySize {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 93, maximum: 172), spacing: 12, alignment: .top)], spacing: 18) {
                    ForEach(documents, id: \.id) { document in
                        DocumentCard(document: document,
                                     date: sort == .dateCreatedDescending ? document.createdAt : document.modifiedAt,
                                     folderName: folder == nil ? document.folder?.name : nil, grid: true)
                            .contextMenu { documentMenu(for: document) }
                    }
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(documents, id: \.id) { document in
                        DocumentCard(
                            document: document,
                            date: sort == .dateCreatedDescending ? document.createdAt : document.modifiedAt,
                            folderName: folder == nil ? document.folder?.name : nil,
                            selectionState: isSelecting ? selection.contains(document.id) : nil,
                            selectionNumber: isSelecting ? selection.position(of: document.id) : nil,
                            onToggleSelection: { selection.toggle(document.id) }
                        )
                        .overlay(alignment: .top) {
                            if document.id != documents.first?.id {
                                Divider().padding(.leading, 73)
                            }
                        }
                        .contextMenu { if !isSelecting { documentMenu(for: document) } }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            }
        }
    }

    private var filterSummary: String {
        var parts: [String] = []
        if favoriteOnly { parts.append("已收藏") }
        if !tagFilter.isEmpty { parts.append(store.libraryTags.first { DocumentTags.key($0) == tagFilter } ?? tagFilter) }
        if recentDays > 0 { parts.append(recentDays == 1 ? "今天" : "近 \(recentDays) 天") }
        return parts.joined(separator: " · ")
    }

    private var listTitle: Text {
        if folder != nil { return Text("Documents") }
        if unfiledOnly { return Text("Unfiled Documents") }
        return sort == .dateModifiedDescending ? Text("Recent Documents") : Text("All Documents")
    }

    /// Search results as list rows showing where the query was found. The snippet is computed only
    /// for rows on screen (lazy stack) and cached by the store per query and page text, so body
    /// passes don't re-normalise.
    private func searchResults(_ documents: [ScanDocument], query: SearchMatcher.PreparedQuery) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(documents.enumerated()), id: \.element.id) { offset, document in
                if offset > 0 {
                    Divider().padding(.leading, 16)
                }
                SearchResultRow(
                    document: document,
                    date: sort == .dateCreatedDescending ? document.createdAt : document.modifiedAt,
                    match: store.searchMatch(for: document, query: query),
                    selectionState: isSelecting ? selection.contains(document.id) : nil,
                    selectionNumber: isSelecting ? selection.position(of: document.id) : nil,
                    onToggleSelection: { selection.toggle(document.id) }
                )
                .contextMenu {
                    if !isSelecting { documentMenu(for: document) }
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func sectionHeader(_ title: Text) -> some View {
        title
            .font(.title3.bold())
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Menus

    @ViewBuilder
    private func documentMenu(for document: ScanDocument) -> some View {
        Button {
            showPrompt(.renameDocument(document))
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button {
            sheet = .moveToFolder([document])
        } label: {
            Label("Move to Folder…", systemImage: "folder")
        }
        Button {
            sharePDFDocumentID = document.id
        } label: {
            Label("Share PDF", systemImage: "square.and.arrow.up")
        }
        .disabled(document.pages.isEmpty)
        .accessibilityIdentifier("library.sharePDF")
        Divider()
        Button(role: .destructive) {
            documentPendingDeletion = document
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func folderMenu(for folder: Folder) -> some View {
        Button {
            showPrompt(.renameFolder(folder))
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button(role: .destructive) {
            folderPendingDeletion = folder
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isSelecting {
            selectionToolbar
        } else {
            browsingToolbar
        }
    }

    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(allVisibleSelected ? "Deselect All" : "Select All") {
                if allVisibleSelected {
                    selection.removeAll()
                } else {
                    selection.select(visibleDocuments.map(\.id))
                }
            }
            .accessibilityIdentifier("library.selectAll")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Done") { endSelection() }
                .fontWeight(.semibold)
                .accessibilityIdentifier("library.selectDone")
        }
        // Icon over caption (`SelectionBarLabel`); the full action names are the VoiceOver labels
        // and, at large text sizes, the Large Content Viewer.
        ToolbarItemGroup(placement: .bottomBar) {
            Button {
                shareDocumentIDs = selection.ids
                endSelection()
            } label: {
                SelectionBarLabel(title: Text("Share"), systemImage: "square.and.arrow.up")
            }
            .accessibilityLabel(Text("Share PDF"))
            .accessibilityShowsLargeContentViewer {
                Label("Share PDF", systemImage: "square.and.arrow.up")
            }
            .disabled(!selectedDocuments.contains { !$0.pages.isEmpty })
            .accessibilityIdentifier("library.bulk.share")
            Spacer()
            Button {
                sheet = .moveToFolder(selectedDocuments)
            } label: {
                SelectionBarLabel(
                    title: Text("Move", comment: "Library Select-mode bottom bar caption: moves the selected documents to a folder"),
                    systemImage: "folder"
                )
            }
            .accessibilityLabel(Text("Move to Folder…"))
            .accessibilityShowsLargeContentViewer {
                Label("Move to Folder…", systemImage: "folder")
            }
            .disabled(selection.isEmpty)
            .accessibilityIdentifier("library.bulk.move")
            Spacer()
            Button {
                isConfirmingMerge = true
            } label: {
                // SF Symbols' merge glyph; the caption explains it.
                SelectionBarLabel(title: Text("Merge"), systemImage: "arrow.triangle.merge")
            }
            .accessibilityShowsLargeContentViewer {
                Label("Merge", systemImage: "arrow.triangle.merge")
            }
            .disabled(selection.count < 2)
            .accessibilityIdentifier("library.bulk.merge")
            // Last, after .disabled (the dialog's buttons must not inherit it). iOS 26 anchors the
            // dialog's popover to the view it is attached to: this button.
            .confirmationDialog(
                Text("Merge \(selection.count) documents?"),
                isPresented: $isConfirmingMerge,
                titleVisibility: .visible
            ) {
                Button("Merge Documents") { mergeSelection() }
                    .accessibilityIdentifier("library.confirmMerge")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The pages will be added to “\(selectedDocuments.first?.title ?? "")” in the order you selected the documents, and the other documents will be removed.")
            }
            Spacer()
            Button(role: .destructive) {
                isConfirmingBulkDelete = true
            } label: {
                SelectionBarLabel(title: Text("Delete"), systemImage: "trash")
            }
            .tint(.red)
            .accessibilityShowsLargeContentViewer {
                Label("Delete", systemImage: "trash")
            }
            .disabled(selection.isEmpty)
            .accessibilityIdentifier("library.bulk.delete")
            // Anchored to the trash button, like Merge's.
            .confirmationDialog(
                Text("Delete \(selection.count) documents?"),
                isPresented: $isConfirmingBulkDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { deleteSelection() }
                    .accessibilityIdentifier("library.confirmBulkDelete")
                Button("Cancel", role: .cancel) {}
            } message: {
                if selection.count == 1 {
                    Text("It will be moved to Recently Deleted, where you can restore it for 30 days.")
                } else {
                    Text("They will be moved to Recently Deleted, where you can restore them for 30 days.")
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var browsingToolbar: some ToolbarContent {
        if folder == nil {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    if !store.folders.isEmpty || !store.recentlyDeleted.isEmpty {
                        Menu {
                            ForEach(store.folders, id: \.id) { folder in
                                Button { router.openFolder(id: folder.id) } label: {
                                    Label { Text(verbatim: folder.name) } icon: { Image(systemName: "folder") }
                                }
                                .accessibilityIdentifier("library.tools.folder.\(folder.id.uuidString)")
                            }
                            if !store.recentlyDeleted.isEmpty {
                                Button { router.path.append(RecentlyDeletedRoute()) } label: {
                                    Label("Recently Deleted", systemImage: "trash")
                                }
                                .accessibilityIdentifier("library.tools.recentlyDeleted")
                            }
                        } label: { Label("Folders", systemImage: "folder") }
                        .accessibilityIdentifier("library.tools.folders")
                    }
                    Button { showPDFDesk = true } label: { Label("Assemble Original PDFs", systemImage: "doc.on.doc") }
                    Button { showArchive = true } label: { Label("Backup and Restore", systemImage: "externaldrive") }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "text.viewfinder")
                            .font(.body.weight(.semibold))
                            .onAccentForeground()
                            .frame(width: 29, height: 29)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8))
                        if !dynamicTypeSize.isAccessibilitySize {
                            Text("Paperfolio").font(.subheadline.bold()).foregroundStyle(.primary)
                            Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityLabel(Text("Paperfolio Document Tools"))
                .accessibilityIdentifier("library.tools")
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Button { captureFlow = .camera } label: { Label("Scan with Camera", systemImage: "camera.viewfinder") }
                    .accessibilityIdentifier("library.add.scan")
                Button { captureFlow = .photos } label: { Label("Import from Photos", systemImage: "photo.on.rectangle") }
                    .accessibilityIdentifier("library.add.photos")
                Button { captureFlow = .files } label: { Label("Import from Files", systemImage: "doc.badge.plus") }
                    .accessibilityIdentifier("library.add.files")
                if folder == nil {
                    Divider()
                    Button { showPrompt(.newFolder) } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                        .accessibilityIdentifier("library.add.newFolder")
                }
            } label: { Label("Add", systemImage: "plus.circle") }
            .accessibilityIdentifier("library.addMenu")
            if folder == nil {
                Button { sheet = .settings } label: { Label("Settings", systemImage: "slider.horizontal.3") }
                    .accessibilityIdentifier("settings.button")
            }
        }
    }

    private func selectButton(enabled: Bool) -> some View {
        Button { withAnimation { isSelecting = true } } label: {
            Label("Select", systemImage: "checklist")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .disabled(!enabled)
        .accessibilityIdentifier("library.selectButton")
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: $sort) {
                Text("Last modified").tag(SortOption.dateModifiedDescending)
                Text("Date created").tag(SortOption.dateCreatedDescending)
                Text("Title").tag(SortOption.titleAscending)
            }
            Toggle("仅看收藏", isOn: $favoriteOnly)
            Picker("最近修改", selection: $recentDays) {
                Text("所有日期").tag(0)
                Text("今天").tag(1)
                Text("近 7 天").tag(7)
                Text("近 30 天").tag(30)
            }
            if !store.libraryTags.isEmpty || !tagFilter.isEmpty {
                Picker("标签", selection: $tagFilter) {
                    Text("全部标签").tag("")
                    ForEach(store.libraryTags, id: \.self) { tag in Text(tag).tag(DocumentTags.key(tag)) }
                }
            }
            if folder == nil {
                Picker("Show Documents", selection: $unfiledOnly) {
                    Text("All Documents").tag(false)
                    Text("Unfiled Documents").tag(true)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                if dynamicTypeSize.isAccessibilitySize { Text(sortDescription) }
            }
            .font(.subheadline.weight(.medium))
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel(Text(sortDescription))
        }
        .accessibilityLabel(Text("Sort and Filter"))
        .accessibilityValue(Text(sortDescription))
        .accessibilityIdentifier("library.sortMenu")
    }

    private var sortDescription: LocalizedStringKey {
        switch sort {
        case .dateModifiedDescending: "Recently Updated"
        case .dateCreatedDescending: "Date created"
        case .titleAscending: "Title"
        }
    }

    private var captureBar: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize && verticalSizeClass != .compact
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button { captureFlow = .camera } label: {
                Label("Scan a Document", systemImage: "viewfinder")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: verticalSizeClass == .compact ? 44 : 54)
                    .onAccentForeground()
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 15))
                    .contentShape(Rectangle())
            }
            .accessibilityHint(Text("Opens the camera to scan a document"))
            .accessibilityIdentifier("library.scanButton")
            Menu {
                Button { captureFlow = .photos } label: { Label("Import from Photos", systemImage: "photo.on.rectangle") }
                    .accessibilityIdentifier("library.import.photos")
                Button { captureFlow = .files } label: { Label("Import from Files", systemImage: "doc.badge.plus") }
                    .accessibilityIdentifier("library.import.files")
            } label: {
                Label("Import", systemImage: "photo.badge.plus")
                    .font(.headline)
                    .padding(.horizontal, 13)
                    .frame(minWidth: 88, maxWidth: stacked ? .infinity : nil, minHeight: verticalSizeClass == .compact ? 44 : 54)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 15))
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("library.importMenu")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .frame(maxWidth: 724)
        .padding(.horizontal, 18)
        .padding(.vertical, verticalSizeClass == .compact ? 4 : 8)
        .frame(maxWidth: .infinity)
        .background(Color.scanCanvas)
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: Capture

    @ViewBuilder
    private func captureView(for flow: LibraryCaptureFlow) -> some View {
        switch flow {
        case .camera:
            ScanCaptureSheet(targetDocument: nil) { document in finishCapture(document) }
        case .photos:
            ImportFlowView(source: .photos, targetDocument: nil) { document in finishCapture(document) }
        case .files:
            ImportFlowView(source: .files, targetDocument: nil) { document in finishCapture(document) }
        }
    }

    private func finishCapture(_ document: ScanDocument?) {
        if let document {
            if let folder, document.folder?.id != folder.id {
                store.move(document, to: folder)
            }
            pendingDocumentID = document.id
        }
        captureFlow = nil
    }

    private func openPendingDocument() {
        defer { requestedTool = nil }
        guard let id = pendingDocumentID else { return }
        pendingDocumentID = nil
        if let tool = requestedTool {
            toolRoute = LibraryToolRoute(tool: tool, documentID: id)
        } else {
            router.openDocument(id: id)
        }
    }

    // MARK: Quick actions

    /// Runs a pending Home Screen quick action. Only the root library consumes it, and only while
    /// the app is unlocked: the action stays queued behind the lock screen and runs right after a
    /// successful unlock, so the camera never opens behind the lock.
    private var freeOfPresentations: Bool {
        toolPicker == nil && toolRoute == nil && captureFlow == nil && sheet == nil && textPrompt == nil && !showArchive && !showPDFDesk
            && documentPendingDeletion == nil && folderPendingDeletion == nil && !isConfirmingMerge && !isConfirmingBulkDelete
            && sharePDFDocumentID == nil && shareDocumentIDs.isEmpty && pendingDocumentID == nil
    }

    private var readyForShortcut: Bool {
        folder == nil && libraryVisible && router.path.isEmpty && editorRoute == nil && !isSelecting
            && scenePhase == .active && !lock.isLocked && freeOfPresentations
    }

    private func handleQuickAction() {
        guard folder == nil, scenePhase == .active, !lock.isLocked, freeOfPresentations,
              let action = quickActions.pending else { return }
        if action == .shortcutScan {
            guard readyForShortcut else { return }
        } else {
            if isSelecting { endSelection() }
            if !router.path.isEmpty {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { router.popToRoot() }
            }
        }
        quickActions.pending = nil
        captureFlow = .camera
    }

    // MARK: Selection

    private var selectedDocuments: [ScanDocument] {
        selection.ids.compactMap { store.document(id: $0) }
    }

    private var allVisibleSelected: Bool {
        let visible = visibleDocuments
        return !visible.isEmpty && visible.allSatisfy { selection.contains($0.id) }
    }

    private var selectionTitle: Text {
        selection.isEmpty ? Text("Select Documents") : Text("\(selection.count) Selected")
    }

    private func endSelection() {
        isSelecting = false
        selection.removeAll()
    }

    /// Appends the other selected documents' pages to the first one selected, then opens it.
    private func mergeSelection() {
        let documents = selectedDocuments
        guard documents.count >= 2 else { return }
        let mergedAway = documents.dropFirst().map(\.id)
        store.merge(Array(documents.dropFirst()), into: documents[0])
        endSelection()
        Haptics.success()
        // Exports of the merged-away documents must not outlive them.
        ExportService.discardTemporaryFiles(for: mergedAway)
        router.openDocument(id: documents[0].id)
    }

    private func deleteSelection() {
        Haptics.warning()
        let removed = selectedDocuments
        let ids = removed.map(\.id)
        store.moveToRecentlyDeleted(removed)
        endSelection()
        // No exported copy of a deleted document may outlive it in the temporary folder.
        ExportService.discardTemporaryFiles(for: ids)
    }

    // MARK: Prompts

    private func showPrompt(_ prompt: LibraryTextPrompt) {
        promptText = prompt.initialText
        textPrompt = prompt
    }

    private func commitTextPrompt() {
        guard let prompt = textPrompt else { return }
        textPrompt = nil
        let text = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        switch prompt {
        case .renameDocument(let document): store.rename(document, to: text)
        case .renameFolder(let folder): store.rename(folder, to: text)
        case .newFolder: store.createFolder(name: text)
        }
    }

    private var deleteDocumentTitle: Text {
        Text("Delete “\(documentPendingDeletion?.title ?? "")”?", comment: "Confirmation title; the placeholder is the document title")
    }

    private var deleteFolderTitle: Text {
        Text("Delete folder “\(folderPendingDeletion?.name ?? "")”?", comment: "Confirmation title; the placeholder is the folder name")
    }

    /// A Bool binding that is true while `item` is non-nil and clears it when set to false.
    private func isPresented<Item>(_ item: Binding<Item?>) -> Binding<Bool> {
        Binding(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )
    }
}

#if DEBUG
struct LibraryView_Previews: PreviewProvider {
    static var previews: some View {
        let services = try! AppServices.makeEphemeral()
        NavigationStack {
            LibraryView(folder: nil)
        }
        .environment(services)
        .environment(services.store)
        .environment(ImageCache())
        .environment(AppRouter())
        .environment(AppLockManager())
        .environment(QuickActionInbox.shared)
    }
}
#endif
