import Synchronization

/// Warnings a driver adds to the call it is serving, for the caller to see beside the result.
///
/// Driver methods return the result their protocol names, so something a step did differently
/// from what was asked (a background step run in the foreground) has no return value to travel in.
/// The tool executor binds a collector per call; a driver called outside one adds to nothing.
public final class DriverNotes: Sendable {
    @TaskLocal public static var current: DriverNotes?

    private let notes = Mutex<[String]>([])

    public init() {}

    /// Adds `note` to the call being served, once however often it is added.
    public static func add(_ note: String) {
        current?.append(note)
    }

    public func append(_ note: String) {
        notes.withLock { notes in
            if !notes.contains(note) {
                notes.append(note)
            }
        }
    }

    /// The notes added so far, in the order first added.
    public var all: [String] {
        notes.withLock { $0 }
    }
}
