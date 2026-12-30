import AppKit
import WinnowCore
import SwiftUI

/// Folders to work in: add with a button or by dragging folders onto the list.
struct FolderList: View {
    @Binding var folders: [String]
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(folders, id: \.self) { path in
                HStack(spacing: 12) {
                    Image(systemName: path.hasPrefix("/Volumes/") ? "externaldrive.fill" : "folder.fill")
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Paths.displayName(path)).fontWeight(.medium)
                        Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button { folders.removeAll { $0 == path } } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help(L("Remove this location"))
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                CardDivider(inset: 48)
            }
            HStack {
                Button { choose() } label: { Label(L("Add Location…"), systemImage: "plus") }
                    .buttonStyle(.borderless)
                Spacer()
                if folders.isEmpty {
                    Text(L("Or drag folders here")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .card()
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: Design.cardRadius).strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("Add")
        if panel.runModal() == .OK { add(panel.urls) }
    }

    private func add(_ urls: [URL]) {
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let path = url.standardizedFileURL.path
            if !folders.contains(path) { folders.append(path) }
        }
    }
}

enum Finder {
    /// Selects the items in Finder. One that is gone (moved or renamed since the list was made)
    /// is replaced by the nearest folder above it that still exists.
    static func show(_ paths: [String]) {
        let fm = FileManager.default
        var urls: [URL] = []
        for var path in paths {
            while !fm.fileExists(atPath: path), path.count > 1 { path = (path as NSString).deletingLastPathComponent }
            let url = URL(fileURLWithPath: path)
            if !urls.contains(url) { urls.append(url) }
        }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}

/// Counts from several threads at once.
final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}
