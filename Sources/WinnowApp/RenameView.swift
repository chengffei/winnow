import AppKit
import WinnowCore
import SwiftUI

/// Finds files whose names contain any of several texts and takes them out, after a preview.
struct RenameView: View {
    @State private var folders: [String]
    /// Texts to take out; kept between launches, since the same ad tags come back.
    @State private var texts: [String]
    @State private var text = ""
    @State private var subfolders = true
    @State private var items: [Renamer.Item]
    @State private var searchedTexts: [String]?
    @State private var searching = false
    /// Renaming or undoing.
    @State private var working = false
    /// Folders the last search could not read.
    @State private var unreadable = 0
    @State private var lastBatch: [Renamer.Move] = Renamer.undoLog().load()
    @State private var message: String?
    @State private var selection = Set<String>()
    @State private var suggesting = false
    /// nil while the names are being read.
    @State private var suggestions: [Suggestions.Suggestion]?
    @State private var picked = Set<String>()

    private let persists: Bool

    /// `texts` is passed only by snapshot mode, which must not touch the saved list.
    init(folders: [String] = [], texts: [String]? = nil, items: [Renamer.Item] = [], searched: Bool = false, favorite: Favorite? = nil) {
        persists = texts == nil
        let saved = texts ?? favorite?.texts ?? UserDefaults.standard.stringArray(forKey: "removeTexts") ?? []
        _folders = State(initialValue: favorite?.folders ?? folders)
        _subfolders = State(initialValue: favorite?.subfolders ?? true)
        _texts = State(initialValue: saved)
        _items = State(initialValue: items)
        _searchedTexts = State(initialValue: searched ? saved : nil)
    }

    /// Adds what is typed; a pasted list adds one text per line.
    private func addTyped() {
        for line in text.components(separatedBy: .newlines) where !line.isEmpty && !texts.contains(line) {
            texts.append(line)
        }
        text = ""
    }

    private var included: [Renamer.Item] { items.filter { $0.include && $0.problem == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            form
                .padding(.horizontal, Design.margin)
                .padding(.top, 20)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            results.padding(.horizontal, 12)
        }
        .actionBar {
            Text(message ?? footerText)
        } actions: {
            CheckAllButton(allChecked: !items.contains { $0.problem == nil && !$0.include },
                           disabled: items.isEmpty) { v in setInclude(Set(items.map(\.id)), v) }
            if !lastBatch.isEmpty {
                Button(L("Undo Last Rename (%ld)", lastBatch.count), action: undo)
                    .disabled(searching || working)
            }
            Button(L("Rename %ld Files", included.count), action: rename)
                .buttonStyle(.glassProminent)
                .disabled(included.isEmpty || searching || working)
        }
        .navigationTitle(L("Remove Text from Names"))
        .onChange(of: texts) { _, new in
            if persists { UserDefaults.standard.set(new, forKey: "removeTexts") }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageIntro(text: L("Finds files whose names contain any of the texts and takes them all out. Nothing changes until you click Rename."))
            FolderList(folders: $folders)

            HStack(spacing: 12) {
                TextField(L("Text to remove, then Return"), text: $text)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color(nsColor: .quaternarySystemFill), in: .capsule)
                    .frame(maxWidth: 320)
                    .onSubmit(addTyped)
                Button(L("Suggest…"), action: suggest)
                    .disabled(folders.isEmpty)
                    .help(L("Looks through the file names here for texts many of them share, such as site tags."))
                    .popover(isPresented: $suggesting, arrowEdge: .bottom) { suggestionList }
                Toggle(L("Include subfolders"), isOn: $subfolders)
                    .toggleStyle(.checkbox)
                Spacer()
                FavoriteButton(suggested: FavoriteButton.name(for: folders), disabled: folders.isEmpty) {
                    var favorite = Favorite(kind: .rename)
                    favorite.folders = folders
                    favorite.texts = texts
                    favorite.subfolders = subfolders
                    return favorite
                }
                Button(L("Find Files"), action: find)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(folders.isEmpty || (texts.isEmpty && text.isEmpty) || searching || working)
            }
            if !texts.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(texts, id: \.self) { t in
                        HStack(spacing: 4) {
                            Text(t).lineLimit(1)
                            Button { texts.removeAll { $0 == t } } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(L("Remove"))
                        }
                        .font(.callout)
                        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 3)
                        .background(.fill.tertiary, in: .capsule)
                    }
                    Button(L("Clear All")) { texts = [] }
                        .buttonStyle(.borderless)
                        .font(.callout)
                }
            }
        }
    }

    @ViewBuilder private var results: some View {
        if searching || working {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let searched = searchedTexts, items.isEmpty {
            ContentUnavailableView(L("No Matches"), systemImage: "magnifyingglass",
                                   description: Text(L("No file name contains %@.", joinedList(searched.map { "“\($0)”" }))))
        } else if searchedTexts == nil {
            ContentUnavailableView(L("Nothing Found Yet"), systemImage: "textformat",
                                   description: Text(L("Add a location, type the text, then click Find Files.")))
        } else {
            Table(items, selection: $selection) {
                TableColumn("") { item in
                    Toggle("", isOn: includeBinding(item.path))
                        .labelsHidden()
                        .disabled(item.problem != nil)
                }
                .width(24)
                TableColumn(L("Current Name")) { item in
                    Text(item.oldName).lineLimit(1).truncationMode(.middle).help(item.path)
                }
                TableColumn(L("New Name")) { item in
                    HStack(spacing: 6) {
                        Text(item.newName).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(item.problem == nil ? .primary : .secondary)
                        if let problem = item.problem {
                            Tag(text: problem == .nameTaken ? L("Name taken") : L("Name would be empty"), tone: .orange)
                        }
                    }
                }
                TableColumn(L("Folder")) { item in
                    Text(item.folder).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head).help(item.folder)
                }
                TableColumn("") { item in
                    Button { showInFinder([item.path]) } label: { Image(systemName: "magnifyingglass") }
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
        let missed = searchedTexts != nil && unreadable > 0 ? " " + L("%ld folders could not be read.", unreadable) : ""
        guard searchedTexts != nil, !items.isEmpty else { return L("Files are renamed in place. Undo puts the old names back.") + missed }
        let blocked = items.filter { $0.problem != nil }.count
        return (blocked == 0 ? L("%ld files found.", items.count)
                             : L("%ld files found; %ld are left out because of a name problem.", items.count, blocked)) + missed
    }

    private func showInFinder(_ paths: Set<String>) { Finder.show(Array(paths)) }

    // MARK: Suggestions

    private func suggest() {
        suggestions = nil
        picked = []
        suggesting = true
        let roots = folders, deep = subfolders, known = Set(texts)
        Task {
            let found = await Task.detached { Suggestions.find(roots: roots, subfolders: deep) }.value
            suggestions = found.filter { !known.contains($0.text) }
        }
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let suggestions {
                if suggestions.isEmpty {
                    Text(L("No text is shared by enough file names here.")).foregroundStyle(.secondary)
                } else {
                    Text(L("Texts many file names share. Tick the ones that are clutter."))
                        .font(.callout).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(suggestions) { s in
                                Toggle(isOn: Binding(get: { picked.contains(s.text) },
                                                     set: { on in if on { picked.insert(s.text) } else { picked.remove(s.text) } })) {
                                    HStack {
                                        Text(s.text).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 12)
                                        Text(L("%ld files", s.count)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                }
                                .toggleStyle(.checkbox)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 320)
                    HStack {
                        Spacer()
                        Button(L("Add %ld Texts", picked.count)) {
                            for s in suggestions where picked.contains(s.text) && !texts.contains(s.text) { texts.append(s.text) }
                            suggesting = false
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(picked.isEmpty)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("Reading file names…")).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func includeBinding(_ path: String) -> Binding<Bool> {
        Binding(get: { items.first { $0.path == path }?.include ?? false },
                set: { v in setInclude(selection.contains(path) ? selection : [path], v) })
    }

    /// Ticking a row that is part of the selection ticks the whole selection; rows with a name problem stay out.
    private func setInclude(_ paths: Set<String>, _ value: Bool) {
        for i in items.indices where paths.contains(items[i].path) && items[i].problem == nil { items[i].include = value }
    }

    private func find() {
        addTyped()
        message = nil
        search()
    }

    private func search() {
        guard !folders.isEmpty, !texts.isEmpty else { return }
        let roots = folders, needles = texts, deep = subfolders
        searching = true
        Task {
            let missed = Tally()
            items = await Task.detached {
                Renamer.plan(roots: roots, texts: needles, subfolders: deep, unreadable: { _ in missed.add() })
            }.value
            unreadable = missed.count
            searchedTexts = needles
            searching = false
        }
    }

    private func rename() {
        let chosen = included
        working = true
        Task {
            let outcome = await Task.detached {
                let log = Renamer.undoLog(), journal = log.begin()
                let outcome = Renamer.apply(chosen, journal: journal)
                log.finish(journal, outcome.done)
                return outcome
            }.value
            if !outcome.done.isEmpty { lastBatch = outcome.done }
            message = outcome.failures.isEmpty
                ? L("Renamed %ld files.", outcome.done.count)
                : L("Renamed %ld files; %ld were skipped because they changed or the name was taken.", outcome.done.count, outcome.failures.count)
            let done = Set(outcome.done.map(\.from))
            items.removeAll { done.contains($0.path) }
            working = false
        }
    }

    private func undo() {
        let batch = lastBatch
        working = true
        Task {
            let outcome = await Task.detached {
                let log = Renamer.undoLog(), journal = log.beginUndo(batch)
                let outcome = Renamer.undo(batch, journal: journal)
                log.finishUndo(journal, of: batch, left: outcome.left)
                return outcome
            }.value
            lastBatch = outcome.left
            message = outcome.failures.isEmpty
                ? L("Restored %ld names.", outcome.done.count)
                : L("Restored %ld names; %ld could not be restored.", outcome.done.count, outcome.failures.count)
            working = false
            if searchedTexts != nil { search() }
        }
    }
}

/// Lays children out left to right and wraps to a new line when the row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            for (i, x) in zip(row.indices, row.xs) {
                subviews[i].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }

    private struct Row { var indices: [Int] = []; var xs: [CGFloat] = []; var width: CGFloat = 0; var y: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            var row = rows[rows.count - 1]
            let x = row.indices.isEmpty ? 0 : row.width + spacing
            row.indices.append(i); row.xs.append(x)
            row.width = x + size.width
            row.height = max(row.height, size.height)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
