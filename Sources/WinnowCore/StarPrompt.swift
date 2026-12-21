import Foundation

/// The one-time "star on GitHub" ask. Counts finished cleanups in which at least one item
/// was moved or removed; the third brings the prompt up, once ever.
/// Stores one counter and the shown flag, nothing else.
public struct StarPrompt {
    public static let threshold = 3
    public static let repoURL = URL(string: "https://github.com/chengffei/winnow")!
    static let countKey = "cleanupCount"
    static let shownKey = "starPromptShown"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var cleanupCount: Int { defaults.integer(forKey: Self.countKey) }
    public var shown: Bool { defaults.bool(forKey: Self.shownKey) }

    /// Call when a cleanup ends with `items` moved or removed. Returns true the one time
    /// the prompt should come up, and records that it did.
    public func noteCleanup(items: Int) -> Bool {
        guard items > 0, !shown else { return false }
        let count = cleanupCount + 1
        defaults.set(count, forKey: Self.countKey)
        guard count >= Self.threshold else { return false }
        markShown()
        return true
    }

    /// Either button or the menu item ends it for good.
    public func markShown() {
        defaults.set(true, forKey: Self.shownKey)
    }
}
