import WinnowCore
import SwiftUI

/// Every past scan in one list: open its results, or fill New Scan with its locations and settings.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var selection: UUID?
    @State private var confirmClear = false

    var body: some View {
        @Bindable var model = model
        let rows = filtered
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                FilterField(text: $query, prompt: L("Search locations"))
                    .frame(maxWidth: 300)
                Spacer()
                Toggle(L("Keep scan history"), isOn: $model.options.keepHistory)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help(L("When off, results are kept only until Winnow quits."))
                Button(L("Clear History…")) { confirmClear = true }
                    .disabled(model.records.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            if !model.options.keepHistory {
                Text(L("History is off. New results are kept only until Winnow quits; staged files can still be found in the staging folder."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }
            Divider()
            if model.records.isEmpty {
                ContentUnavailableView(L("No scans yet"), systemImage: "clock.arrow.circlepath",
                                       description: Text(L("Finished scans appear here. Open one to see its results again, or scan the same locations again.")))
            } else if rows.isEmpty {
                ContentUnavailableView(L("No matching results"), systemImage: "magnifyingglass")
            } else {
                table(rows)
            }
        }
        .navigationTitle(L("History"))
        .navigationSubtitle(L("%@ scans", Fmt.number(model.records.count)))
        .confirmationDialog(L("Clear all scan history?"), isPresented: $confirmClear) {
            Button(L("Clear History"), role: .destructive) { model.deleteAllRecords() }
        } message: {
            Text(L("Saved results are removed from this Mac. Files on disk and in staging folders are not touched."))
        }
    }

    private func table(_ rows: [ScanRecord]) -> some View {
        Table(rows, selection: $selection) {
            TableColumn(L("Locations")) { r in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(r.config.title).fontWeight(.medium).lineLimit(1)
                        if model.unsaved.contains(r.id) {
                            Text(L("Not saved"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    Text(r.config.locations.map(\.path).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                .padding(.vertical, 3)
            }
            TableColumn(L("Date")) { r in
                Text(Fmt.short(r.date)).foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 130, max: 170)
            TableColumn(L("Found")) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.found(r)).lineLimit(1)
                    Text(Self.method(r.config)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .width(min: 180, ideal: 260, max: 340)
            TableColumn("") { r in
                HStack(spacing: 8) {
                    Button(L("Open")) { open(r) }
                    Button(L("Scan Again…")) { model.reuse(r.config) }
                        .disabled(model.job != nil)
                        .help(L("Fills New Scan with these locations and settings"))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .width(min: 180, ideal: 190, max: 220)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let r = model.record(id) {
                Button(L("Open")) { open(r) }
                Button(L("Scan Again…")) { model.reuse(r.config) }.disabled(model.job != nil)
                Divider()
                Button(L("Delete This Record")) { model.deleteRecord(id) }
            }
        } primaryAction: { ids in
            if let id = ids.first, let r = model.record(id) { open(r) }
        }
    }

    private var filtered: [ScanRecord] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return model.records }
        return model.records.filter { r in r.config.locations.contains { $0.path.localizedCaseInsensitiveContains(q) } }
    }

    private func open(_ r: ScanRecord) {
        model.route = .result(r.id, ResultHeader.categories(r).first ?? .duplicates)
    }

    static func found(_ r: ScanRecord) -> String {
        var parts: [String] = []
        if r.config.tools.contains(.duplicates) {
            parts.append(L("%@ groups · %@ can be freed", Fmt.number(r.groups.count), Fmt.bytes(r.reclaimable)))
        }
        if r.config.tools.contains(.emptyFolders) {
            parts.append(L("%@ empty folders", Fmt.number(r.emptyFolders.count)))
        }
        return parts.joined(separator: " · ")
    }

    static func method(_ c: ScanConfig) -> String {
        guard c.tools.contains(.duplicates) else { return L("Empty Folders") }
        return c.method == .hash ? L("By content") : L("By size and name")
    }
}

/// Title, date and the switch between one scan's result lists.
struct ResultHeader: View {
    @Environment(AppModel.self) private var model
    let id: UUID
    let category: Category

    var body: some View {
        if let r = model.record(id) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button { model.route = .history } label: {
                        Label(L("History"), systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(r.config.title).fontWeight(.semibold).lineLimit(1)
                        Text(Fmt.short(r.date)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    let cats = Self.categories(r)
                    if cats.count > 1 {
                        Picker("", selection: Binding(get: { category }, set: { model.route = .result(id, $0) })) {
                            ForEach(cats, id: \.self) { c in
                                Text("\(Self.name(c)) \(Fmt.number(Self.count(c, r)))").tag(c)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    Button(L("Scan Again…")) { model.reuse(r.config) }
                        .disabled(model.job != nil)
                        .help(L("Fills New Scan with these locations and settings"))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
            }
        }
    }

    static func categories(_ r: ScanRecord) -> [Category] {
        var out: [Category] = []
        if r.config.tools.contains(.duplicates) { out.append(.duplicates) }
        if r.config.tools.contains(.emptyFolders) { out.append(.emptyFolders) }
        if !r.skipped.isEmpty { out.append(.skipped) }
        return out
    }

    static func name(_ c: Category) -> String {
        switch c {
        case .duplicates: return L("Duplicate Files")
        case .emptyFolders: return L("Empty Folders")
        case .skipped: return L("No Access")
        }
    }

    static func count(_ c: Category, _ r: ScanRecord) -> Int {
        switch c {
        case .duplicates: return r.groups.count
        case .emptyFolders: return r.emptyFolders.count
        case .skipped: return r.skipped.count
        }
    }
}

/// A plain search box that lives in the page, not the toolbar.
struct FilterField: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .help(L("Clear"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
    }
}
