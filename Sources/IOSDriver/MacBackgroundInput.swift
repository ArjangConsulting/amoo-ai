import AmooCore
import Foundation

/// What came of trying one step in the background.
public enum MacBackgroundResult: Equatable, Sendable {
    case done
    /// The step has to run in the foreground; `reason` is said in the step's warning.
    case needsForeground(reason: String)
}

/// Input and capture for an app on this Mac that leave the cursor and the frontmost app alone.
///
/// Points are in the geometry every macOS tool uses: points from the top-left corner of the
/// display the app's main window is on. Cursor positions are global, since they only ever go back
/// to where they came from.
///
/// An input step returns ``MacBackgroundResult/needsForeground(reason:)`` only when nothing of it
/// reached the app, so running it again in the foreground does it once. It throws when the app may
/// have acted on part of it (a press that got no answer) or when the task is cancelled: the step
/// then stops and is not repeated.
public protocol MacBackgroundInputting: Sendable {
    /// The privacy permissions background input lacks, by their System Settings names. Empty when
    /// it can run.
    func missingPermissions() -> [String]

    /// Does what a click at `point` would: presses the control there, or focuses the text field.
    ///
    /// Only the app's own hit test decides what is at `point`, so the press lands where a click
    /// would once the app is in front, whatever covers it now.
    func press(at point: Point, appID: String) async throws -> MacBackgroundResult

    /// Types `text` into the app's focused element.
    func typeText(_ text: String, appID: String) async throws -> MacBackgroundResult

    /// Focuses the text field at `point`, selects its contents and types `text` over them.
    func replaceText(at point: Point, with text: String, appID: String) async throws -> MacBackgroundResult

    /// Deletes `characterCount` characters before the caret, or everything when `nil`.
    func clearText(characterCount: Int?, appID: String) async throws -> MacBackgroundResult

    func pressKey(_ key: KeyboardKey, modifiers: Set<KeyModifier>, appID: String) async throws -> MacBackgroundResult

    /// The app's own windows, drawn where they are on their display and nothing else: no other
    /// app, no desktop and no cursor. Frames and points keep their meaning on it.
    func screenshot(appID: String, options: ScreenshotRequestOptions) async throws -> ScreenshotData

    /// The cursor's position in global points.
    func cursorLocation() -> Point?

    /// Puts the cursor at `point`, in global points, without posting any mouse event.
    func moveCursor(to point: Point)
}
