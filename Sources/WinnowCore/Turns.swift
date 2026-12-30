/// Numbers requests, so that an answer arriving after a newer request was made can be told apart and dropped.
public struct Turns: Sendable {
    private var latest = 0

    public init() {}

    public mutating func next() -> Int {
        latest += 1
        return latest
    }

    public func isLatest(_ turn: Int) -> Bool { turn == latest }
}
