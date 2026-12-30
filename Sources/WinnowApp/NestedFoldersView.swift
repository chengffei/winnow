import AppKit
import WinnowCore
import SwiftUI

/// Finds folders that only wrap one folder or a few files, and moves what is inside out.
struct NestedFoldersView: View {
    @Environment(AppModel.self) private var model
    @State private var folders: [String]
    @State private var items: [Unnester.Item]
    @State private var searched: Bool
    @State private var destination: String?
    @State private var trashEmptied = true
    @AppStorage("nestedMaxFiles") private var maxFiles = 1
    @AppStorage("nestedRename") private var rename = false
    @AppStorage("nestedSetAside") private var setAside = true
    /// Finding, moving or undoing.
    @State private var busy = false
    /// Moving or undoing; what is looked for cannot change meanwhile.
    @State private var moving = false
    @State private var turns = Turns()
    /// Folders the last search could not read.
    @State private var unreadable = 0
    @State private var lastBatch = Unnester.undoLog().load()
    @State private var message: String?
    @State private var selection = Set<String>()

    init(folders: [String] = [], items: [Unnester.Item] = [], searched: Bool = false, destination: String? = nil, favorite: Favorite? = nil) {
        _folders = State(initialValue: favorite?.folders ?? folders)
        _trashEmptied = State(initialValue: favorite?.trashEmptied ?? true)
        _items = State(initialValue: items)
        _searched = State(initialValue: searched)
        _destination = State(initialValue: favorite.map(\.destination) ?? destination)
    }

    private var included: [Unnester.Item] { items.filter(\.include) }

    /// A table row. The names are part of it so the table redraws when the naming option changes:
    /// a Table only refreshes rows whose own value changed.
    private struct Row: Identifiable {
        let item: Unnester.Item
        let before: String
        let after: String
        var id: String { item.outer }
    }

    private var rows: [Row] {
        items.map {
            let staged = setAside ? $0.extras.count : 0
            let names = Unnester.names(for: $0, rename: rename, setAside: setAside).joined(separator: ", ")
            return Row(item: $0, before: Unnester.names(for: $0, rename: false).joined(separator: ", "),
                       after: staged == 0 ? names : names + " · " + L("%ld set aside", staged))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                PageIntro(text: L("Finds folders that only wrap one folder or a few files, and moves what is inside out."))
                FolderList(folders: $folders)
                HStack(spacing: 20) {
                    Stepper(L("Folders holding only files count, up to: %ld", maxFiles), value: $maxFiles, in: 0...50)
                        .fixedSize()
                        .disabled(moving)
                        .onChange(of: maxFiles) { if searched || busy { find() } }
                    Spacer()
                    FavoriteButton(suggested: FavoriteButton.name(for: folders), disabled: folders.isEmpty) {
                        var favorite = Favorite(kind: .nested)
                        favorite.folders = folders
                        favorite.maxFiles = maxFiles
                        favorite.takeFolderName = rename
                        favorite.trashEmptied = trashEmptied
                        favorite.setAside = setAside
                        favorite.destination = destination
                        return favorite
                    }
                    Button(L("Find Folders"), action: find)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .disabled(folders.isEmpty || busy)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(L("Name moved items after the folder they were in"), isOn: $rename)
                        .help(L("Each item keeps its extension. Several files from one folder are numbered: Name 1, Name 2."))
                    Toggle(L("Set small leftovers aside"), isOn: $setAside)
                        .help(L("In a folder with several files, those under a tenth the size of the largest, such as links, notes and promo clips, do not move out with it. They go to a dated staging folder at the top of the drive, where you can delete them later. Subtitles named like the main file stay with it."))
                    Toggle(L("Move emptied folders to the Trash"), isOn: $trashEmptied)
                        .help(L("On a drive without a Trash, as most network drives are, the empty folder is deleted instead. Undo makes it again."))
                }
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(padding: 14)
            }
            .padding(.horizontal, Design.margin)
            .padding(.top, 20)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            results.padding(.horizontal, 12)
        }
        .actionBar {
            Text(message ?? footerText)
        } actions: {
            CheckAllButton(allChecked: !items.contains { !$0.include }, disabled: items.isEmpty) { v in
                setInclude(Set(items.map(\.id)), v)
            }
            if !lastBatch.isEmpty {
                Button(L("Undo Last Move (%ld)", lastBatch.undoable), action: undo)
                    .disabled(busy)
            }
            Menu(destination.map { L("To: %@", Paths.displayName($0)) } ?? L("To: Same Place as the Folder")) {
                Button(L("Same Place as the Folder")) { destination = nil }
                Button(L("Choose Destination…"), action: chooseDestination)
            }
            .menuStyle(.button)
            .fixedSize()
            .help(destination ?? "")
            Button(L("Move %ld Items", included.reduce(0) { $0 + $1.inners.count - (setAside ? $1.extras.count : 0) }), action: move)
                .buttonStyle(.glassProminent)
                .disabled(included.isEmpty || busy)
        }
        .navigationTitle(L("Nested Folders"))
    }

    @ViewBuilder private var results: some View {
        if busy {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !searched {
            ContentUnavailableView(L("Nothing Found Yet"), systemImage: "folder",
                                   description: Text(L("Add a location, then click Find Folders.")))
        } else if items.isEmpty {
            ContentUnavailableView(L("No Matches"), systemImage: "checkmark.circle",
                                   description: Text(L("No folder here only wraps one folder or a few files.")))
        } else {
            Table(rows, selection: $selection) {
                TableColumn("") { row in
                    Toggle("", isOn: includeBinding(row.id)).labelsHidden()
                }
                .width(24)
                TableColumn(L("Item to Move")) { row in
                    Label(row.before, systemImage: row.item.holdsFolder ? "folder" : "doc")
                        .lineLimit(1).truncationMode(.middle).help(row.before)
                }
                TableColumn(L("Name After Moving")) { row in
                    Text(row.after).lineLimit(1).truncationMode(.middle).help(row.after)
                }
                TableColumn(L("Now Inside")) { row in
                    let item = row.item
                    Text(item.outer).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head).help(item.outer)
                }
                TableColumn("") { row in
                    Button { showInFinder([row.id]) } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.borderless)
                        .help(L("Show in Finder"))
                }
                .width(24)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if !ids.isEmpty {
                    Button(L("Show in Finder")) { showInFinder(ids) }
                    Divider()
                    Button(L("Check")) { setInclude(ids, true) }
                    Button(L("Uncheck")) { setInclude(ids, false) }
                }
            } primaryAction: { showInFinder($0) }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
        }
    }

    private var footerText: String {
        let missed = searched && unreadable > 0 ? " " + L("%ld folders could not be read.", unreadable) : ""
        guard searched, !items.isEmpty else { return L("Items are moved, not copied. Undo puts them back.") + missed }
        return L("%ld folders found.", items.count) + missed
    }

    /// Selects in Finder what each folder holds; if that has moved since, the nearest folder still there.
    private func showInFinder(_ outers: Set<String>) {
        let paths = items.filter { outers.contains($0.outer) }.flatMap(\.inners)
        Finder.show(paths.isEmpty ? Array(outers) : paths)
    }

    /// What happened, with a count for each reason folders were skipped.
    static func summary(_ batch: Unnester.Batch) -> String {
        var moved = L("Moved %ld items.", batch.moves.count)
        if let aside = batch.aside, !aside.isEmpty { moved += " " + L("%ld small leftovers were set aside in the staging folder.", aside.count) }
        guard !batch.failures.isEmpty else { return moved }
        let reasons = batch.reasons ?? []
        func count(_ r: Unnester.Reason) -> Int { reasons.filter { $0 == r }.count }
        var parts: [String] = []
        if count(.changed) > 0 { parts.append(L("%ld changed since they were found", count(.changed))) }
        if count(.nameTaken) > 0 { parts.append(L("%ld would take a name already in use", count(.nameTaken))) }
        if count(.refused) > 0 { parts.append(L("%ld the drive refused to move, perhaps because a file is open", count(.refused))) }
        let skipped = moved + " " + L("Skipped %ld folders: %@.", batch.failures.count, joinedList(parts))
        guard let stranded = batch.stranded, let first = stranded.first else { return skipped }
        return L("%ld items could not be put back and are now at %@. Undo tries again.", stranded.count, first.to) + " " + skipped
    }

    private func includeBinding(_ outer: String) -> Binding<Bool> {
        Binding(get: { items.first { $0.outer == outer }?.include ?? false },
                set: { v in setInclude(selection.contains(outer) ? selection : [outer], v) })
    }

    /// Ticking a row that is part of the selection ticks the whole selection.
    private func setInclude(_ outers: Set<String>, _ value: Bool) {
        for i in items.indices where outers.contains(items[i].outer) { items[i].include = value }
    }

    private func find() {
        message = nil
        search()
    }

    private func search() {
        let roots = folders, limit = maxFiles, turn = turns.next()
        busy = true
        Task {
            let missed = Tally()
            let found = await Task.detached {
                Unnester.plan(roots: roots, maxFiles: limit, unreadable: { _ in missed.add() })
            }.value
            // The limit changed and a newer search is on its way: this answer is for the old one.
            guard turns.isLatest(turn) else { return }
            items = found
            unreadable = missed.count
            searched = true
            busy = false
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Choose")
        if panel.runModal() == .OK, let url = panel.url { destination = url.standardizedFileURL.path }
    }

    private func move() {
        let chosen = included, trash = trashEmptied, destination = destination, rename = rename, aside = setAside
        busy = true
        moving = true
        Task {
            let batch = await Task.detached {
                let log = Unnester.undoLog(), journal = log.begin()
                let batch = Unnester.apply(chosen, to: destination, trashEmptied: trash, rename: rename, setAside: aside, journal: journal)
                log.finish(journal, batch)
                return batch
            }.value
            if !batch.isEmpty { lastBatch = batch }
            message = Self.summary(batch)
            let done = Set(batch.moves.map(\.from))
            items.removeAll { done.contains($0.inner) }
            busy = false
            moving = false
            model.noteCleanup(items: batch.moves.count)
        }
    }

    private func undo() {
        let batch = lastBatch
        busy = true
        moving = true
        Task {
            let outcome = await Task.detached {
                let log = Unnester.undoLog(), journal = log.beginUndo(batch)
                let outcome = Unnester.undo(batch, journal: journal)
                log.finishUndo(journal, of: batch, left: outcome.left)
                return outcome
            }.value
            lastBatch = outcome.left
            message = outcome.failures.isEmpty
                ? L("Moved %ld items back.", outcome.done.count)
                : L("Moved %ld items back; %ld could not be restored.", outcome.done.count, outcome.failures.count)
            busy = false
            moving = false
            if searched { search() }
        }
    }
}
