#if os(macOS)
import AmooCore
import ApplicationServices
import CoreGraphics

/// One key press, down then up. `characters` is the Unicode string the key carries, if any.
struct MacKeyStroke: Equatable, Sendable {
    let code: CGKeyCode
    var characters: String?
}

extension SystemMacBackgroundInput {
    /// AX errors that mean a press never reached the app, so clicking in the foreground instead
    /// presses once. Any other error, a timeout above all, may come after the app acted on it.
    static let undeliveredPressErrors: Set<AXError> = [
        .illegalArgument, .invalidUIElement, .attributeUnsupported, .actionUnsupported, .notImplemented,
        .apiDisabled
    ]

    /// What follows a press `AXUIElementPerformAction` failed with `status`: a foreground click when
    /// the press surely did not reach the app, else an error, since the app may have acted on it
    /// without answering, and clicking again could toggle or submit a second time.
    static func pressFailed(_ status: AXError, role: String, appID: String) throws -> MacBackgroundResult {
        if undeliveredPressErrors.contains(status) {
            return .needsForeground(reason: "pressing \(role) failed (AXError \(status.rawValue))")
        }
        let error = AmooError.commandFailed(
            command: "press \(role) in \(appID)",
            output: "The press got no clear answer (AXError \(status.rawValue)), so it may have gone through;"
                + " it was not repeated in the foreground. Check the screen before trying it again."
        )
        logger.error(
            "Background press may have landed",
            error: error,
            context: "feature=macos-background action=press app=\(appID) role=\(role) status=\(status.rawValue)"
        )
        throw error
    }

    /// The strokes that type `text`: Return and Tab by their keys, every other character as itself.
    static func strokes(for text: String) -> [MacKeyStroke] {
        text.map { character in
            switch character {
            case "\n", "\r", "\r\n":
                MacKeyStroke(code: MacKeyCode.returnKey)
            case "\t":
                MacKeyStroke(code: MacKeyCode.tab)
            default:
                MacKeyStroke(code: MacKeyCode.unicodeCarrier, characters: String(character))
            }
        }
    }

    /// Sends `strokes` in order through `post`, checking before each that the task still runs, so
    /// a cancelled step types nothing more. A stroke already begun is finished: its key up always
    /// follows its key down.
    static func send(_ strokes: [MacKeyStroke], post: (MacKeyStroke) async -> Void) async throws {
        for stroke in strokes {
            try Task.checkCancellation()
            await post(stroke)
        }
    }

    func postText(_ text: String, to pid: pid_t) async throws {
        try await Self.send(Self.strokes(for: text)) { await Self.post($0, to: pid) }
    }

    func postKey(_ code: CGKeyCode, to pid: pid_t) async throws {
        try await Self.send([MacKeyStroke(code: code)]) { await Self.post($0, to: pid) }
    }

    /// Posts a stroke's key down and up straight to `pid`, from a private event source so keys
    /// the user is holding down are not mixed in.
    private static func post(_ stroke: MacKeyStroke, to pid: pid_t) async {
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: stroke.code, keyDown: isDown) else {
                continue
            }
            event.flags = []
            if let characters = stroke.characters {
                let units = Array(characters.utf16)
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            event.postToPid(pid)
            // Once the task is cancelled this returns at once; the key up still follows.
            try? await Task.sleep(for: keyEventInterval)
        }
    }
}
#endif
