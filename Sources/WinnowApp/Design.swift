import SwiftUI
import WinnowCore

// Winnow's look, after Apple's Liquid Glass guidance (macOS 26 and later):
// - Glass is for the layer of controls that floats over content: the toolbar, the sidebar,
//   and the action bar at the foot of a page. Content itself is never glass.
// - Content is grouped by soft filled shapes and space, not by hairlines and borders.
// - Shapes are concentric: cards have one radius, the rows and controls inside are capsules.
// - One prominent action per page, tinted; everything else is plain glass.

enum Design {
    /// Corner radius of a card of content.
    static let cardRadius: CGFloat = 14
    /// Side margin of a page's content.
    static let margin: CGFloat = 28
    /// Widest a form column grows.
    static let column: CGFloat = 860
}

extension View {
    /// A group of content: a soft fill with rounded corners, no border.
    func card(padding: CGFloat = 0) -> some View {
        self.padding(padding)
            .background(Color(nsColor: .quaternarySystemFill), in: .rect(cornerRadius: Design.cardRadius))
    }

    /// The bar at the foot of a page: a status line on the left and the page's buttons on glass on the right.
    /// It floats over the content, which scrolls under it with a soft edge.
    func actionBar<Status: View, Actions: View>(@ViewBuilder status: () -> Status,
                                                @ViewBuilder actions: () -> Actions) -> some View {
        let status = status(), actions = actions()
        return safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 12) {
                status
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) { actions }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                }
                .fixedSize()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .fixedSize(horizontal: false, vertical: true)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }
}

/// The text above a page's content: one sentence on what the page does.
struct PageIntro: View {
    let text: String

    var body: some View {
        // No fixedSize here: the window asks for its minimum size with a zero width,
        // and a vertically fixed text would then claim one line per character.
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

/// A section heading inside a page, in the style of System Settings.
struct SectionTitle: View {
    let title: String
    var hint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            if let hint {
                Text(hint).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// A row inside a card; rows are separated by an inset divider, as in System Settings.
struct CardDivider: View {
    var inset: CGFloat = 14

    var body: some View {
        Divider().padding(.leading, inset)
    }
}

/// A small capsule tag that says what something is.
struct Tag: View {
    enum Tone { case plain, orange, green, blue }
    let text: String
    var tone: Tone = .plain

    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(tone == .plain ? 0.1 : 0.14), in: .capsule)
    }

    private var color: Color {
        switch tone {
        case .plain: return .secondary
        case .orange: return .orange
        case .green: return .green
        case .blue: return .accentColor
        }
    }
}

/// A search box that lives in the page: a capsule, like the system's.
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
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .quaternarySystemFill), in: .capsule)
    }
}

/// One button for ticking every row or none: it offers whichever is not already the case.
struct CheckAllButton: View {
    let allChecked: Bool
    let disabled: Bool
    let set: (Bool) -> Void

    var body: some View {
        Button(allChecked ? L("Uncheck All") : L("Check All")) { set(!allChecked) }
            .disabled(disabled)
    }
}
