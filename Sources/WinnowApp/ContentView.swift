import WinnowCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            switch model.route ?? .newScan {
            case .newScan:
                NewScanView()
            case .scanning:
                ScanningView()
            case .rename:
                RenameView(favorite: model.opened(.rename)).id(model.openedCount)
            case .nested:
                NestedFoldersView(favorite: model.opened(.nested)).id(model.openedCount)
            case .search:
                SearchView(favorite: model.opened(.search)).id(model.openedCount)
            case .space:
                SpaceView()
            case .history:
                HistoryView()
            case .result(let id, let category):
                VStack(spacing: 0) {
                    ResultHeader(id: id, category: category)
                    switch category {
                    case .duplicates: DuplicatesView(id: id).id(id)
                    case .emptyFolders: EmptyFoldersView(id: id).id(id)
                    case .skipped: SkippedView(id: id).id(id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .alert(L("The scan did not finish"), isPresented: Binding(get: { model.scanError != nil },
                                                                 set: { if !$0 { model.scanError = nil } })) {
            Button(L("OK")) {}
        } message: {
            Text(model.scanError ?? "")
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.route) {
            Label(L("New Scan"), systemImage: "plus")
                .tag(Route.newScan)
            Label(L("Remove Text from Names"), systemImage: "pencil.line")
                .tag(Route.rename)
            Label(L("Nested Folders"), systemImage: "tray.and.arrow.up")
                .tag(Route.nested)
            Label(L("Find Files"), systemImage: "magnifyingglass")
                .tag(Route.search)
            Label(L("Space Used"), systemImage: "chart.pie")
                .tag(Route.space)
            Label(L("History"), systemImage: "clock.arrow.circlepath")
                .tag(Route.history)

            if !model.favorites.isEmpty {
                Section(L("Favorites")) {
                    ForEach(model.favorites) { favorite in
                        Button { model.open(favorite) } label: {
                            SidebarRow(title: favorite.name, subtitle: Self.kindName(favorite.kind), icon: "star")
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(L("Remove from Favorites")) { model.removeFavorite(favorite.id) }
                        }
                    }
                }
            }

            if let job = model.job {
                Section(L("In Progress")) {
                    SidebarRow(title: job.config.title, subtitle: ScanningView.summary(job), icon: "clock")
                        .tag(Route.scanning)
                }
            }
        }
        .listStyle(.sidebar)
    }

    static func kindName(_ kind: Favorite.Kind) -> String {
        switch kind {
        case .scan: return L("New Scan")
        case .rename: return L("Remove Text from Names")
        case .nested: return L("Nested Folders")
        case .search: return L("Find Files")
        }
    }

}

struct SidebarRow: View {
    let title: String
    let subtitle: String?
    let icon: String
    var count: Int?

    var body: some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } icon: {
                Image(systemName: icon)
            }
            Spacer(minLength: 4)
            if let count {
                Text(Fmt.number(count)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// Saves the page's current locations and settings as a favorite, after asking for a name.
struct FavoriteButton: View {
    @Environment(AppModel.self) private var model
    let suggested: String
    let disabled: Bool
    let make: () -> Favorite
    @State private var asking = false
    @State private var name = ""

    var body: some View {
        Button {
            name = suggested
            asking = true
        } label: {
            Label(L("Add to Favorites…"), systemImage: "star")
        }
        .disabled(disabled)
        .alert(L("Add to Favorites"), isPresented: $asking) {
            TextField(L("Name"), text: $name)
            Button(L("Save")) {
                var favorite = make()
                let typed = name.trimmingCharacters(in: .whitespaces)
                favorite.name = typed.isEmpty ? suggested : typed
                model.addFavorite(favorite)
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Saves the locations and settings on this page. Open it from the sidebar to bring them back."))
        }
    }

    static func name(for folders: [String]) -> String {
        joinedList(folders.map { Paths.displayName($0) })
    }
}
